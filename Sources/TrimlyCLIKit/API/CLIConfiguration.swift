//
//  CLIConfiguration.swift
//  TrimlyCLIKit
//
//  What an app and its tool agree on at build time, when they use the library's
//  own protocol. The names of the files they meet at are not a question then.
//

/// Who an app and its command-line tool are.
///
/// Declare it once, as a global constant in a file that both targets compile:
///
/// ```swift
/// let config = CLIConfiguration(
///     appIdentifier: "com.example.Notes",
///     cliIdentifier: "com.example.Notes.CLI",
///     appGroup: .teamPrefixed("Notes")
/// )
/// ```
///
/// Making one checks nothing. A value that cannot be used shows up as the
/// ``PreparedHost/unavailabilityReason`` in the app, and as a ``CLIError`` of the stage
/// ``CLIError/Stage/configuration`` in the tool.
public struct CLIConfiguration: Sendable {
    let endpoint: EndpointConfiguration
    let acceptedApps: CLIVersionPolicy

    /// - Parameters:
    ///   - appIdentifier: the app's code signing identifier, which must also be its bundle
    ///     identifier.
    ///   - cliIdentifier: the tool's code signing identifier.
    ///   - appGroup: the App Group they meet in. Both need it in their
    ///     `com.apple.security.application-groups` entitlement.
    ///   - acceptedApps: which builds of the app the tool works with.
    public init(
        appIdentifier: String,
        cliIdentifier: String,
        appGroup: AppGroup,
        acceptedApps: CLIVersionPolicy = .sameBuild
    ) {
        endpoint = EndpointConfiguration(
            appIdentifier: appIdentifier,
            cliIdentifier: cliIdentifier,
            groupSuffix: appGroup.suffix,
            directoryName: "CLI",
            protocolMajor: CommandProtocol.version.major
        )
        self.acceptedApps = acceptedApps
    }

    /// The App Group in which an app and its tool find each other.
    public struct AppGroup: Sendable {
        let suffix: String

        /// The group `<Team ID>.<suffix>`. The Team ID is read from the running code's
        /// own signature. macOS grants such a group by signature alone, so the tool
        /// needs no provisioning profile.
        ///
        /// Keep `suffix` short: the path of a socket in the group's container may have
        /// 103 bytes, and the home directory is part of it.
        public static func teamPrefixed(_ suffix: String) -> AppGroup {
            AppGroup(suffix: suffix)
        }
    }
}

/// Which builds of the app a tool works with.
///
/// A tool only ever talks to the app it is inside of. That app can still be of another
/// build: after an update the old one runs on until somebody quits it.
///
/// A later minor version may add cases, so a `switch` over them needs an
/// `@unknown default`.
#if hasAttribute(nonexhaustive)
@nonexhaustive
#endif
public enum CLIVersionPolicy: Sendable {
    /// The app's `CFBundleShortVersionString` and `CFBundleVersion` are those of the tool.
    /// The tool needs both in the Info.plist inside its executable
    /// (`CREATE_INFOPLIST_SECTION_IN_BINARY`).
    case sameBuild
    /// Every build. The app may not know a command or read its input differently, so
    /// commands may then only change in compatible ways.
    case anyBuild
}
