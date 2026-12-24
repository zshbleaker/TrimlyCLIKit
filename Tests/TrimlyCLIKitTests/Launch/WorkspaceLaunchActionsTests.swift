//
//  WorkspaceLaunchActionsTests.swift
//  TrimlyCLIKitTests
//
//  How the system is asked to open the app. Nothing here may open anything, not
//  even an app that does not exist: the system can answer that with an alert on
//  the screen of whoever runs the tests.
//

import AppKit
import Testing
@testable import TrimlyCLIKit

@Suite("Workspace launch actions")
struct WorkspaceLaunchActionsTests {
    @Test func theAppIsOpenedOnceQuietlyAndInTheBackground() {
        let configuration = WorkspaceLaunchActions.openConfiguration()
        #expect(!configuration.createsNewApplicationInstance)
        #expect(!configuration.activates)
        #expect(!configuration.addsToRecentItems)
        #expect(!configuration.promptsUserIfNeeded)
    }

    @Test func anUnknownAppIsNotRunning() {
        #expect(WorkspaceLaunchActions().runningApps(bundleIdentifier: "com.example.nobody-has-this").isEmpty)
    }

    @Test func onlyAProcessThatIsGoneHasEnded() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/cat")
        process.standardInput = Pipe()
        try process.run()
        let app = RunningApp(path: "/Nowhere/Notes.app", processIdentifier: process.processIdentifier)
        #expect(!WorkspaceLaunchActions().hasEnded(app))
        process.terminate()
        process.waitUntilExit()
        #expect(WorkspaceLaunchActions().hasEnded(app))
        // Not ours to signal, but there.
        #expect(!WorkspaceLaunchActions().hasEnded(RunningApp(path: "/sbin/launchd", processIdentifier: 1)))
    }
}
