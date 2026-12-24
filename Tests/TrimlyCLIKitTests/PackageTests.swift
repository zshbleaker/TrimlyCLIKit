import Testing
import TrimlyCLIKit

@Suite("Package")
struct PackageTests {
    /// Errors cross the public interface: a client can match on them.
    @Test func transportErrorsAreComparable() {
        #expect(TransportError.frame(.truncated) != .disconnected)
    }
}
