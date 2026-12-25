import Testing
import TrimlyCLIKit

@Suite("Package")
struct PackageTests {
    /// Errors cross the public interface: a client can match on them.
    @Test func transportErrorsAreComparable() {
        #expect(TransportError.frame(.truncated) != .disconnected)
    }

    /// This process is no tool of an app. `Integration/packaging-test.py` asks one that is.
    @Test func aToolCanAskForItsVersion() {
        let version: CLIVersion? = .ofRunningTool()
        #expect(version.map { !$0.description.isEmpty } ?? true)
    }
}
