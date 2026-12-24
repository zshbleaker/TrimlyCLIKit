//
//  EndpointError.swift
//  TrimlyCLIKit
//
//  Why an app or a tool cannot tell where to meet the other. One case per
//  reason and no advice in them: what a person should do about it depends on
//  the product, so its own code writes that.
//

import Foundation

/// Why the endpoint of an app and its tool cannot be found or prepared. Nothing was
/// sent, and no connection was tried.
///
/// A later minor version may add cases, so a `switch` over them needs an
/// `@unknown default`.
#if hasAttribute(nonexhaustive)
@nonexhaustive
#endif
public enum EndpointError: Error, Equatable, Sendable {
    /// A value of the ``EndpointConfiguration`` cannot be used. See
    /// ``EndpointConfiguration/validate()``.
    case invalidConfiguration(EndpointConfiguration.Field)
    /// The tool does not run from the `Contents/Helpers` directory of an app.
    case toolNotInsideApp
    /// The app has another bundle identifier than the configuration says. The found one
    /// is nil when an app has none.
    case unexpectedApp(bundleIdentifier: String?)
    /// This process has no Team ID in its signature. It is not signed, or only ad hoc.
    case noTeamIdentifier
    /// This process may not use the App Group with this identifier. The entitlement is
    /// missing, or it names another group.
    case groupUnavailable(String)
    /// The directory in the group container could not be created, or what is there is
    /// not a directory of this user. The number is an `errno`.
    case directoryUnavailable(Int32)
    /// The socket's path has this many bytes in UTF-8. The system allows 103.
    case socketPathTooLong(bytes: Int)
}

extension EndpointError: LocalizedError {
    /// A sentence in English.
    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration(let field): "The endpoint configuration has an unusable \(field.rawValue)."
        case .toolNotInsideApp: "The command-line tool is not inside an app."
        case .unexpectedApp: "The app has an unexpected bundle identifier."
        case .noTeamIdentifier: "The code signature has no Team ID."
        case .groupUnavailable(let group): "The App Group \(group) is not available."
        case .directoryUnavailable: "The directory in the App Group could not be prepared."
        case .socketPathTooLong(let bytes): "The path of the socket is too long (\(bytes) bytes)."
        }
    }
}
