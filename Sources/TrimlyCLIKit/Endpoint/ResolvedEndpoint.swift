//
//  ResolvedEndpoint.swift
//  TrimlyCLIKit
//
//  Which app this is about and where it listens, settled before a byte is sent.
//
//  A tool belongs to the app it is embedded in. That app is found from the
//  tool's real path (so a symbolic link to the tool works) and never by bundle
//  identifier: with two copies installed, a tool talks to its own. The team
//  comes from our own signature, so the App Group, and with it the socket, is
//  the one our signature is entitled to.
//

import Darwin
import Foundation

/// An app and the place where it meets its tool, checked and ready to use.
public struct ResolvedEndpoint: Equatable, Sendable {
    /// The app: for a tool the one it is embedded in, for an app itself.
    public let appURL: URL
    /// The path of ``appURL`` as ``CodeIdentity/canonicalPath(_:)`` spells it. This is
    /// what tells two copies of an app apart.
    public let appPath: String

    let configuration: EndpointConfiguration
    let team: String
    let groupIdentifier: String
    /// Only this user can look into it.
    let directory: URL
    /// Fits `sockaddr_un`.
    let socketPath: String

    var ownerLockURL: URL { file(configuration.ownerLockName) }
    var launchLockURL: URL { file(configuration.launchLockName) }
    var launchTicketURL: URL { file(configuration.launchTicketName) }

    /// For the tool: the endpoint of the app that contains the running executable.
    static func forTool(_ configuration: EndpointConfiguration, system: EndpointSystem = .live) throws -> ResolvedEndpoint {
        try configuration.validate()
        guard let executable = system.executable(), let app = containingApp(ofExecutable: executable) else {
            throw EndpointError.toolNotInsideApp
        }
        // Finds a tool in the wrong app early, where that is possible: outside of
        // /Applications the sandbox does not let a tool read its app's Info.plist, and
        // the identifier is nil. Nothing rests on this. `PeerVerifier` checks the
        // signature of the app that answers, with the identifier and this path.
        if let found = system.bundleIdentifier(app), found != configuration.appIdentifier {
            throw EndpointError.unexpectedApp(bundleIdentifier: found)
        }
        return try resolve(app: app, configuration: configuration, system: system)
    }

    /// For the app: its own endpoint.
    static func forApp(_ configuration: EndpointConfiguration, system: EndpointSystem = .live) throws -> ResolvedEndpoint {
        try configuration.validate()
        let app = system.mainBundle()
        // Under another identifier no tool would accept it, and it must not take the
        // socket from the right app.
        let found = system.bundleIdentifier(app)
        guard found == configuration.appIdentifier else {
            throw EndpointError.unexpectedApp(bundleIdentifier: found)
        }
        return try resolve(app: app, configuration: configuration, system: system)
    }

    /// The app a tool is embedded in, from the tool's real path
    /// (`…/X.app/Contents/Helpers/x`).
    static func containingApp(ofExecutable executable: URL) -> URL? {
        let helpers = executable.deletingLastPathComponent()
        let contents = helpers.deletingLastPathComponent()
        let app = contents.deletingLastPathComponent()
        guard helpers.lastPathComponent == "Helpers",
              contents.lastPathComponent == "Contents",
              app.pathExtension == "app" else { return nil }
        return app
    }

    /// `path`, refused and never cut when it does not fit.
    static func checkedSocketPath(_ path: String) throws -> String {
        guard path.utf8.count <= Limits.maximumSocketPathBytes else {
            throw EndpointError.socketPathTooLong(bytes: path.utf8.count)
        }
        return path
    }

    // MARK: Private

    /// `configuration` has been validated.
    private static func resolve(
        app: URL,
        configuration: EndpointConfiguration,
        system: EndpointSystem
    ) throws -> ResolvedEndpoint {
        guard let team = system.team() else { throw EndpointError.noTeamIdentifier }
        let group = "\(team).\(configuration.groupSuffix)"
        guard let container = system.groupContainer(group) else { throw EndpointError.groupUnavailable(group) }
        let directory = container.appending(path: configuration.directoryName, directoryHint: .isDirectory)
        let socket = directory.appending(path: configuration.socketName, directoryHint: .notDirectory)
        let socketPath = try checkedSocketPath(socket.path(percentEncoded: false))
        try prepare(directory)
        return ResolvedEndpoint(
            appURL: app,
            appPath: CodeIdentity.canonicalPath(app.path(percentEncoded: false)),
            configuration: configuration,
            team: team,
            groupIdentifier: group,
            directory: directory,
            socketPath: socketPath
        )
    }

    /// Makes `directory` one that only this user can use, whatever it was before. What
    /// is not a directory of this user is refused, a symbolic link included: it would
    /// lead the socket, and the change of the mode, somewhere else.
    private static func prepare(_ directory: URL) throws {
        // Without the slash at the end, which would make the calls follow a link.
        let parent = directory.deletingLastPathComponent()
        let path = parent.appending(path: directory.lastPathComponent, directoryHint: .notDirectory)
            .path(percentEncoded: false)
        var made = mkdir(path, 0o700)
        if made != 0, errno == ENOENT {
            // The system does not always create the container itself.
            try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            made = mkdir(path, 0o700)
        }
        guard made == 0 || errno == EEXIST else { throw EndpointError.directoryUnavailable(errno) }
        var status = stat()
        guard lstat(path, &status) == 0 else { throw EndpointError.directoryUnavailable(errno) }
        guard status.st_mode & S_IFMT == S_IFDIR else { throw EndpointError.directoryUnavailable(ENOTDIR) }
        guard status.st_uid == geteuid() else { throw EndpointError.directoryUnavailable(EPERM) }
        // Also for a new one: the umask may have taken bits away.
        if status.st_mode & 0o7777 != 0o700, fchmodat(AT_FDCWD, path, 0o700, AT_SYMLINK_NOFOLLOW) != 0 {
            throw EndpointError.directoryUnavailable(errno)
        }
    }

    private func file(_ name: String) -> URL {
        directory.appending(path: name, directoryHint: .notDirectory)
    }
}

/// What resolving asks the system, so that a test can answer instead.
struct EndpointSystem: Sendable {
    var executable: @Sendable () -> URL?
    var mainBundle: @Sendable () -> URL
    /// Nil also when this process may not read the bundle.
    var bundleIdentifier: @Sendable (URL) -> String?
    var team: @Sendable () -> String?
    var groupContainer: @Sendable (String) -> URL?

    static let live = EndpointSystem(
        executable: { CodeIdentity.executableURL() },
        mainBundle: { Bundle.main.bundleURL },
        bundleIdentifier: { Bundle(url: $0)?.bundleIdentifier },
        team: { CodeIdentity.teamIdentifier() },
        groupContainer: { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }
    )
}
