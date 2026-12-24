import Darwin
import Testing
@testable import TrimlyCLIKit

@Suite("Transport error")
struct TransportErrorTests {
    @Test func aSystemErrorNamesTheCallAndTheErrno() {
        #expect(TransportError.system("bind", EADDRINUSE).description == "bind: Address already in use (errno 48)")
    }
}
