//
//  TransportError.swift
//  TrimlyCLIKit
//
//  What the connection between the tool and its app can fail with, below any
//  protocol: the endpoint, the peer's identity, the stream, the framing.
//

import Darwin

/// A frame the wire format does not allow.
///
/// A later minor version may add cases, so a `switch` over them needs an
/// `@unknown default`.
#if hasAttribute(nonexhaustive)
@nonexhaustive
#endif
public enum FrameError: Error, Equatable, Sendable {
    /// A frame announced zero bytes, or more than the limit.
    case invalidLength(Int)
    /// The stream ended inside a frame.
    case truncated
}

/// What a connection between an app and its tool can fail with.
///
/// A later minor version may add cases, so a `switch` over them needs an
/// `@unknown default`.
#if hasAttribute(nonexhaustive)
@nonexhaustive
#endif
public enum TransportError: Error, Equatable, Sendable {
    /// connect(): ENOENT or ECONNREFUSED. Nobody serves the socket. The only
    /// failure that may lead to starting the app.
    case endpointMissing
    /// The operation that failed, and its errno.
    case system(String, Int32)
    /// The peer is not the code it must be. The text is a diagnostic.
    case peerRejected(String)
    /// The peer is the right app, but another copy of it (its bundle path).
    case differentAppInstance(String)
    /// The other side was silent, or did not read, for too long.
    case timeout
    /// The stream ended before a whole frame or reply.
    case disconnected
    /// The other side does not follow the wire format.
    case frame(FrameError)
}

extension TransportError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .endpointMissing: "endpointMissing"
        case .system(let operation, let code): "\(operation): \(String(cString: strerror(code))) (errno \(code))"
        case .peerRejected(let diagnostic): "peerRejected: \(diagnostic)"
        case .differentAppInstance(let path): "differentAppInstance: \(path)"
        case .timeout: "timeout"
        case .disconnected: "disconnected"
        case .frame(let error): "frame: \(error)"
        }
    }
}
