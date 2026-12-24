//
//  PeerCheck.swift
//  TrimlyCLIKit
//
//  The two checks of a peer that an exchange needs, and the connection a tool
//  gets once the first of them has passed.
//
//  The second one exists because the first says nothing about bytes that come
//  later, or came earlier: see the header of `PeerVerifier`.
//

import Darwin
import Dispatch

/// Who may be at the other end. Tests put a stand-in here, since the real check
/// needs signed processes. Nothing public leads to it.
struct PeerCheck: Sendable {
    /// Throws when the peer is not the code it must be. May block: use `offPool`.
    let verify: @Sendable (Int32) throws -> VerifiedPeer
    /// Throws when another process, or another program in the same one, has used the
    /// peer's end since. `.disconnected` when the peer has hung up.
    let confirm: @Sendable (VerifiedPeer, Int32) throws -> Void

    init(
        verify: @escaping @Sendable (Int32) throws -> VerifiedPeer,
        confirm: @escaping @Sendable (VerifiedPeer, Int32) throws -> Void = PeerVerifier.confirm
    ) {
        self.verify = verify
        self.confirm = confirm
    }

    /// The tool's check: the very app it is embedded in.
    static func app(at endpoint: ResolvedEndpoint) -> PeerCheck {
        PeerCheck { descriptor in
            try PeerVerifier.verify(
                descriptor: descriptor, team: endpoint.team,
                identifier: endpoint.configuration.appIdentifier, bundlePath: endpoint.appPath
            )
        }
    }

    /// The app's check: the tool, wherever it runs from.
    static func tool(of endpoint: ResolvedEndpoint) -> PeerCheck {
        PeerCheck { descriptor in
            try PeerVerifier.verify(
                descriptor: descriptor, team: endpoint.team,
                identifier: endpoint.configuration.cliIdentifier, bundlePath: nil
            )
        }
    }
}

/// A connection whose peer has been verified, and can be confirmed later.
struct VerifiedConnection: Sendable {
    let connection: FramedConnection
    let peer: VerifiedPeer
    let check: PeerCheck

    /// Connects to the app's socket and verifies the app before anything is sent.
    /// Throws `TransportError.endpointMissing` when nobody serves the socket.
    static func connect(toSocketAt path: String, check: PeerCheck) async throws -> VerifiedConnection {
        let (descriptor, peer) = try await offPool {
            let descriptor = try UnixSocket.connect(path: path)
            do {
                return (descriptor, try check.verify(descriptor))
            } catch {
                Darwin.close(descriptor)
                throw error
            }
        }
        return VerifiedConnection(
            connection: FramedConnection(descriptor: descriptor, whenFull: .pause), peer: peer, check: check
        )
    }

    /// Throws when the peer is no longer the verified one. False when it has hung up,
    /// so that nobody can tell any more: then nothing it said may be relied on,
    /// though a refusal can still be shown.
    func confirm() throws -> Bool {
        do {
            try check.confirm(peer, connection.descriptor)
            return true
        } catch TransportError.disconnected {
            return false
        }
    }
}

/// Runs `body` on a dispatch thread. A signature check is a synchronous call to
/// another process: short, but it must not hold a cooperative thread.
func offPool<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            continuation.resume(with: Result(catching: body))
        }
    }
}
