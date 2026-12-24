//
//  ConnectionServer.swift
//  TrimlyCLIKit
//
//  The app's end of the socket: accept, check the peer, one exchange, close.
//
//  The peer is verified before anything it sent is read, and confirmed again when
//  its request has arrived, before that is decoded. Until then only the welcome or
//  one of a few fixed refusals can go out. There is no way around the check: it is
//  given to this type by the library, never by the app.
//
//  Nothing here runs on the main actor. The app's handlers go there if they want
//  to, so a busy main thread delays its own work and not the handshake, for which
//  a tool waits only a moment.
//

import Darwin
import Foundation
import Synchronization

/// How long a connection may take over each step. Tests use shorter ones.
struct ServerTimeouts: Sendable {
    var hello = Limits.helloTimeout
    var request = Limits.requestTimeout
    var stalledWrite = Limits.stalledWriteLimit
}

final class ConnectionServer<Codec: ExchangeCodec>: Sendable {
    let activity: ConnectionActivity

    private enum State {
        case idle
        case listening(SocketListener, path: String)
        case stopped
    }

    private let codec: Codec
    private let protocolMajor: Int
    private let handlers: ExchangeHandlers<Codec>
    private let check: PeerCheck
    private let timeouts: ServerTimeouts
    private let onEvent: @Sendable (ServerEvent) -> Void
    private let state = Mutex(State.idle)

    init(
        codec: Codec,
        protocolMajor: Int,
        handlers: ExchangeHandlers<Codec>,
        activity: ConnectionActivity = ConnectionActivity(),
        timeouts: ServerTimeouts = ServerTimeouts(),
        check: PeerCheck,
        onEvent: @escaping @Sendable (ServerEvent) -> Void = { _ in }
    ) {
        self.codec = codec
        self.protocolMajor = protocolMajor
        self.handlers = handlers
        self.activity = activity
        self.timeouts = timeouts
        self.check = check
        self.onEvent = onEvent
    }

    /// For the tool of the app at `endpoint`. Start it with the endpoint's socket path.
    convenience init(
        codec: Codec,
        handlers: ExchangeHandlers<Codec>,
        endpoint: ResolvedEndpoint,
        activity: ConnectionActivity = ConnectionActivity(),
        onEvent: @escaping @Sendable (ServerEvent) -> Void = { _ in }
    ) {
        self.init(
            codec: codec, protocolMajor: endpoint.configuration.protocolMajor, handlers: handlers,
            activity: activity, check: .tool(of: endpoint), onEvent: onEvent
        )
    }

    // MARK: Listening

    /// Binds the socket and begins to accept. Only the holder of the owner lock may
    /// call this: binding removes whatever is at `path`. A server starts once; after
    /// `stop()` this throws `CancellationError`, so that a stop which came first wins.
    func start(socketPath path: String) throws {
        try state.withLock { state in
            switch state {
            case .listening: return
            case .stopped: throw CancellationError()
            case .idle: break
            }
            let listener = SocketListener(descriptor: try UnixSocket.bindListener(path: path)) { [weak self] client in
                if let self {
                    self.accept(client)
                } else {
                    Darwin.close(client)
                }
            }
            state = .listening(listener, path: path)
            listener.start()
        }
    }

    /// Stops accepting and removes the socket. Call it while still holding the owner
    /// lock. Connections being served run to their end. Idempotent.
    func stop() {
        state.withLock { state in
            if case .listening(let listener, let path) = state {
                listener.cancel()
                unlink(path)
            }
            state = .stopped
        }
    }

    // MARK: Connections

    /// Takes over `descriptor`, a connection just accepted. Returns at once.
    func accept(_ descriptor: Int32) {
        guard activity.admit(limit: Limits.maximumConnections) else {
            onEvent(.tooManyConnections)
            Task {
                let connection = FramedConnection(descriptor: descriptor)
                await refuse(.tooManyConnections, on: connection)
                connection.close()
            }
            return
        }
        Task {
            await serve(descriptor)
            activity.end()
        }
    }

    /// The bare descriptor is used up to the welcome. A `FramedConnection` reads at
    /// once and closes its descriptor when the peer misbehaves; the number could then
    /// belong to another peer by the time it is verified.
    @concurrent
    private func serve(_ descriptor: Int32) async {
        let peer: VerifiedPeer
        do {
            let check = check
            peer = try await offPool { try check.verify(descriptor) }
        } catch {
            let connection = FramedConnection(descriptor: descriptor)
            await reject(connection, at: .handshake, error)
            connection.close()
            return
        }

        let greeting = await answerHello(on: descriptor)
        let hasSpokenTooSoon = FirstFrame.hasMore(on: descriptor)
        let client = VerifiedConnection(
            connection: FramedConnection(descriptor: descriptor), peer: peer, check: check
        )
        defer { client.connection.close() }
        switch greeting {
        case .none:
            return
        case .refusal(let reason):
            await refuse(reason, on: client.connection)
            return
        case .welcome(let welcome):
            // The tool waits for the welcome before it sends its request.
            guard !hasSpokenTooSoon else {
                await reject(client.connection, at: .handshake, ExchangeError.unexpectedClientMessage)
                return
            }
            do {
                try await client.connection.send(codec.encode(welcome: welcome))
            } catch {
                onEvent(.connectionEnded(.handshake, error))
                return
            }
        }

        guard let request = await receiveRequest(from: client) else { return }
        let stream = RequestStream(
            codec: codec, connection: client.connection, handlers: handlers,
            stalledWriteLimit: timeouts.stalledWrite, onEvent: onEvent
        )
        await stream.serve(request)
    }

    private enum Greeting {
        case welcome(Codec.Welcome)
        case refusal(RefusalReason)
        /// There is nobody to answer.
        case none
    }

    private func answerHello(on descriptor: Int32) async -> Greeting {
        let payload: Data
        do {
            payload = try await FirstFrame.receive(on: descriptor, timeout: timeouts.hello)
        } catch {
            onEvent(.connectionEnded(.handshake, error))
            return .none
        }
        let hello: Codec.Hello
        do {
            hello = try decode(payload, with: codec.decodeHello)
        } catch {
            onEvent(.connectionEnded(.handshake, error))
            return .refusal(.unreadableHello(error))
        }
        let peerMajor = codec.protocolMajor(of: hello)
        guard peerMajor == protocolMajor else {
            onEvent(.connectionEnded(
                .handshake, ExchangeError.protocolMismatch(peerMajor: peerMajor, expected: protocolMajor)
            ))
            return .refusal(.protocolMismatch(peerMajor: peerMajor))
        }
        if let quick = handlers.quickWelcome(hello) { return .welcome(quick) }
        return .welcome(await handlers.welcome(hello))
    }

    private func receiveRequest(from client: VerifiedConnection) async -> Codec.Request? {
        let payload: Data
        do {
            payload = try await client.connection.receive(timeout: timeouts.request)
        } catch {
            onEvent(.connectionEnded(.request, error))
            return nil
        }
        do {
            guard try client.confirm() else { throw TransportError.disconnected }
        } catch {
            await reject(client.connection, at: .request, error)
            return nil
        }
        do {
            return try decode(payload, with: codec.decodeRequest)
        } catch {
            onEvent(.connectionEnded(.request, error))
            await refuse(.unreadableRequest(error), on: client.connection)
            return nil
        }
    }

    private func decode<T>(_ payload: Data, with decoder: (Data) throws -> T) throws -> T {
        guard PayloadLimits.accepts(payload) else { throw ExchangeError.unreadableMessage }
        return try decoder(payload)
    }

    /// For a peer that did not pass a check. One that has merely gone away is no
    /// stranger, and gets no answer.
    private func reject(_ connection: FramedConnection, at stage: ConnectionStage, _ error: any Error) async {
        if case TransportError.disconnected = error {
            onEvent(.connectionEnded(stage, error))
        } else {
            onEvent(.peerRejected(error))
            await refuse(.peerRejected, on: connection)
        }
    }

    /// Says why, if the peer still listens. It is turned away either way.
    private func refuse(_ reason: RefusalReason, on connection: FramedConnection) async {
        guard let payload = try? codec.encode(reply: codec.refusal(for: reason)) else { return }
        try? await connection.send(payload)
    }
}
