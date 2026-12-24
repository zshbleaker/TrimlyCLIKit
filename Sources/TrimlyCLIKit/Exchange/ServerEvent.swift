//
//  ServerEvent.swift
//  TrimlyCLIKit
//
//  What the app may want to log about its service. No payloads, no paths of the
//  endpoint: an app's log can be read by others.
//

import Foundation

/// Something that happened to a ``Service`` or one of its connections, for a log.
///
/// A later minor version may add cases, so a `switch` over them needs an
/// `@unknown default`.
#if hasAttribute(nonexhaustive)
@nonexhaustive
#endif
public enum ServerEvent: Sendable {
    /// The app accepts connections. `tookOver` says that another copy of the app did
    /// when this one was started.
    case serving(tookOver: Bool)
    /// The app holds the endpoint but could not serve it, and gave it back. It tries
    /// again every few seconds; only the first failure is reported.
    case cannotServe(any Error)
    /// A connection from a process that is not the app's own tool, or that was taken
    /// over by another one. No request of it was read.
    case peerRejected(any Error)
    /// A connection over the limit was turned away.
    case tooManyConnections
    /// A connection ended before there was a reply to send.
    case connectionEnded(ConnectionStage, any Error)
    /// The tool asked to cancel its request, and what the app decided.
    case cancelRequested(request: UUID, CancelDisposition)
    /// The reply was written. `replaced` says that it was over the limit, and that
    /// the codec's small answer went out instead.
    case replySent(request: UUID, replaced: Bool)
    /// The handler returned a reply that could not be written.
    case replyNotSent(request: UUID, any Error)
}

/// How far a connection came.
public enum ConnectionStage: Sendable {
    /// Waiting for the hello, or answering it.
    case handshake
    /// Waiting for the request.
    case request
    /// The handler was running.
    case handler
}
