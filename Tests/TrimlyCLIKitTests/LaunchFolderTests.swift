#if os(macOS)
import Testing
import TrimlyCLIKit

@Suite("CLI start folder")
nonisolated struct LaunchFolderTests {
    private static let home = "/Users/x"
    private static let container = "/Users/x/Library/Containers/example.CLI/Data"
    private static let processID: Int32 = 4321

    private func resolve(
        note: String?, gone: Set<String> = [], sandboxed: Bool = true, environment extra: [String: String] = [:]
    ) -> LaunchFolder.Resolution {
        var environment = extra
        if sandboxed { environment["APP_SANDBOX_CONTAINER_ID"] = "example.CLI" }
        environment["NOTES_START_FOLDER"] = note
        return LaunchFolder.resolve(
            variable: "NOTES_START_FOLDER",
            environment: environment, processID: Self.processID, isGone: gone.contains,
            workingDirectory: sandboxed ? Self.container : "/tmp/here",
            containerPath: sandboxed ? Self.container : Self.home, userHome: Self.home
        )
    }

    @Test("a sandboxed tool starts from the folder the launcher noted, not its container", arguments: [
        "/Users/x/Movies", "/", "/Users/x/a:b", "/Users/x/ends in a newline\n", "/Users/x/ünï 測試 ",
    ])
    func noted(folder: String) {
        #expect(resolve(note: "4321:" + folder) == .folder(folder))
    }

    @Test("a note for another process, or one that is not a note, is not believed", arguments: [
        "4322:/Users/x/Movies", "432:/Users/x/Movies", "43210:/Users/x/Movies", "/Users/x/Movies", "4321",
        "4321:relative/folder", "",
    ])
    func notOurs(note: String) {
        #expect(resolve(note: note) == .unknown)
    }

    @Test("PWD is not believed, whether stale or made up")
    func pwdIsIgnored() {
        let environment = ["PWD": "/Users/x/Desktop"]
        #expect(resolve(note: "4321:/Users/x/Movies", environment: environment) == .folder("/Users/x/Movies"))
        #expect(resolve(note: nil, environment: environment) == .unknown)
    }

    @Test("run without the launcher, no folder is guessed")
    func nothingNoted() {
        #expect(resolve(note: nil) == .unknown)
    }

    @Test("the container counts as a move even without the system's variable")
    func containerWithoutVariable() {
        let resolution = LaunchFolder.resolve(
            variable: "NOTES_START_FOLDER",
            environment: [:], processID: Self.processID, isGone: { _ in false }, workingDirectory: Self.container,
            containerPath: Self.container, userHome: Self.home
        )
        #expect(resolution == .unknown)
    }

    @Test("a folder the launcher found deleted is refused")
    func deletedBeforeTheNote() {
        #expect(resolve(note: "4321:") == .gone(nil))
        #expect(resolve(note: "4321:", sandboxed: false) == .gone(nil))
    }

    @Test("a folder deleted since the note is refused")
    func deletedSinceTheNote() {
        let resolution = resolve(note: "4321:/Users/x/Movies", gone: ["/Users/x/Movies"])
        #expect(resolution == .gone("/Users/x/Movies"))
    }

    @Test("outside the sandbox the working directory is the person's, as before")
    func unsandboxed() {
        #expect(resolve(note: nil, sandboxed: false) == .folder("/tmp/here"))
    }
}
#endif
