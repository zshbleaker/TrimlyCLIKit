//
//  WorkspaceLaunchActions.swift
//  TrimlyCLIKit
//
//  Starting the app through the system, the way the Finder does, and never by
//  running its executable: only then does the app get its own sandbox, and is
//  one that already runs found instead of started twice.
//

import AppKit

/// Finds and opens the app with `NSWorkspace`.
public struct WorkspaceLaunchActions: LaunchActions {
    /// It has no settings. Nothing is looked up or opened yet.
    public init() {}

    public func runningAppPaths(bundleIdentifier: String) -> [String] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .filter { !$0.isTerminated }
            .compactMap { $0.bundleURL?.path(percentEncoded: false) }
    }

    public func openApp(at url: URL) async throws {
        let configuration = Self.openConfiguration()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { @Sendable _, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    static func openConfiguration() -> NSWorkspace.OpenConfiguration {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = false
        // Not enough by itself: the system does not always honour it for a sandboxed
        // caller. The app stays in the background because of the launch ticket.
        configuration.activates = false
        configuration.addsToRecentItems = false
        // Otherwise a failure is shown in an alert, and reported to us only after
        // somebody dismissed it. The tool may run where nobody looks at the screen, and
        // it reports the failure itself.
        configuration.promptsUserIfNeeded = false
        return configuration
    }
}
