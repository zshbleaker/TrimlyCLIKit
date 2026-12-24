//
//  CLILaunch.swift
//  TrimlyCLIKit
//
//  The first thing an app does.
//

/// The app's start, seen from its command-line tool.
public enum CLILaunch {
    /// Finds out whether the tool started this app, and readies what ``CLIServer`` needs.
    ///
    /// Call it once, first thing in `main` and before SwiftUI or AppKit builds a window, and
    /// keep the result for as long as the app runs. If its ``PreparedHost/mode`` is
    /// ``LaunchMode/background``, show no window until a person opens the app.
    ///
    /// It does not wait for anything and does not fail: an app that cannot serve its tool,
    /// say because it is not signed, is told why by ``PreparedHost/unavailabilityReason``
    /// and is otherwise not affected. Do not call it in a unit test's host app, which would
    /// take the endpoint from the real one.
    public static func prepare(_ configuration: CLIConfiguration) -> PreparedHost {
        PreparedHost.prepare(configuration.endpoint)
    }
}
