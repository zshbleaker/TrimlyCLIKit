//
//  LaunchCoordinator.swift
//  TrimlyCLIKit
//
//  A session with a ready app, started in the background when nobody serves
//  the endpoint:
//
//      1  Try. Only a missing endpoint leads further.
//      2  Take the launch lock and try again: another tool may have started
//         the app in the meantime.
//      3  If this copy of the app runs already, it is not opened. Opening a
//         running app brings it to the front and may open a window, and does
//         not make it serve. It has not bound its socket yet, or is so busy
//         that its queue of connections is full, which looks the same. Should it
//         end while it is waited for, go on with 4: it may just have quit, or
//         the system may still have listed a process that was already gone.
//      4  Otherwise leave a launch ticket and ask the system to open the app.
//      5  Try until the app is ready or the time is up. Then remove the ticket
//         if it is still ours, and after that release the lock.
//
//  One deadline covers 2 to 5. It ends the waiting and not a try under way,
//  which has a short limit of its own.
//

import Foundation
import Synchronization

/// What came of one try to get a session.
enum SessionAttempt<Session> {
    case ready(Session)
    /// The app answered that it is not ready.
    case starting
}

struct LaunchCoordinator<Time: Clock>: Sendable where Time.Duration == Duration {
    let endpoint: ResolvedEndpoint
    let policy: LaunchPolicy
    let actions: any LaunchActions
    let clock: Time
    /// Called at most once, before the app is opened or waited for.
    let onStage: @Sendable (LaunchStage) -> Void

    init(
        endpoint: ResolvedEndpoint,
        policy: LaunchPolicy,
        actions: any LaunchActions,
        clock: Time = ContinuousClock(),
        onStage: @escaping @Sendable (LaunchStage) -> Void = { _ in }
    ) {
        self.endpoint = endpoint
        self.policy = policy
        self.actions = actions
        self.clock = clock
        self.onStage = onStage
    }

    /// - Parameter attempt: connects, verifies the app and shakes hands, once. It keeps
    ///   nothing open unless it returns `.ready`, limits its own time, and throws
    ///   `TransportError.endpointMissing` only when nobody serves the socket. An error
    ///   of its own reaches the caller unchanged.
    func session<Session>(_ attempt: () async throws -> SessionAttempt<Session>) async throws -> Session {
        if let session = try await immediateSession(attempt) { return session }
        guard policy.allowsLaunching else {
            throw runningCopy() == nil ? LaunchError.notRunning : LaunchError.notServing
        }

        let deadline = clock.now.advanced(by: policy.startupTimeout)
        let lock = try await launchLock(until: deadline)
        defer { lock.release() }

        if let session = try await immediateSession(attempt) { return session }
        // A cancelled command must not start an app.
        try Task.checkCancellation()

        let copy = runningCopy()
        if let copy {
            onStage(.waitingForRunningApp)
            if let session = try await poll(attempt, until: deadline, waitingFor: copy) { return session }
        }
        let ticket = LaunchTicket(appPath: endpoint.appPath, protocolMajor: endpoint.configuration.protocolMajor)
        do {
            try ticket.write(to: endpoint.launchTicketURL)
        } catch {
            throw LaunchError.ticketNotWritable
        }
        defer { LaunchTicket.remove(at: endpoint.launchTicketURL, ifNonceIs: ticket.nonce) }
        // At most one report: a tool that waited is still waiting.
        if copy == nil { onStage(.launching) }
        // Only a poll that waits for a running copy returns without a session.
        guard let session = try await poll(attempt, until: deadline, waitingFor: nil) else {
            throw LaunchError.notServing
        }
        return session
    }

    // MARK: Private

    /// Nil when nobody serves the endpoint.
    private func immediateSession<Session>(
        _ attempt: () async throws -> SessionAttempt<Session>
    ) async throws -> Session? {
        do {
            switch try await attempt() {
            case .ready(let session): return session
            case .starting: throw LaunchError.stillStarting(after: nil)
            }
        } catch TransportError.endpointMissing {
            return nil
        }
    }

    private func launchLock(until deadline: Time.Instant) async throws -> FileLock {
        while true {
            if let lock = try FileLock.tryAcquire(endpoint.launchLockURL) { return lock }
            let remaining = clock.now.duration(to: deadline)
            guard remaining > .zero else { throw LaunchError.otherLaunchTimedOut(after: policy.startupTimeout) }
            try await clock.sleep(for: min(Limits.lockPollInterval, remaining))
        }
    }

    /// This very copy of the app, if it runs. Another one, such as a debug build beside the
    /// installed app, is no reason not to start this one.
    private func runningCopy() -> RunningApp? {
        actions.runningApps(bundleIdentifier: endpoint.configuration.appIdentifier)
            .first { CodeIdentity.canonicalPath($0.path) == endpoint.appPath && !actions.hasEnded($0) }
    }

    private func openApp() -> OpenRequest {
        OpenRequest(actions: actions, app: endpoint.appURL)
    }

    /// Opens the app, unless there is a copy to wait for.
    ///
    /// - Returns: nil when `copy` has ended without answering. That is asked about its
    ///   process: the system's list can lack an app that is just starting.
    private func poll<Session>(
        _ attempt: () async throws -> SessionAttempt<Session>,
        until deadline: Time.Instant,
        waitingFor copy: RunningApp?
    ) async throws -> Session? {
        var request = copy == nil ? openApp() : nil
        var retryAt: Time.Instant?
        var hasRetried = false
        var answered = false

        while true {
            // Looked at before the try, so that a refusal only counts when the app did
            // not answer after it either.
            let failure = request?.failure
            do {
                switch try await attempt() {
                case .ready(let session): return session
                case .starting: answered = true
                }
            } catch let error as TransportError where error.passesDuringStartup {}
            // The try may have failed because of the cancellation.
            try Task.checkCancellation()

            let now = clock.now
            if let copy, now < deadline, actions.hasEnded(copy) { return nil }
            if let failure, !answered {
                if let due = retryAt {
                    if now >= due, now < deadline {
                        retryAt = nil
                        hasRetried = true
                        // By now somebody else may have opened it.
                        request = runningCopy() == nil ? openApp() : nil
                    }
                } else {
                    let due = now.advanced(by: Limits.openRetryDelay)
                    guard !hasRetried, due < deadline else { throw LaunchError.openFailed(failure) }
                    retryAt = due
                }
            }

            guard now < deadline else {
                if answered { throw LaunchError.stillStarting(after: policy.startupTimeout) }
                if let failure = request?.failure { throw LaunchError.openFailed(failure) }
                if request == nil { throw LaunchError.notServing }
                throw LaunchError.startTimedOut(after: policy.startupTimeout)
            }
            try await clock.sleep(for: min(Limits.startupPollInterval, now.duration(to: deadline)))
        }
    }
}

/// One request to the system to open the app. Nobody waits for its end, which may come
/// late or never: whether the app answers is what counts.
private final class OpenRequest: Sendable {
    private let reason = Mutex<String?>(nil)

    /// Why the system refused, once it has said so.
    var failure: String? { reason.withLock { $0 } }

    init(actions: any LaunchActions, app: URL) {
        actions.openApp(at: app) { error in
            guard let error else { return }
            self.reason.withLock { $0 = error.localizedDescription }
        }
    }
}

extension TransportError {
    /// Whether an app that has just been started can cause this: it does not listen yet,
    /// it hung up while starting, or it was too busy to shake hands in time. Everything
    /// else is an answer, and trying again would not change it.
    var passesDuringStartup: Bool {
        switch self {
        case .endpointMissing, .disconnected, .timeout: true
        case .system, .peerRejected, .differentAppInstance, .frame: false
        }
    }
}
