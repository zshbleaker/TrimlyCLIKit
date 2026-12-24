//
//  LaunchPolicy.swift
//  TrimlyCLIKit
//
//  What a tool decides about starting its app, and what it may replace or
//  watch. Which app is started is not among it: the library passes on the app
//  the tool is embedded in, and nothing here can add an argument to the start.
//

import struct Foundation.URL

/// Whether a tool may start its app, and how long it waits for it.
public struct LaunchPolicy: Equatable, Sendable {
    /// Whether an app that is not running is started. If false, a tool that nobody
    /// answers fails at once with ``LaunchError/notRunning`` or
    /// ``LaunchError/notServing``.
    public var allowsLaunching: Bool
    /// How long a start may take, from the moment nobody answered. Waiting for another
    /// tool that is starting the app counts too.
    public var startupTimeout: Duration

    /// The app is started, unless told otherwise, and has 30 seconds for it.
    public init(allowsLaunching: Bool = true, startupTimeout: Duration = .seconds(30)) {
        self.allowsLaunching = allowsLaunching
        self.startupTimeout = startupTimeout
    }
}

/// What a tool is waiting for. It is reported at most once for one connection, and not
/// at all when the app answers right away.
///
/// A later minor version may add cases, so a `switch` over them needs an
/// `@unknown default`.
#if hasAttribute(nonexhaustive)
@nonexhaustive
#endif
public enum LaunchStage: Equatable, Sendable {
    /// The app is being started.
    case launching
    /// The app runs already and does not answer yet. It is not opened again.
    case waitingForRunningApp
}

/// A running app, as the system lists it.
public struct RunningApp: Equatable, Sendable {
    /// Where the app is.
    public let path: String
    /// The process, as long as it lives.
    public let processIdentifier: Int32

    /// Names the app at `path` that runs as this process.
    public init(path: String, processIdentifier: Int32) {
        self.path = path
        self.processIdentifier = processIdentifier
    }
}

/// How a tool finds running copies of its app and has the app opened.
/// ``WorkspaceLaunchActions`` is the one to use, except in tests.
public protocol LaunchActions: Sendable {
    /// The running apps with this bundle identifier, wherever they are. The system's list may
    /// be a moment late: it can miss an app that is just starting, and still have one that has
    /// ended.
    func runningApps(bundleIdentifier: String) -> [RunningApp]

    /// Whether the process of `app` is gone. This has to be certain: an app that still runs and
    /// is opened again comes to the front and may show a window.
    func hasEnded(_ app: RunningApp) -> Bool

    /// Asks the system to open the app at `url` in the background. If that very copy
    /// runs, no second one may be started.
    ///
    /// Returns at once. Call `completion` with nil once the app is open, or with the reason
    /// why it is not. That may come late, on any thread, or never: the library does not wait
    /// for it, and an error only counts as long as the app does not answer.
    func openApp(at url: URL, completion: @escaping @Sendable ((any Error)?) -> Void)
}
