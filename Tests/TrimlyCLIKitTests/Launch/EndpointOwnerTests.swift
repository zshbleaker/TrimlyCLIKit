//
//  EndpointOwnerTests.swift
//  TrimlyCLIKitTests
//
//  A second copy of an app serves once the first is gone, and one that cannot
//  serve lets another try.
//

import Foundation
import Synchronization
import Testing
@testable import TrimlyCLIKit

@Suite("Endpoint owner")
struct EndpointOwnerTests {
    private struct Failure: Error {}

    private let fixture: LaunchFixture

    init() throws {
        fixture = try LaunchFixture()
    }

    /// A text for each thing that happened, in order.
    private let events = Log<String>()

    private func owner(
        _ host: PreparedHost,
        clock: any Clock<Duration> = SteppingClock(realPause: .milliseconds(1)),
        serve: @escaping EndpointOwner.Serve
    ) -> EndpointOwner {
        EndpointOwner(host: host, clock: clock, onEvent: { [events] event in
            switch event {
            case .serving(let tookOver): events.append(tookOver ? "took over" : "serving")
            case .failed: events.append("failed")
            }
        }, serve: serve)
    }

    /// Leaves a file where the socket would be. When stopped, it notes whether the lock
    /// was still held and the file still there.
    private func bind(_ endpoint: ResolvedEndpoint) throws -> EndpointOwner.StopServing {
        try Data().write(to: URL(fileURLWithPath: endpoint.socketPath))
        return { [events, fixture] in
            events.append(!fixture.isOwnerLockFree && fixture.hasSocketFile ? "stopped" : "stopped too late")
        }
    }

    @Test func theFirstCopyServesWithTheLockItAlreadyHas() async throws {
        let host = fixture.prepareHost()
        let owner = owner(host) { [fixture, self] endpoint in
            #expect(!fixture.isOwnerLockFree)
            return try bind(endpoint)
        }
        owner.start()
        owner.start()
        #expect(try await LaunchFixture.eventually { events.all == ["serving"] })
        #expect(!fixture.isOwnerLockFree)

        owner.stop()
        owner.stop()
        owner.start()
        #expect(events.all == ["serving", "stopped"])
        #expect(!fixture.hasSocketFile)
        #expect(fixture.isOwnerLockFree)
    }

    @Test func aSecondCopyTakesOverWhenTheFirstIsGone() async throws {
        let first = try #require(try FileLock.tryAcquire(fixture.endpoint.ownerLockURL))
        // The first copy's socket.
        try Data().write(to: URL(fileURLWithPath: fixture.endpoint.socketPath))
        let host = fixture.prepareHost()
        let clock = SteppingClock(realPause: .milliseconds(1))
        let owner = owner(host, clock: clock) { [self] in try bind($0) }
        defer { owner.stop() }
        owner.start()

        #expect(try await LaunchFixture.eventually { clock.sleeps.count >= 3 })
        #expect(events.all.isEmpty)
        #expect(fixture.hasSocketFile)
        #expect(Set(clock.sleeps) == [.seconds(2)])

        first.release()
        #expect(try await LaunchFixture.eventually { events.all == ["took over"] })
        #expect(!fixture.isOwnerLockFree)
        #expect(host.mode == .interactive)
    }

    @Test func aFailureGivesTheLockBackAndIsReportedOnce() async throws {
        let tries = Log<Void>()
        let free = Log<Bool>()
        let clock = SteppingClock(realPause: .milliseconds(1)) { [fixture] in
            free.append(fixture.isOwnerLockFree && !fixture.hasSocketFile)
        }
        let owner = owner(fixture.prepareHost(), clock: clock) { [self] endpoint in
            tries.append(())
            let stop = try bind(endpoint)
            if tries.all.count < 3 { throw Failure() }
            return stop
        }
        defer { owner.stop() }
        owner.start()
        #expect(try await LaunchFixture.eventually { events.all == ["failed", "took over"] })
        #expect(clock.sleeps == [.seconds(10), .seconds(10)])
        #expect(free.all == [true, true])
    }

    @Test func stoppingEndsTheContention() async throws {
        let first = try #require(try FileLock.tryAcquire(fixture.endpoint.ownerLockURL))
        let clock = SteppingClock(realPause: .milliseconds(1))
        let owner = owner(fixture.prepareHost(), clock: clock) { [self] in try bind($0) }
        owner.start()
        #expect(try await LaunchFixture.eventually { !clock.sleeps.isEmpty })
        owner.stop()
        // Not ours to remove.
        try Data().write(to: URL(fileURLWithPath: fixture.endpoint.socketPath))
        first.release()

        try await Task.sleep(for: .milliseconds(100))
        #expect(events.all.isEmpty)
        #expect(fixture.isOwnerLockFree)
        #expect(fixture.hasSocketFile)
    }

    @Test func stoppingBeforeTheStartGivesTheLockBack() {
        let host = fixture.prepareHost()
        let owner = owner(host) { [self] in try bind($0) }
        owner.stop()
        owner.start()
        #expect(fixture.isOwnerLockFree)
        #expect(events.all.isEmpty)
    }

    /// The step may not notice that it was cancelled. Nothing it made may stay.
    @Test(arguments: [false, true])
    func stoppingDuringAServeStepUndoesIt(fails: Bool) async throws {
        let entered = Log<Void>()
        let gate = AsyncStream<Void>.makeStream()
        let owner = owner(fixture.prepareHost()) { [self] endpoint in
            entered.append(())
            // Not in this task, whose cancellation would end the loop.
            await Task { for await _ in gate.stream {} }.value
            let stop = try bind(endpoint)
            if fails { throw Failure() }
            return stop
        }
        owner.start()
        #expect(try await LaunchFixture.eventually { !entered.all.isEmpty })
        owner.stop()
        #expect(!fixture.isOwnerLockFree)

        gate.continuation.finish()
        #expect(try await LaunchFixture.eventually { fixture.isOwnerLockFree })
        #expect(events.all == (fails ? [] : ["stopped"]))
        #expect(!fixture.hasSocketFile)
        #expect(entered.all.count == 1)
    }

    @Test func anOwnerNobodyKeepsStopsServing() async throws {
        var owner: EndpointOwner? = owner(fixture.prepareHost()) { [self] in try bind($0) }
        owner?.start()
        #expect(try await LaunchFixture.eventually { events.all == ["serving"] })
        owner = nil
        #expect(try await LaunchFixture.eventually { fixture.isOwnerLockFree })
        #expect(events.all == ["serving", "stopped"])
    }

    @Test func aStepOnTheMainActorIsAllowed() async throws {
        let owner = owner(fixture.prepareHost()) { @MainActor [self] endpoint in
            MainActor.assertIsolated()
            return try bind(endpoint)
        }
        defer { owner.stop() }
        owner.start()
        #expect(try await LaunchFixture.eventually { events.all == ["serving"] })
    }

    @Test func aHostWithoutAnEndpointNeverServes() async throws {
        var system = fixture.system
        system.team = { nil }
        let host = PreparedHost.prepare(.notes(), system: system, now: Date())
        let owner = owner(host) { [self] in try bind($0) }
        owner.start()
        try await Task.sleep(for: .milliseconds(20))
        owner.stop()
        #expect(events.all.isEmpty)
    }
}
