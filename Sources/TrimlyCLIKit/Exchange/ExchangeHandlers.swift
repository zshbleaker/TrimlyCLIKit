//
//  ExchangeHandlers.swift
//  TrimlyCLIKit
//
//  What the app provides for its end of an exchange, and what its handler is
//  given to work with.
//

import Foundation
import Synchronization

/// The app's answers to a tool. The closures are called off the main actor unless
/// they are isolated to it themselves.
public struct ExchangeHandlers<Codec: ExchangeCodec>: Sendable {
    let quickWelcome: @Sendable (Codec.Hello) -> Codec.Welcome?
    let welcome: @Sendable (Codec.Hello) async -> Codec.Welcome
    let handle: @Sendable (Codec.Request, RequestContext<Codec.Progress>) async -> Codec.Reply
    let cancel: @Sendable (Codec.Request) async -> CancelDisposition

    /// - Parameters:
    ///   - quickWelcome: the welcome, when it can be given without waiting for
    ///     anything, else nil. A tool waits only 2 seconds for it, and a busy main
    ///     thread must not use them up. Called on any thread.
    ///   - welcome: the welcome when `quickWelcome` had none.
    ///   - handle: carries out the request. It always returns: when its task is
    ///     cancelled, stop and return something. That is sent only if the tool is
    ///     still there and waits for it.
    ///   - cancel: decides what a cancel from the tool means for its running
    ///     request.
    public init(
        quickWelcome: @escaping @Sendable (Codec.Hello) -> Codec.Welcome? = { _ in nil },
        welcome: @escaping @Sendable (Codec.Hello) async -> Codec.Welcome,
        handle: @escaping @Sendable (Codec.Request, RequestContext<Codec.Progress>) async -> Codec.Reply,
        cancel: @escaping @Sendable (Codec.Request) async -> CancelDisposition = { _ in .cancelHandler }
    ) {
        self.quickWelcome = quickWelcome
        self.welcome = welcome
        self.handle = handle
        self.cancel = cancel
    }
}

/// What a cancel from the tool does to its request.
public enum CancelDisposition: Sendable {
    /// The app has taken care of it. The handler goes on, and its reply is sent.
    case handled
    /// Cancel the handler's task, and still send its reply.
    case cancelHandler
    /// As if the tool had gone away: cancel the handler's task, send nothing and
    /// close the connection.
    case abandon
}

/// One running request, as its handler sees it. Can be used from any thread.
public struct RequestContext<Progress: Sendable>: Sendable {
    /// The id the tool gave its request.
    public let requestID: UUID
    private let ending: RequestEnding
    private let sink: AsyncStream<Progress>.Continuation

    init(requestID: UUID, ending: RequestEnding, sink: AsyncStream<Progress>.Continuation) {
        self.requestID = requestID
        self.ending = ending
        self.sink = sink
    }

    /// Sends `progress` to the tool. Returns at once. Only the newest snapshot waits
    /// while the last one is being written, so a slow tool sees fewer of them. After
    /// the handler has returned this does nothing.
    public func report(_ progress: Progress) {
        sink.yield(progress)
    }

    /// Whether the handler should stop: the tool went away, or its cancel was
    /// answered with ``CancelDisposition/cancelHandler``. The same as
    /// `Task.isCancelled` in the handler's task, for code outside of it.
    public var isCancelled: Bool { ending.isCancelled }

    /// False once the tool has gone away, or the handler has returned.
    var isToolWaiting: Bool { !ending.isOver }
}

/// Who ended a request first: its handler, or the tool by going away. Only a
/// handler that came first gets its reply sent.
final class RequestEnding: Sendable {
    private struct State {
        var isOver = false
        var isCancelled = false
    }

    private let state = Mutex(State())

    var isOver: Bool { state.withLock { $0.isOver } }
    var isCancelled: Bool { state.withLock { $0.isCancelled } }

    /// The handler has returned. False when the request was abandoned before.
    func finish() -> Bool {
        state.withLock { state in
            defer { state.isOver = true }
            return !state.isOver
        }
    }

    /// Nobody waits for the reply. False when the handler had returned before.
    func abandon() -> Bool {
        state.withLock { state in
            guard !state.isOver else { return false }
            state = State(isOver: true, isCancelled: true)
            return true
        }
    }

    func cancel() {
        state.withLock { $0.isCancelled = true }
    }
}
