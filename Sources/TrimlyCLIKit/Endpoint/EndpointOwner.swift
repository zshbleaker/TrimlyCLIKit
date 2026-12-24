//
//  EndpointOwner.swift
//  TrimlyCLIKit
//
//  Serves the endpoint while this process holds the owner lock, and tries for
//  the lock until it does.
//
//  Two copies of an app can run at the same time. The second one has to serve
//  once the first quits, and a copy that cannot bind the socket must not keep
//  the lock from one that can. The kernel drops the lock of a process that
//  ends, so "the owner is gone" is just "the lock is free", and a short poll is
//  all it takes: no thread waits in `flock`, and a crash needs no cleanup.
//
//  The socket file is only ever removed with the lock held. Without it, it
//  could already be the one of the next owner.
//

import Darwin
import Synchronization

final class EndpointOwner: Sendable {
    /// Stops accepting connections. Called once, with the lock still held; the socket
    /// file is removed after it.
    typealias StopServing = @Sendable () -> Void
    /// Builds what answers, binds the socket and starts to accept. It runs only with the
    /// lock held. If it throws, it has closed what it opened. It may go on after its
    /// task was cancelled: what it returns then is stopped at once.
    typealias Serve = @Sendable (ResolvedEndpoint) async throws -> StopServing

    enum Event: Sendable {
        /// `tookOver` is false when the lock is the one from the start of the process.
        case serving(tookOver: Bool)
        /// The first failure. Later ones tend to be the same and are not reported.
        case failed(any Error)
    }

    private enum State {
        case idle
        case contending(Task<Void, Never>)
        case serving(FileLock, StopServing)
        case stopped
    }

    private let host: PreparedHost
    private let clock: any Clock<Duration>
    private let pollInterval: Duration
    private let retryInterval: Duration
    private let onEvent: @Sendable (Event) -> Void
    private let serve: Serve
    private let state = Mutex(State.idle)
    private let hasReportedFailure = Mutex(false)

    init(
        host: PreparedHost,
        clock: any Clock<Duration> = ContinuousClock(),
        pollInterval: Duration = Limits.ownerPollInterval,
        retryInterval: Duration = Limits.ownerRetryInterval,
        onEvent: @escaping @Sendable (Event) -> Void = { _ in },
        serve: @escaping Serve
    ) {
        self.host = host
        self.clock = clock
        self.pollInterval = pollInterval
        self.retryInterval = retryInterval
        self.onEvent = onEvent
        self.serve = serve
    }

    deinit {
        stop()
    }

    /// The first try is immediate. Idempotent, and without effect after `stop()` or when
    /// the host has no endpoint.
    func start() {
        guard let endpoint = host.endpoint else { return }
        state.withLock { state in
            guard case .idle = state else { return }
            state = .contending(Task { [weak self, clock] in
                while let pause = await self?.tryToServe(endpoint) {
                    // Cancelled: the next try finds that out.
                    try? await clock.sleep(for: pause)
                }
            })
        }
    }

    /// Ends the contention or the serving for good, and gives the lock back. Idempotent.
    /// While a serve step runs, the step keeps the lock until it has ended and what it
    /// made is stopped.
    func stop() {
        let previous = state.withLock { state in
            defer { state = .stopped }
            return state
        }
        switch previous {
        case .idle, .stopped:
            break
        case .contending(let task):
            task.cancel()
        case .serving(let lock, let stopServing):
            stopServing()
            giveBack(lock)
        }
        // Never used when `start()` was not called.
        host.takeOwnerLock()?.release()
    }

    // MARK: Private

    private var isStopped: Bool {
        state.withLock { if case .stopped = $0 { true } else { false } }
    }

    /// How long to wait before the next try, or nil when there is none.
    private func tryToServe(_ endpoint: ResolvedEndpoint) async -> Duration? {
        let prepared = host.takeOwnerLock()
        let lock: FileLock
        do {
            guard let taken = try prepared ?? FileLock.tryAcquire(endpoint.ownerLockURL) else {
                return isStopped ? nil : pollInterval
            }
            lock = taken
        } catch {
            return nextTry(after: error)
        }
        guard !isStopped else {
            lock.release()
            return nil
        }

        let stopServing: StopServing
        do {
            stopServing = try await serve(endpoint)
        } catch {
            giveBack(lock)
            return nextTry(after: error)
        }
        let keeps = state.withLock { state in
            guard case .contending = state else { return false }
            state = .serving(lock, stopServing)
            return true
        }
        if keeps {
            onEvent(.serving(tookOver: prepared == nil))
        } else {
            stopServing()
            giveBack(lock)
        }
        return nil
    }

    private func nextTry(after error: any Error) -> Duration? {
        guard !isStopped else { return nil }
        let isFirst = hasReportedFailure.withLock { reported in
            defer { reported = true }
            return !reported
        }
        if isFirst { onEvent(.failed(error)) }
        return retryInterval
    }

    private func giveBack(_ lock: FileLock) {
        if let endpoint = host.endpoint { unlink(endpoint.socketPath) }
        lock.release()
    }
}
