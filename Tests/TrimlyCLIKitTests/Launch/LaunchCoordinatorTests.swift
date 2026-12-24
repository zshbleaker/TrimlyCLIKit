//
//  LaunchCoordinatorTests.swift
//  TrimlyCLIKitTests
//
//  When a tool starts its app, when it only waits, and what it leaves behind.
//

import Foundation
import Testing
@testable import TrimlyCLIKit

@Suite("Launch coordinator")
struct LaunchCoordinatorTests {
    private struct ProductError: Error, Equatable {}

    private let fixture: LaunchFixture

    init() throws {
        fixture = try LaunchFixture()
    }

    /// Runs `attempt` with the number of the try, from 1.
    private func session(
        _ policy: LaunchPolicy = LaunchPolicy(),
        actions: FakeLaunchActions = FakeLaunchActions(),
        clock: SteppingClock = SteppingClock(),
        stages: Log<LaunchStage> = Log(),
        attempt: (Int) async throws -> SessionAttempt<String>
    ) async throws -> String {
        let coordinator = LaunchCoordinator(
            endpoint: fixture.endpoint, policy: policy, actions: actions, clock: clock, onStage: { stages.append($0) }
        )
        var count = 0
        return try await coordinator.session {
            count += 1
            return try await attempt(count)
        }
    }

    private func expectNothingLeft() {
        #expect(mode(of: fixture.endpoint.launchTicketURL) == nil)
        #expect(fixture.isLaunchLockFree)
    }

    // MARK: Without a start

    @Test func anAppThatAnswersIsNotStarted() async throws {
        let actions = FakeLaunchActions()
        let stages = Log<LaunchStage>()
        #expect(try await session(actions: actions, stages: stages) { _ in .ready("session") } == "session")
        #expect(actions.opened.isEmpty)
        #expect(stages.all.isEmpty)
        #expect(mode(of: fixture.endpoint.launchLockURL) == nil)
    }

    @Test(arguments: [
        TransportError.disconnected, .timeout, .peerRejected("x"), .differentAppInstance("/Applications/Notes.app"),
        .system("connect", 13), .frame(.truncated),
    ])
    func onlyAMissingEndpointLeadsToAStart(error: TransportError) async {
        let actions = FakeLaunchActions()
        await #expect(throws: error) { try await session(actions: actions) { _ in throw error } }
        #expect(actions.opened.isEmpty)
        #expect(mode(of: fixture.endpoint.launchLockURL) == nil)
    }

    @Test func anAppThatIsStillStartingIsNotWaitedForWhenItAnswersAtOnce() async {
        await #expect(throws: LaunchError.stillStarting(after: nil)) { try await session { _ in .starting } }
    }

    @Test func withoutPermissionNothingIsStarted() async {
        let policy = LaunchPolicy(allowsLaunching: false)
        let actions = FakeLaunchActions(running: ["/Elsewhere/Notes.app"])
        await #expect(throws: LaunchError.notRunning) {
            try await session(policy, actions: actions) { _ in throw TransportError.endpointMissing }
        }
        actions.setListed([LaunchFixture.app])
        await #expect(throws: LaunchError.notServing) {
            try await session(policy, actions: actions) { _ in throw TransportError.endpointMissing }
        }
        #expect(actions.opened.isEmpty)
        #expect(actions.askedIdentifiers == ["com.example.notes"])
        #expect(mode(of: fixture.endpoint.launchLockURL) == nil)
    }

    // MARK: Start

    @Test func aMissingAppIsOpenedOnceWithATicketItAccepts() async throws {
        let fixture = fixture
        let modes = Log<LaunchMode>()
        let actions = FakeLaunchActions { _ in modes.append(fixture.prepareHost().mode) }
        let stages = Log<LaunchStage>()
        let result = try await session(actions: actions, stages: stages) { count in
            switch count {
            case 1, 2: throw TransportError.endpointMissing
            case 3: throw TransportError.disconnected
            case 4: throw TransportError.timeout
            case 5: .starting
            default: .ready("session")
            }
        }
        #expect(result == "session")
        #expect(actions.opened == [fixture.endpoint.appURL])
        #expect(modes.all == [.background])
        #expect(stages.all == [.launching])
        expectNothingLeft()
    }

    /// A copy somewhere else, such as a debug build, does not count as this one.
    @Test func anotherCopyThatRunsDoesNotPreventAStart() async throws {
        let actions = FakeLaunchActions(running: ["/Elsewhere/Notes.app"])
        _ = try await session(actions: actions) { count in
            if count < 3 { throw TransportError.endpointMissing }
            return .ready("session")
        }
        #expect(actions.opened.count == 1)
    }

    /// A running app whose queue of connections is full looks like a missing one.
    @Test func aRunningCopyIsWaitedForAndNeverOpened() async throws {
        let fixture = fixture
        let actions = FakeLaunchActions(running: ["/Elsewhere/Notes.app", LaunchFixture.app + "/"])
        let stages = Log<LaunchStage>()
        let result = try await session(actions: actions, stages: stages) { count in
            #expect(fixture.ticket == nil)
            if count < 5 { throw TransportError.endpointMissing }
            return .ready("session")
        }
        #expect(result == "session")
        #expect(actions.opened.isEmpty)
        #expect(stages.all == [.waitingForRunningApp])
        expectNothingLeft()
    }

    /// It quit or was killed, or the system still listed it a moment after its end.
    @Test func aRunningCopyThatEndsWhileWaitedForIsStarted() async throws {
        let fixture = fixture
        let modes = Log<LaunchMode>()
        let actions = FakeLaunchActions(running: [LaunchFixture.app]) { _ in modes.append(fixture.prepareHost().mode) }
        let stages = Log<LaunchStage>()
        let result = try await session(actions: actions, stages: stages) { count in
            if count == 4 { actions.endAll() }
            if count < 8 { throw TransportError.endpointMissing }
            return .ready("session")
        }
        #expect(result == "session")
        #expect(actions.opened == [fixture.endpoint.appURL])
        #expect(modes.all == [.background])
        // Still one report: the tool is waiting either way.
        #expect(stages.all == [.waitingForRunningApp])
        expectNothingLeft()
    }

    /// The system can lose sight of an app while that is starting. Opening it again would
    /// bring it to the front.
    @Test func aRunningCopyThatIsNoLongerListedIsStillWaitedFor() async throws {
        let actions = FakeLaunchActions(running: [LaunchFixture.app])
        let result = try await session(actions: actions) { count in
            if count == 4 { actions.setListed([]) }
            if count < 8 { throw TransportError.endpointMissing }
            return .ready("session")
        }
        #expect(result == "session")
        #expect(actions.opened.isEmpty)
        expectNothingLeft()
    }

    /// It was killed a moment ago.
    @Test func aCopyThatIsListedButHasEndedIsNotWaitedFor() async throws {
        let actions = FakeLaunchActions(running: [LaunchFixture.app])
        actions.endAll()
        let stages = Log<LaunchStage>()
        _ = try await session(actions: actions, stages: stages) { count in
            if count < 4 { throw TransportError.endpointMissing }
            return .ready("session")
        }
        #expect(actions.opened.count == 1)
        #expect(stages.all == [.launching])
    }

    @Test func anAnswerDuringTheStartEndsTheWaiting() async {
        for error in [ProductError(), TransportError.peerRejected("x")] as [any Error] {
            let clock = SteppingClock()
            do {
                _ = try await session(clock: clock) { count in
                    throw count < 4 ? TransportError.endpointMissing : error
                }
                Issue.record("no error")
            } catch {
                #expect(!(error is LaunchError))
            }
            #expect(clock.elapsed == .milliseconds(100))
            expectNothingLeft()
        }
    }

    // MARK: Time

    @Test func eachWayToRunOutOfTimeHasItsOwnError() async {
        let policy = LaunchPolicy(startupTimeout: .seconds(3))
        let clock = SteppingClock()
        await #expect(throws: LaunchError.startTimedOut(after: .seconds(3))) {
            try await session(policy, clock: clock) { _ in throw TransportError.endpointMissing }
        }
        #expect(clock.elapsed == .seconds(3))
        expectNothingLeft()

        await #expect(throws: LaunchError.stillStarting(after: .seconds(3))) {
            try await session(policy) { count in
                if count < 3 { throw TransportError.endpointMissing }
                return .starting
            }
        }
        await #expect(throws: LaunchError.notServing) {
            try await session(policy, actions: FakeLaunchActions(running: [LaunchFixture.app])) { _ in
                throw TransportError.endpointMissing
            }
        }
        expectNothingLeft()
    }

    @Test func waitingForAnotherToolIsLimited() async throws {
        let other = try #require(try FileLock.tryAcquire(fixture.endpoint.launchLockURL))
        defer { other.release() }
        let actions = FakeLaunchActions()
        let clock = SteppingClock()
        await #expect(throws: LaunchError.otherLaunchTimedOut(after: .seconds(3))) {
            try await session(LaunchPolicy(startupTimeout: .seconds(3)), actions: actions, clock: clock) { _ in
                throw TransportError.endpointMissing
            }
        }
        #expect(clock.elapsed == .seconds(3))
        #expect(actions.opened.isEmpty)
    }

    /// The lock, the opening and the waiting share one budget.
    @Test func timeSpentOnTheLockIsNotGivenAgain() async throws {
        let other = try #require(try FileLock.tryAcquire(fixture.endpoint.launchLockURL))
        let sleeps = Log<Void>()
        let clock = SteppingClock {
            sleeps.append(())
            if sleeps.all.count == 40 { other.release() }  // after two seconds
        }
        await #expect(throws: LaunchError.startTimedOut(after: .seconds(3))) {
            try await session(LaunchPolicy(startupTimeout: .seconds(3)), clock: clock) { _ in
                throw TransportError.endpointMissing
            }
        }
        #expect(clock.elapsed == .seconds(3))
    }

    @Test func anAppStartedByAnotherToolIsUsed() async throws {
        let other = try #require(try FileLock.tryAcquire(fixture.endpoint.launchLockURL))
        let actions = FakeLaunchActions()
        let stages = Log<LaunchStage>()
        let clock = SteppingClock { other.release() }
        _ = try await session(actions: actions, clock: clock, stages: stages) { count in
            if count == 1 { throw TransportError.endpointMissing }
            return .ready("session")
        }
        #expect(actions.opened.isEmpty)
        #expect(stages.all.isEmpty)
        expectNothingLeft()
    }

    // MARK: Opening

    @Test func aRefusalIsTriedAgainOnce() async throws {
        let clock = SteppingClock()
        let times = Log<Duration>()
        let actions = FakeLaunchActions { number in
            times.append(clock.elapsed)
            if number == 1 { throw FakeLaunchActions.Refusal() }
        }
        let stages = Log<LaunchStage>()
        _ = try await session(actions: actions, clock: clock, stages: stages) { _ in
            if actions.opened.count < 2 { throw TransportError.endpointMissing }
            return .ready("session")
        }
        #expect(times.all == [.zero, .milliseconds(500)])
        #expect(stages.all == [.launching])
        expectNothingLeft()
    }

    @Test func aSecondRefusalEndsTheStart() async {
        let clock = SteppingClock()
        let actions = FakeLaunchActions { _ in throw FakeLaunchActions.Refusal() }
        await #expect(throws: LaunchError.openFailed("The system said no.")) {
            try await session(actions: actions, clock: clock) { _ in throw TransportError.endpointMissing }
        }
        #expect(actions.opened.count == 2)
        #expect(clock.elapsed < .seconds(1))
        expectNothingLeft()
    }

    @Test func aRefusalIsNotTriedAgainWithoutTimeForIt() async {
        let actions = FakeLaunchActions { _ in throw FakeLaunchActions.Refusal() }
        await #expect(throws: LaunchError.openFailed("The system said no.")) {
            try await session(LaunchPolicy(startupTimeout: .milliseconds(500)), actions: actions) { _ in
                throw TransportError.endpointMissing
            }
        }
        #expect(actions.opened.count == 1)
    }

    /// Otherwise the second request would bring the app that somebody just opened to the front.
    @Test func anAppThatRunsAfterARefusalIsNotOpenedAgain() async throws {
        let actions = FakeLaunchActions { _ in throw FakeLaunchActions.Refusal() }
        _ = try await session(actions: actions) { count in
            if count == 3 { actions.setListed([LaunchFixture.app]) }
            if count < 20 { throw TransportError.endpointMissing }
            return .ready("session")
        }
        #expect(actions.opened.count == 1)
    }

    @Test func anAppThatAnswersCountsMoreThanARefusal() async throws {
        let actions = FakeLaunchActions { _ in throw FakeLaunchActions.Refusal() }
        let result = try await session(actions: actions) { count in
            if count < 3 { throw TransportError.endpointMissing }
            return count < 20 ? .starting : .ready("session")
        }
        #expect(result == "session")
        #expect(actions.opened.count == 1)
    }

    @Test func aRequestThatNeverEndsHoldsNothingUp() async throws {
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        let actions = FakeLaunchActions { _ in for await _ in gate.stream {} }
        let result = try await session(actions: actions) { count in
            if count < 5 { throw TransportError.endpointMissing }
            return .ready("session")
        }
        #expect(result == "session")

        let clock = SteppingClock()
        await #expect(throws: LaunchError.startTimedOut(after: .seconds(3))) {
            try await session(LaunchPolicy(startupTimeout: .seconds(3)), actions: actions, clock: clock) { _ in
                throw TransportError.endpointMissing
            }
        }
        #expect(clock.elapsed == .seconds(3))
        expectNothingLeft()
    }

    @Test func aLateRefusalIsStillTriedAgainOnce() async throws {
        let gate = AsyncStream<Void>.makeStream()
        // Real pauses, in which the refusal can arrive.
        let clock = SteppingClock(realPause: .milliseconds(1))
        let actions = FakeLaunchActions { number in
            guard number == 1 else { return }
            for await _ in gate.stream {}
            throw FakeLaunchActions.Refusal()
        }
        _ = try await session(LaunchPolicy(startupTimeout: .seconds(36_000)), actions: actions, clock: clock) { count in
            if count == 10 { gate.continuation.finish() }
            if actions.opened.count < 2 { throw TransportError.endpointMissing }
            return .ready("session")
        }
        #expect(actions.opened.count == 2)
        #expect(clock.elapsed >= .milliseconds(1200))
    }

    // MARK: Ticket

    @Test func aTicketThatCannotBeWrittenPreventsTheStart() async throws {
        // A directory that is not empty cannot be replaced by a file.
        try FileManager.default.createDirectory(
            at: fixture.endpoint.launchTicketURL.appending(path: "x"), withIntermediateDirectories: true
        )
        let actions = FakeLaunchActions()
        let stages = Log<LaunchStage>()
        await #expect(throws: LaunchError.ticketNotWritable) {
            try await session(actions: actions, stages: stages) { _ in throw TransportError.endpointMissing }
        }
        #expect(actions.opened.isEmpty)
        #expect(stages.all.isEmpty)
        #expect(fixture.isLaunchLockFree)
    }

    @Test func aTicketOfAnotherToolIsNotRemoved() async throws {
        let fixture = fixture
        let foreign = LaunchTicket(appPath: LaunchFixture.app, protocolMajor: 1, createdAt: Date(timeIntervalSince1970: 0))
        let actions = FakeLaunchActions { _ in try foreign.write(to: fixture.endpoint.launchTicketURL) }
        _ = try await session(actions: actions) { count in
            if count < 3 { throw TransportError.endpointMissing }
            return .ready("session")
        }
        #expect(fixture.ticket == foreign)
    }

    // MARK: Cancellation

    /// Tries 1 and 2 come before the start, 3 and later after it.
    @Test(arguments: [(1, 0), (2, 0), (3, 1), (5, 1)])
    func aCancelledTryLeavesNothingBehind(number: Int, opened: Int) async {
        let actions = FakeLaunchActions()
        await #expect(throws: CancellationError.self) {
            try await session(actions: actions) { count in
                if count == number { withUnsafeCurrentTask { $0?.cancel() } }
                // What a connection closed by the cancellation can look like.
                throw count > 2 ? TransportError.disconnected : TransportError.endpointMissing
            }
        }
        #expect(actions.opened.count == opened)
        expectNothingLeft()
    }

    @Test func cancellingEndsTheWaitForTheLock() async throws {
        let other = try #require(try FileLock.tryAcquire(fixture.endpoint.launchLockURL))
        defer { other.release() }
        let actions = FakeLaunchActions()
        let clock = SteppingClock { withUnsafeCurrentTask { $0?.cancel() } }
        await #expect(throws: CancellationError.self) {
            try await session(actions: actions, clock: clock) { _ in throw TransportError.endpointMissing }
        }
        #expect(actions.opened.isEmpty)
    }

    /// With a request that has not ended, and one that was refused and waits to be repeated.
    @Test(arguments: [false, true])
    func cancellingEndsTheWaitForTheApp(isRefused: Bool) async {
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        let actions = FakeLaunchActions { _ in
            if isRefused { throw FakeLaunchActions.Refusal() }
            for await _ in gate.stream {}
        }
        let clock = SteppingClock { withUnsafeCurrentTask { $0?.cancel() } }
        await #expect(throws: CancellationError.self) {
            try await session(actions: actions, clock: clock) { _ in throw TransportError.endpointMissing }
        }
        #expect(actions.opened.count == 1)
        expectNothingLeft()
    }

    // MARK: Several tools

    @Test func fourToolsStartTheAppOnce() async throws {
        let fixture = fixture
        let host = Log<PreparedHost>()
        let actions = FakeLaunchActions { _ in host.append(fixture.prepareHost()) }
        let results = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    let coordinator = LaunchCoordinator(
                        endpoint: fixture.endpoint, policy: LaunchPolicy(startupTimeout: .seconds(60)), actions: actions
                    )
                    return try await coordinator.session {
                        guard !host.all.isEmpty else { throw TransportError.endpointMissing }
                        return .ready("session")
                    }
                }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        #expect(results.count == 4)
        #expect(actions.opened.count == 1)
        #expect(host.all.map(\.mode) == [.background])
        expectNothingLeft()
    }
}
