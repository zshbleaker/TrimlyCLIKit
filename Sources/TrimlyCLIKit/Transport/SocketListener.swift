//
//  SocketListener.swift
//  TrimlyCLIKit
//
//  The server's accept loop, on its own serial queue so that no thread the app
//  cares about ever sits in `accept`.
//

import Darwin
import Dispatch

/// What the accept loop does after `accept` fails. Pure, so the rule is
/// tested without exhausting descriptors.
enum AcceptFailure: Equatable, Sendable {
    /// The queue of waiting clients is empty: wait for the next readable event.
    case drained
    /// This one client is gone (or a signal interrupted the call): try the next.
    case tryNext
    /// The failure outlasts this event, being out of descriptors (EMFILE,
    /// ENFILE) or memory (ENOBUFS, ENOMEM), and the pending client stays
    /// queued, so the level-triggered source would fire again at once. Stop
    /// listening for a moment instead of spinning until something frees.
    case backOff

    static func after(errno code: Int32) -> AcceptFailure {
        switch code {
        case EAGAIN: .drained  // EWOULDBLOCK is the same value
        case EINTR, ECONNABORTED: .tryNext
        default: .backOff
        }
    }
}

/// A read source on the nonblocking listening descriptor. Each accepted
/// descriptor is made close-on-exec and SIGPIPE-free and handed to `onAccept`
/// on the listener's queue; the receiver owns it from then on (usually by
/// wrapping it in a `FramedConnection` after verifying the peer).
final class SocketListener: Sendable {
    private let source: any DispatchSourceRead

    convenience init(descriptor: Int32, onAccept: @escaping @Sendable (Int32) -> Void) {
        self.init(descriptor: descriptor, accept: { Darwin.accept($0, nil, nil) }, onAccept: onAccept)
    }

    /// - Parameters:
    ///   - accept: `accept(2)` on the listening descriptor; replaceable so a
    ///     test can fail it the way a process out of descriptors would.
    ///   - backOff: how long the source stays suspended after a failure that
    ///     does not clear by itself.
    init(
        descriptor: Int32,
        accept: @escaping @Sendable (Int32) -> Int32,
        backOff: Duration = Limits.acceptBackOff,
        onAccept: @escaping @Sendable (Int32) -> Void
    ) {
        let queue = DispatchQueue(label: "TrimlyCLIKit.listener")
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        // Held strongly until `cancel` drops the handler: the listener may be
        // released while this block runs, and it still suspends the source.
        source.setEventHandler { [source] in
            while true {
                let accepted = accept(descriptor)
                if accepted < 0 {
                    switch AcceptFailure.after(errno: errno) {
                    case .tryNext:
                        continue
                    case .drained:
                        return
                    case .backOff:
                        // The block keeps `source` alive until it has resumed
                        // it: a suspended source must not be released.
                        source.suspend()
                        queue.asyncAfter(deadline: FramedConnection.deadline(after: backOff)) { [source] in
                            source.resume()
                        }
                        return
                    }
                }
                do {
                    try UnixSocket.configure(accepted)
                } catch {
                    Darwin.close(accepted)
                    continue
                }
                onAccept(accepted)
            }
        }
        source.setCancelHandler {
            Darwin.close(descriptor)
        }
        self.source = source
    }

    deinit {
        cancel()
    }

    /// Starts accepting. Idempotent.
    func start() {
        source.activate()
    }

    /// Stops accepting and closes the listening descriptor. Idempotent. The
    /// socket file stays: only the next owner-lock holder replaces it. A
    /// listener cancelled while backing off closes the descriptor when the
    /// back-off ends.
    func cancel() {
        guard !source.isCancelled else { return }
        source.cancel()
        // A source that was never activated runs its cancel handler (which
        // closes the descriptor) only once activated.
        source.activate()
    }
}
