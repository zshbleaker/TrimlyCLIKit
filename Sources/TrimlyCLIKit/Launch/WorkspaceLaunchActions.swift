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

    public func runningApps(bundleIdentifier: String) -> [RunningApp] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .filter { !$0.isTerminated }
            .compactMap { app in
                guard let path = app.bundleURL?.path(percentEncoded: false) else { return nil }
                return RunningApp(path: path, processIdentifier: app.processIdentifier)
            }
    }

    public func hasEnded(_ app: RunningApp) -> Bool {
        // Asks the kernel and sends nothing. A sandboxed tool may be told that it is not
        // permitted, which also means that the process is there.
        kill(app.processIdentifier, 0) != 0 && errno == ESRCH
    }

    public func openApp(at url: URL, completion: @escaping @Sendable ((any Error)?) -> Void) {
        NSWorkspace.shared.openApplication(at: url, configuration: Self.openConfiguration()) { @Sendable _, error in
            completion(error)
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
