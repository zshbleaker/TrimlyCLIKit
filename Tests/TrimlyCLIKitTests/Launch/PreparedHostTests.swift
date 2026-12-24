//
//  PreparedHostTests.swift
//  TrimlyCLIKitTests
//
//  Which start of an app counts as one by the tool.
//

import Darwin
import Foundation
import Testing
@testable import TrimlyCLIKit

@Suite("Prepared host")
struct PreparedHostTests {
    private let fixture: LaunchFixture
    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    init() throws {
        fixture = try LaunchFixture()
    }

    private func writeTicket(appPath: String = LaunchFixture.app, major: Int = 1, age: TimeInterval = 0) throws {
        try LaunchTicket(appPath: appPath, protocolMajor: major, createdAt: now.addingTimeInterval(-age))
            .write(to: fixture.endpoint.launchTicketURL)
    }

    /// The mode of an app that starts now, while a tool waits for it.
    private func modeWhileAToolWaits() throws -> LaunchMode {
        let tool = try #require(try FileLock.tryAcquire(fixture.endpoint.launchLockURL))
        defer { tool.release() }
        let host = fixture.prepareHost(now: now)
        #expect(host.ownsEndpointAtLaunch)
        // Whatever it said, it must not decide about the next start.
        #expect(mode(of: fixture.endpoint.launchTicketURL) == nil)
        return host.mode
    }

    @Test func aPersonsStartIsInteractive() throws {
        #expect(try modeWhileAToolWaits() == .interactive)
    }

    @Test(arguments: [0, 30] as [TimeInterval])
    func aToolsStartIsInTheBackground(age: TimeInterval) throws {
        try writeTicket(age: age)
        #expect(try modeWhileAToolWaits() == .background)
    }

    @Test(arguments: [31, -1] as [TimeInterval])
    func aTicketFromAnotherTimeDoesNotCount(age: TimeInterval) throws {
        try writeTicket(age: age)
        #expect(try modeWhileAToolWaits() == .interactive)
    }

    @Test func aTicketForAnotherAppOrProtocolDoesNotCount() throws {
        try writeTicket(appPath: "/Elsewhere/Notes.app")
        #expect(try modeWhileAToolWaits() == .interactive)
        try writeTicket(major: 2)
        #expect(try modeWhileAToolWaits() == .interactive)
        try Data("{".utf8).write(to: fixture.endpoint.launchTicketURL)
        #expect(try modeWhileAToolWaits() == .interactive)
    }

    /// The tool that wrote it gave up.
    @Test func aTicketNobodyWaitsBehindDoesNotCount() throws {
        try writeTicket()
        #expect(fixture.prepareHost(now: now).mode == .interactive)
        #expect(mode(of: fixture.endpoint.launchTicketURL) == nil)
        #expect(fixture.isLaunchLockFree)
    }

    @Test func aSecondCopyLeavesTheTicketAlone() throws {
        let owner = try #require(try FileLock.tryAcquire(fixture.endpoint.ownerLockURL))
        defer { owner.release() }
        let tool = try #require(try FileLock.tryAcquire(fixture.endpoint.launchLockURL))
        defer { tool.release() }
        try writeTicket()
        let host = fixture.prepareHost(now: now)
        #expect(host.mode == .interactive)
        #expect(!host.ownsEndpointAtLaunch)
        #expect(host.unavailabilityReason == nil)
        #expect(fixture.ticket != nil)
    }

    @Test func theLockIsHeldFromTheStartAndGivenOutOnce() throws {
        let host = fixture.prepareHost()
        #expect(!fixture.isOwnerLockFree)
        let lock = try #require(host.takeOwnerLock())
        #expect(host.takeOwnerLock() == nil)
        #expect(!fixture.isOwnerLockFree)
        lock.release()
    }

    @Test func anAppWithoutAnEndpointKnowsWhyAndIsAnOrdinaryApp() throws {
        var system = fixture.system
        system.team = { nil }
        let host = PreparedHost.prepare(.notes(), system: system, now: now)
        #expect(host.unavailabilityReason as? EndpointError == .noTeamIdentifier)
        #expect(host.mode == .interactive)
        #expect(host.appPath == LaunchFixture.app)
        #expect(!host.ownsEndpointAtLaunch)
    }
}
