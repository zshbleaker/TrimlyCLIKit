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
        #expect(WorkspaceLaunchActions().runningAppPaths(bundleIdentifier: "com.example.nobody-has-this").isEmpty)
    }
}
