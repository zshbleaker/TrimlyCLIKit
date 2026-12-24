//
//  EndpointConfiguration.swift
//  TrimlyCLIKit
//
//  What an app and its command-line tool agree on at build time: who each of
//  them is, and where they meet. Both compile the same values in. Everything
//  else is read from the running process: the team from its own signature, the
//  app from the executable's real path.
//
//  The parts end up inside a code requirement and inside paths, so `validate()`
//  admits few characters rather than listing the dangerous ones. There is
//  deliberately no way to give an absolute socket path, a requirement
//  expression or a trusted path, and no switch that skips a check.
//

/// The identities of an app and its command-line tool, and the names of the files
/// through which they find each other.
///
/// The app and the tool must use equal values. Making one checks nothing, so it can
/// be a global constant. ``validate()`` runs before any part is used.
///
/// The files are in one directory of an App Group container. The group is
/// `<Team ID>.<groupSuffix>`, and both the app and the tool need it in their
/// `com.apple.security.application-groups` entitlement. macOS grants such a group by
/// signature alone, which is why a tool without a provisioning profile can use it.
public struct EndpointConfiguration: Equatable, Sendable {
    /// The app's code signing identifier, which must also be its bundle identifier.
    public let appIdentifier: String
    /// The tool's code signing identifier.
    public let cliIdentifier: String
    /// The App Group without the Team ID and the dot before it. Keep it short: the
    /// socket's whole path may have 103 bytes, and the home directory is part of it.
    public let groupSuffix: String
    /// The directory in the group container that holds the files below, and nothing
    /// else.
    public let directoryName: String
    /// The socket the app listens on.
    public let socketName: String
    /// Locked by the app that serves the socket, for as long as it does.
    public let ownerLockName: String
    /// Locked by a tool while it starts the app and waits for it.
    public let launchLockName: String
    /// Written by a tool that starts the app, to ask for a start in the background.
    public let launchTicketName: String
    /// The major version of the protocol the app and the tool speak. A launch ticket
    /// of another version does not count.
    public let protocolMajor: Int

    /// Takes the values as they are. ``validate()`` checks them.
    public init(
        appIdentifier: String,
        cliIdentifier: String,
        groupSuffix: String,
        directoryName: String,
        socketName: String = "v1.sock",
        ownerLockName: String = "owner.lock",
        launchLockName: String = "launch.lock",
        launchTicketName: String = "launch-ticket.json",
        protocolMajor: Int
    ) {
        self.appIdentifier = appIdentifier
        self.cliIdentifier = cliIdentifier
        self.groupSuffix = groupSuffix
        self.directoryName = directoryName
        self.socketName = socketName
        self.ownerLockName = ownerLockName
        self.launchLockName = launchLockName
        self.launchTicketName = launchTicketName
        self.protocolMajor = protocolMajor
    }

    /// Names one value of a configuration, for
    /// ``EndpointError/invalidConfiguration(_:)``.
    ///
    /// A later minor version may add cases, so a `switch` over them needs an
    /// `@unknown default`.
    #if hasAttribute(nonexhaustive)
    @nonexhaustive
    #endif
    public enum Field: String, Equatable, Sendable {
        /// ``EndpointConfiguration/appIdentifier``
        case appIdentifier
        /// ``EndpointConfiguration/cliIdentifier``
        case cliIdentifier
        /// ``EndpointConfiguration/groupSuffix``
        case groupSuffix
        /// ``EndpointConfiguration/directoryName``
        case directoryName
        /// ``EndpointConfiguration/socketName``
        case socketName
        /// ``EndpointConfiguration/ownerLockName``
        case ownerLockName
        /// ``EndpointConfiguration/launchLockName``
        case launchLockName
        /// ``EndpointConfiguration/launchTicketName``
        case launchTicketName
        /// ``EndpointConfiguration/protocolMajor``
        case protocolMajor
    }

    /// Throws ``EndpointError/invalidConfiguration(_:)`` for the first value that
    /// cannot be used.
    ///
    /// A text has 1 to 155 ASCII letters, digits, dots, hyphens and underscores, and
    /// not only dots. No two of the four files may have the same name, also not in
    /// another case. The protocol version is not negative.
    ///
    /// The library calls this itself before it uses a configuration. It is public so
    /// that a unit test of an app can check the app's own values.
    public func validate() throws {
        let texts: [(Field, String)] = [
            (.appIdentifier, appIdentifier),
            (.cliIdentifier, cliIdentifier),
            (.groupSuffix, groupSuffix),
            (.directoryName, directoryName),
            (.socketName, socketName),
            (.ownerLockName, ownerLockName),
            (.launchLockName, launchLockName),
            (.launchTicketName, launchTicketName),
        ]
        for (field, text) in texts where !Self.isUsable(text) {
            throw EndpointError.invalidConfiguration(field)
        }
        // Most volumes do not tell "A.lock" from "a.lock".
        var taken: Set<String> = []
        for (field, name) in texts.suffix(4) where !taken.insert(name.lowercased()).inserted {
            throw EndpointError.invalidConfiguration(field)
        }
        guard protocolMajor >= 0 else { throw EndpointError.invalidConfiguration(.protocolMajor) }
    }

    /// The longest bundle identifier the App Store takes. As a file name it leaves
    /// room for the suffix of a temporary file.
    private static let maximumBytes = 155

    /// Whether `text` can stand in a code requirement and be one path component.
    static func isUsable(_ text: String) -> Bool {
        (1...maximumBytes).contains(text.utf8.count)
            && !text.utf8.allSatisfy { $0 == UInt8(ascii: ".") }
            && text.utf8.allSatisfy { byte in
                switch byte {
                case UInt8(ascii: "A")...UInt8(ascii: "Z"),
                     UInt8(ascii: "a")...UInt8(ascii: "z"),
                     UInt8(ascii: "0")...UInt8(ascii: "9"),
                     UInt8(ascii: "."), UInt8(ascii: "-"), UInt8(ascii: "_"):
                    true
                default:
                    false
                }
            }
    }
}
