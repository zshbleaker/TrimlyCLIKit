//
//  LaunchError.swift
//  TrimlyCLIKit
//
//  Why a tool did not get an answer from its app. One case per thing a person
//  would do differently about it, and no advice: that depends on the product.
//

import Foundation

/// Why a tool could not reach its app. No request was sent.
///
/// A later minor version may add cases, so a `switch` over them needs an
/// `@unknown default`.
#if hasAttribute(nonexhaustive)
@nonexhaustive
#endif
public enum LaunchError: Error, Equatable, Sendable {
    /// The app is not running, and the ``LaunchPolicy`` does not allow starting it.
    case notRunning
    /// This copy of the app is running, but it does not answer. It may have started a
    /// moment ago. Another copy may also have quit just now, whose place this one takes
    /// within seconds.
    case notServing
    /// Another tool is starting the app and did not finish within this time.
    case otherLaunchTimedOut(after: Duration)
    /// The app answers, but it is not ready. The time is nil when the first answer said
    /// so: then the tool did not wait.
    case stillStarting(after: Duration?)
    /// The app was opened and did not answer within this time.
    case startTimedOut(after: Duration)
    /// The file that asks the app to start in the background could not be written. The
    /// app was not opened.
    case ticketNotWritable
    /// The system did not open the app. The text is the system's, in the user's
    /// language.
    case openFailed(String)
}

extension LaunchError: LocalizedError {
    /// A sentence in English.
    public var errorDescription: String? {
        switch self {
        case .notRunning: "The app is not running."
        case .notServing: "The app is running but does not answer the command-line tool."
        case .otherLaunchTimedOut(let limit): "Another command is starting the app and did not finish within \(limit)."
        case .stillStarting(let limit?): "The app is still starting after \(limit)."
        case .stillStarting(nil): "The app is still starting."
        case .startTimedOut(let limit): "The app did not start within \(limit)."
        case .ticketNotWritable: "The start of the app in the background could not be prepared."
        case .openFailed(let reason): "The app could not be opened: \(reason)"
        }
    }
}
