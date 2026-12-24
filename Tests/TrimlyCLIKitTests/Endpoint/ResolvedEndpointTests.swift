import Darwin
import Foundation
import os
import Testing
@testable import TrimlyCLIKit

@Suite("Resolved endpoint")
struct ResolvedEndpointTests {
    private func system(
        container: URL?,
        executable: String = "/Nowhere/Notes.app/Contents/Helpers/notes",
        mainBundle: String = "/Nowhere/Notes.app",
        bundleIdentifier: String? = "com.example.notes",
        team: String? = "ABCDE12345"
    ) -> EndpointSystem {
        EndpointSystem(
            executable: { URL(fileURLWithPath: executable) },
            mainBundle: { URL(fileURLWithPath: mainBundle, isDirectory: true) },
            bundleIdentifier: { _ in bundleIdentifier },
            team: { team },
            groupContainer: { _ in container }
        )
    }

    @Test func theToolAndItsAppMeetAtTheSamePlace() throws {
        let container = try TemporaryDirectory()
        let system = system(container: container.url)
        let tool = try ResolvedEndpoint.forTool(.notes(), system: system)
        let app = try ResolvedEndpoint.forApp(.notes(), system: system)
        #expect(tool.appPath == "/Nowhere/Notes.app")
        #expect(app.appPath == tool.appPath)
        #expect(tool.socketPath == container.file("CLI/v1.sock").path(percentEncoded: false))
        #expect(app.socketPath == tool.socketPath)
        #expect(tool.ownerLockURL == container.file("CLI/owner.lock"))
        #expect(tool.launchLockURL == container.file("CLI/launch.lock"))
        #expect(tool.launchTicketURL == container.file("CLI/launch-ticket.json"))
    }

    @Test func theGroupIsTheOneOfOurOwnTeam() throws {
        let container = try TemporaryDirectory()
        let asked = OSAllocatedUnfairLock(initialState: [String]())
        var system = system(container: nil)
        system.groupContainer = { group in
            asked.withLock { $0.append(group) }
            return container.url
        }
        #expect(try ResolvedEndpoint.forTool(.notes(), system: system).groupIdentifier == "ABCDE12345.Notes")
        #expect(asked.withLock { $0 } == ["ABCDE12345.Notes"])
    }

    @Test func aToolFindsTheAppItIsEmbeddedIn() {
        func app(_ path: String) -> String? {
            ResolvedEndpoint.containingApp(ofExecutable: URL(fileURLWithPath: path))
                .map { CodeIdentity.canonicalPath($0.path(percentEncoded: false)) }
        }
        #expect(app("/Nowhere/Notes.app/Contents/Helpers/notes") == "/Nowhere/Notes.app")
        #expect(app("/usr/local/bin/notes") == nil)
        #expect(app("/Nowhere/Notes.app/Contents/MacOS/notes") == nil)
        #expect(app("/Nowhere/Notes/Contents/Helpers/notes") == nil)
    }

    @Test func eachReasonHasItsOwnError() throws {
        let container = try TemporaryDirectory()
        #expect(throws: EndpointError.toolNotInsideApp) {
            try ResolvedEndpoint.forTool(.notes(), system: system(container: container.url, executable: "/usr/local/bin/notes"))
        }
        let other = system(container: container.url, bundleIdentifier: "com.example.other")
        #expect(throws: EndpointError.unexpectedApp(bundleIdentifier: "com.example.other")) {
            try ResolvedEndpoint.forTool(.notes(), system: other)
        }
        #expect(throws: EndpointError.unexpectedApp(bundleIdentifier: "com.example.other")) {
            try ResolvedEndpoint.forApp(.notes(), system: other)
        }
        #expect(throws: EndpointError.noTeamIdentifier) {
            try ResolvedEndpoint.forTool(.notes(), system: system(container: container.url, team: nil))
        }
        #expect(throws: EndpointError.groupUnavailable("ABCDE12345.Notes")) {
            try ResolvedEndpoint.forTool(.notes(), system: system(container: nil))
        }
    }

    /// A sandboxed tool may not read the Info.plist of its app unless that is in
    /// /Applications. An app can always read its own.
    @Test func onlyAToolMayNotKnowTheIdentifierOfItsApp() throws {
        let container = try TemporaryDirectory()
        let system = system(container: container.url, bundleIdentifier: nil)
        #expect(try ResolvedEndpoint.forTool(.notes(), system: system).appPath == "/Nowhere/Notes.app")
        #expect(throws: EndpointError.unexpectedApp(bundleIdentifier: nil)) {
            try ResolvedEndpoint.forApp(.notes(), system: system)
        }
    }

    /// Nothing may reach a path or the system before the configuration is checked.
    @Test func anInvalidConfigurationIsRefusedFirst() {
        var system = system(container: nil)
        system.executable = { Issue.record("asked for the executable"); return nil }
        system.mainBundle = { Issue.record("asked for the bundle"); return URL(fileURLWithPath: "/") }
        #expect(throws: EndpointError.invalidConfiguration(.directoryName)) {
            try ResolvedEndpoint.forTool(.notes(directoryName: "../.."), system: system)
        }
        #expect(throws: EndpointError.invalidConfiguration(.directoryName)) {
            try ResolvedEndpoint.forApp(.notes(directoryName: "../.."), system: system)
        }
    }

    @Test func socketPathsAreMeasuredInUTF8BytesAndNeverCut() throws {
        let fits = "/" + String(repeating: "a", count: 102)
        #expect(try ResolvedEndpoint.checkedSocketPath(fits) == fits)
        #expect(throws: EndpointError.socketPathTooLong(bytes: 104)) { try ResolvedEndpoint.checkedSocketPath(fits + "a") }
        // 34 characters of three bytes each: 103 bytes with the slash.
        let multibyte = "/" + String(repeating: "剪", count: 34)
        #expect(try ResolvedEndpoint.checkedSocketPath(multibyte) == multibyte)
        #expect(throws: EndpointError.socketPathTooLong(bytes: 106)) {
            try ResolvedEndpoint.checkedSocketPath(multibyte + "剪")
        }
    }

    @Test func aPathThatIsTooLongLeavesNoDirectoryBehind() throws {
        let container = try TemporaryDirectory()
        let name = String(repeating: "d", count: 100)
        #expect(throws: EndpointError.self) {
            try ResolvedEndpoint.forTool(.notes(directoryName: name), system: system(container: container.url))
        }
        #expect(mode(of: container.file(name)) == nil)
    }

    // MARK: Directory

    @Test func theDirectoryIsForThisUserOnly() throws {
        let container = try TemporaryDirectory()
        // The system does not always create the container before it is asked for.
        let missing = container.url.appending(path: "group", directoryHint: .isDirectory)
        let endpoint = try ResolvedEndpoint.forApp(.notes(), system: system(container: missing))
        #expect(mode(of: endpoint.directory) == 0o700)
    }

    @Test(arguments: [0o755, 0o000, 0o1777] as [mode_t])
    func theModeOfAnExistingDirectoryIsRepaired(wrong: mode_t) throws {
        let container = try TemporaryDirectory()
        let directory = container.file("CLI")
        #expect(mkdir(directory.path(percentEncoded: false), 0o700) == 0)
        #expect(chmod(directory.path(percentEncoded: false), wrong) == 0)
        _ = try ResolvedEndpoint.forApp(.notes(), system: system(container: container.url))
        #expect(mode(of: directory) == 0o700)
    }

    /// Else the socket would be served from, and the mode changed of, a directory
    /// somewhere else.
    @Test func aLinkOrAFileInPlaceOfTheDirectoryIsRefused() throws {
        let container = try TemporaryDirectory()
        let elsewhere = container.file("elsewhere")
        #expect(mkdir(elsewhere.path(percentEncoded: false), 0o755) == 0)
        #expect(chmod(elsewhere.path(percentEncoded: false), 0o755) == 0)
        #expect(symlink("elsewhere", container.file("CLI").path(percentEncoded: false)) == 0)
        #expect(throws: EndpointError.directoryUnavailable(ENOTDIR)) {
            try ResolvedEndpoint.forApp(.notes(), system: system(container: container.url))
        }
        #expect(mode(of: elsewhere) == 0o755)

        try Data().write(to: container.file("File"))
        #expect(throws: EndpointError.directoryUnavailable(ENOTDIR)) {
            try ResolvedEndpoint.forApp(.notes(directoryName: "File"), system: system(container: container.url))
        }
    }
}
