//
//  LaunchTestSupport.swift
//  TrimlyCLIKitTests
//
//  An endpoint in a temporary directory, a clock that only moves when somebody
//  sleeps on it, and an app that is opened without the system.
//

import Foundation
import Synchronization
@testable import TrimlyCLIKit

/// An app at `/Nowhere/Notes.app` and its tool, whose container is a directory of this
/// test. Each instance has its own.
struct LaunchFixture {
    static let app = "/Nowhere/Notes.app"

    let container: TemporaryDirectory
    let system: EndpointSystem
    let endpoint: ResolvedEndpoint

    init() throws {
        let container = try TemporaryDirectory()
        let url = container.url
        let system = EndpointSystem(
            executable: { URL(fileURLWithPath: "\(Self.app)/Contents/Helpers/notes") },
            mainBundle: { URL(fileURLWithPath: Self.app, isDirectory: true) },
            bundleIdentifier: { _ in "com.example.notes" },
            team: { "ABCDE12345" },
            groupContainer: { _ in url }
        )
        self.container = container
        self.system = system
        endpoint = try ResolvedEndpoint.forTool(.notes(), system: system)
    }

    var ticket: LaunchTicket? { LaunchTicket.read(from: endpoint.launchTicketURL) }
    var isLaunchLockFree: Bool { !FileLock.isHeldElsewhere(endpoint.launchLockURL) }
    var isOwnerLockFree: Bool { !FileLock.isHeldElsewhere(endpoint.ownerLockURL) }
    var hasSocketFile: Bool { mode(of: URL(fileURLWithPath: endpoint.socketPath)) != nil }

    func prepareHost(now: Date = Date()) -> PreparedHost {
        PreparedHost.prepare(.notes(), system: system, now: now)
    }

    /// A hang detector, not a speed check.
    static func eventually(within limit: Duration = .seconds(60), _ condition: () -> Bool) async throws -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: limit)
        while true {
            if condition() { return true }
            guard clock.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// Sleeping on it moves it to the end of the sleep. It takes no real time, except for
/// `realPause`, which lets other tasks catch up.
final class SteppingClock: Clock {
    struct Instant: InstantProtocol {
        var offset: Duration
        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (left: Instant, right: Instant) -> Bool { left.offset < right.offset }
    }

    private struct State {
        var now = Instant(offset: .zero)
        var sleeps: [Duration] = []
    }

    private let state = Mutex(State())
    private let realPause: Duration
    private let onSleep: @Sendable () -> Void

    init(realPause: Duration = .zero, onSleep: @escaping @Sendable () -> Void = {}) {
        self.realPause = realPause
        self.onSleep = onSleep
    }

    var now: Instant { state.withLock { $0.now } }
    var minimumResolution: Duration { .nanoseconds(1) }
    var elapsed: Duration { now.offset }
    var sleeps: [Duration] { state.withLock { $0.sleeps } }

    func advance(by duration: Duration) {
        state.withLock { $0.now = $0.now.advanced(by: duration) }
    }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        onSleep()
        try Task.checkCancellation()
        state.withLock { state in
            state.sleeps.append(state.now.duration(to: deadline))
            state.now = max(state.now, deadline)
        }
        if realPause > .zero { try await Task.sleep(for: realPause) } else { await Task.yield() }
    }
}

/// Says which apps run, and runs `onOpen` with the number of the request (from 1) in
/// place of opening one.
final class FakeLaunchActions: LaunchActions {
    struct Refusal: LocalizedError {
        var errorDescription: String? { "The system said no." }
    }

    private struct State {
        var running: [RunningApp]
        /// Everything that ran and no longer does.
        var ended: Set<Int32> = []
        var opened: [URL] = []
        var asked: Set<String> = []
    }

    private let state: Mutex<State>
    private let onOpen: @Sendable (Int) async throws -> Void

    init(running: [String] = [], onOpen: @escaping @Sendable (Int) async throws -> Void = { _ in }) {
        state = Mutex(State(running: Self.apps(running)))
        self.onOpen = onOpen
    }

    var opened: [URL] { state.withLock { $0.opened } }
    var askedIdentifiers: Set<String> { state.withLock { $0.asked } }

    /// What the system lists from now on. An app that is left out has not ended by that.
    func setListed(_ paths: [String]) {
        state.withLock { $0.running = Self.apps(paths) }
    }

    /// Ends every app that is listed. The list stays as it is.
    func endAll() {
        state.withLock { $0.ended = Set($0.running.map(\.processIdentifier)) }
    }

    private static func apps(_ paths: [String]) -> [RunningApp] {
        paths.enumerated().map { RunningApp(path: $0.element, processIdentifier: Int32(1000 + $0.offset)) }
    }

    func hasEnded(_ app: RunningApp) -> Bool {
        state.withLock { $0.ended.contains(app.processIdentifier) }
    }

    func runningApps(bundleIdentifier: String) -> [RunningApp] {
        state.withLock { state in
            state.asked.insert(bundleIdentifier)
            return state.running
        }
    }

    func openApp(at url: URL, completion: @escaping @Sendable ((any Error)?) -> Void) {
        let number = state.withLock { state in
            state.opened.append(url)
            return state.opened.count
        }
        // The first part of `onOpen` runs before this returns, as on a clock that takes no
        // real time everything else would be over before it.
        Task.immediate {
            do {
                try await onOpen(number)
                completion(nil)
            } catch {
                completion(error)
            }
        }
    }
}

/// Collects what callbacks report.
final class Log<Element: Sendable>: Sendable {
    private let entries = Mutex<[Element]>([])
    var all: [Element] { entries.withLock { $0 } }
    func append(_ entry: Element) { entries.withLock { $0.append(entry) } }
}
