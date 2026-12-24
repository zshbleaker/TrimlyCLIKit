//
//  ClientSession.swift
//  TrimlyCLIKit
//
//  The tool's end of one exchange: hello, welcome, one request, its progress and
//  its reply.
//
//  Launching depends on which error comes out of here. Before the request is
//  sent, a connection's failure is thrown as the `TransportError` it is, and the
//  tool may try again. Once the app may have the whole request, a failure is
//  `ExchangeError.outcomeUnknown`, and nothing is ever sent again.
//

import Foundation
import Synchronization

/// An open connection to the app, which has been checked and is ready for one
/// request.
public final class ClientSession<Codec: ExchangeCodec>: Sendable {
    /// What the app said about itself.
    public let welcome: Codec.Welcome

    private let codec: Codec
    private let app: VerifiedConnection
    private let hasPerformed = Mutex(false)
    /// Holds at most one wish to cancel, from whenever it was made until the
    /// request has been written.
    private let cancelRequests: AsyncStream<Void>
    private let cancelSink: AsyncStream<Void>.Continuation

    private init(codec: Codec, app: VerifiedConnection, welcome: Codec.Welcome) {
        self.codec = codec
        self.app = app
        self.welcome = welcome
        (cancelRequests, cancelSink) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    deinit {
        close()
    }

    // MARK: Requests

    /// Sends `request` and returns the app's answer. A session does this once.
    ///
    /// The connection is closed when this returns or throws. Cancelling the task
    /// closes it too, and that ends the request in the app; ``cancel()`` instead
    /// asks the app to stop and still waits for its answer.
    ///
    /// - Parameters:
    ///   - request: what the app is asked to do.
    ///   - replyTimeout: how long the app may be silent: the limit applies to
    ///     each message, not to the whole request. Nil stands for 60 seconds.
    ///   - onProgress: gets each progress message, in order. Return quickly: a
    ///     message is not read before the last one was handled.
    /// - Throws: the codec's `Failure` when the app answered with an error,
    ///   ``ExchangeError/outcomeUnknown(_:)`` when the connection failed after the
    ///   request was sent, a ``TransportError`` when it failed before, and
    ///   whatever the codec throws.
    @concurrent
    public func perform(
        _ request: Codec.Request,
        replyTimeout: Duration? = nil,
        onProgress: (@Sendable (Codec.Progress) -> Void)? = nil
    ) async throws -> Codec.Reply {
        let isFirst = hasPerformed.withLock { performed in
            defer { performed = true }
            return !performed
        }
        guard isFirst else { throw ExchangeError.alreadyPerformed }
        defer { close() }

        let request = codec.prepared(request, at: Date())
        let requestID = codec.requestID(of: request)
        do {
            try await Self.transmit(codec.encode(request: request), to: app, codec: codec)
        } catch TransportError.timeout {
            // The last bytes may have left just as the time ran out.
            throw ExchangeError.outcomeUnknown(.timeout)
        }

        // Ends with this scope, whether or not anybody asked.
        async let _ = forwardCancel(of: requestID)
        return try await receiveReply(
            to: requestID, timeout: replyTimeout ?? Limits.replyTimeout, onProgress: onProgress
        )
    }

    /// Asks the app to stop the request. ``perform(_:replyTimeout:onProgress:)``
    /// goes on waiting for the answer, which says what became of it.
    ///
    /// Returns at once and can be called from any thread, any number of times: the
    /// app is asked once. Called before the request was sent, it takes effect right
    /// after.
    public func cancel() {
        cancelSink.yield()
    }

    /// Closes the connection. A request that is running ends in the app, without an
    /// answer. Closing twice does nothing.
    public func close() {
        cancelSink.finish()
        app.connection.close()
    }

    // MARK: Private

    private func receiveReply(
        to requestID: UUID,
        timeout: Duration,
        onProgress: (@Sendable (Codec.Progress) -> Void)?
    ) async throws -> Codec.Reply {
        while true {
            let payload: Data
            do {
                payload = try await app.connection.receive(timeout: timeout)
            } catch let error as TransportError {
                throw ExchangeError.outcomeUnknown(error)
            }
            switch try Self.decode(payload, in: .request, codec: codec) {
            case .progress(let id, let progress):
                guard id == requestID else { throw ExchangeError.progressForAnotherRequest }
                onProgress?(progress)
            case .reply(let id, let reply):
                guard let id else { throw ExchangeError.replyWithoutRequestID }
                guard id == requestID else { throw ExchangeError.replyToAnotherRequest }
                return reply
            case .failure(let id, let failure):
                guard id == nil || id == requestID else { throw ExchangeError.replyToAnotherRequest }
                throw failure
            case .welcome:
                throw ExchangeError.unexpectedMessage(type: "welcome", phase: .request)
            case .other(let type):
                throw ExchangeError.unexpectedMessage(type: type, phase: .request)
            }
        }
    }

    private func forwardCancel(of requestID: UUID) async {
        for await _ in cancelRequests {
            guard let payload = try? codec.encode(cancel: requestID) else { return }
            // No timeout: the end of `perform` ends this write too. A failure
            // shows in the reply that is being waited for.
            try? await app.connection.send(payload, timeout: nil)
            return
        }
    }
}

// MARK: - Opening

/// What came of one attempt to open a session.
enum SessionOpening<Codec: ExchangeCodec>: Sendable {
    case ready(ClientSession<Codec>)
    /// The right app answered, but takes no requests yet. The connection is closed.
    case starting(Codec.Welcome)
}

extension ClientSession {
    /// Connects to the app at `endpoint`, checks it, and opens a session.
    static func open(
        codec: Codec, hello: Codec.Hello, endpoint: ResolvedEndpoint, check: PeerCheck? = nil
    ) async throws -> SessionOpening<Codec> {
        try await open(
            codec: codec, hello: hello,
            appPath: endpoint.appPath, protocolMajor: endpoint.configuration.protocolMajor
        ) {
            try await VerifiedConnection.connect(toSocketAt: endpoint.socketPath, check: check ?? .app(at: endpoint))
        }
    }

    /// Says hello on a connection to a verified app, and judges its welcome.
    /// `TransportError`s are thrown as they are, so that the caller can tell
    /// `.endpointMissing` (launch) and what passes during a launch from the rest.
    ///
    /// - Parameter appPath: the canonical path of the app this tool belongs to.
    static func open(
        codec: Codec,
        hello: Codec.Hello,
        appPath: String,
        protocolMajor: Int,
        welcomeTimeout: Duration = Limits.welcomeTimeout,
        connect: @Sendable () async throws -> VerifiedConnection
    ) async throws -> SessionOpening<Codec> {
        let app = try await connect()
        do {
            try await transmit(codec.encode(hello: hello), to: app, codec: codec)
            let payload = try await app.connection.receive(timeout: welcomeTimeout)
            let welcome = try welcome(in: payload, from: app, codec: codec)
            try codec.validate(welcome, appPath: appPath)
            let peerMajor = codec.protocolMajor(of: welcome)
            guard peerMajor == protocolMajor else {
                throw ExchangeError.protocolMismatch(peerMajor: peerMajor, expected: protocolMajor)
            }
            if codec.isStarting(welcome) {
                app.connection.close()
                return .starting(welcome)
            }
            return .ready(ClientSession(codec: codec, app: app, welcome: welcome))
        } catch {
            app.connection.close()
            throw error
        }
    }

    private static func welcome(
        in payload: Data, from app: VerifiedConnection, codec: Codec
    ) throws -> Codec.Welcome {
        let isConfirmed = try app.confirm()
        switch try decode(payload, in: .handshake, codec: codec) {
        case .welcome(let welcome):
            guard isConfirmed else { throw TransportError.disconnected }
            return welcome
        // An app that refuses hangs up at once, often before it could be confirmed.
        case .failure(_, let failure): throw failure
        case .progress: throw ExchangeError.unexpectedMessage(type: "progress", phase: .handshake)
        case .reply: throw ExchangeError.unexpectedMessage(type: "reply", phase: .handshake)
        case .other(let type): throw ExchangeError.unexpectedMessage(type: type, phase: .handshake)
        }
    }

    private static func decode(
        _ payload: Data, in phase: ExchangePhase, codec: Codec
    ) throws -> ServerMessage<Codec> {
        try PayloadLimits.check(payload)
        return try codec.decodeServerMessage(payload, in: phase)
    }

    /// Writes one message. `.disconnected` means that the app did not get all of
    /// it, and so cannot have acted on it.
    private static func transmit(_ payload: Data, to app: VerifiedConnection, codec: Codec) async throws {
        guard payload.count <= Limits.maximumPayload else {
            throw ExchangeError.requestTooLarge(bytes: payload.count, limit: Limits.maximumPayload)
        }
        do {
            try await app.connection.send(payload)
        } catch TransportError.disconnected {
            // A server that turns us away may write why and hang up before we have
            // finished writing: that is what to report. It has not read this
            // message, so what it wrote belongs to the handshake.
            if let answer = try? await app.connection.receive(timeout: Limits.refusalGrace) {
                _ = try app.confirm()
                if case .failure(_, let failure)? = try? decode(answer, in: .handshake, codec: codec) {
                    throw failure
                }
            }
            try Task.checkCancellation()
            throw TransportError.disconnected
        }
    }
}
