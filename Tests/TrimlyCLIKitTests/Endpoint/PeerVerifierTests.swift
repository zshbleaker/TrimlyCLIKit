import Darwin
import Foundation
import Testing
@testable import TrimlyCLIKit

/// `swift test` runs ad hoc signed code, so these show what is refused. That the
/// right peer is accepted needs two signed processes.
@Suite("Peer verifier")
struct PeerVerifierTests {
    private let team = "ABCDE12345"

    /// The peer is this process: the same user, but no Apple signature.
    @Test func aPeerSignedAdHocIsRefusedAlthoughItIsTheSameUser() throws {
        let pair = try SocketPair()
        defer { withExtendedLifetime(pair) {} }
        let error = #expect(throws: TransportError.self) {
            try PeerVerifier.verify(descriptor: pair.ours, team: team, identifier: "com.example.notes", bundlePath: nil)
        }
        #expect(error?.isRejection(startingWith: "peerSignatureRejected") == true)
    }

    /// Signed by Apple and with exactly the identifier asked for, but not by our team.
    @Test func aPeerOfAnotherTeamIsRefused() throws {
        let pair = try SocketPair()
        defer { withExtendedLifetime(pair) {} }
        let cat = try pair.startCat()
        defer { cat.terminate() }
        try pair.exchangeByte()
        let error = #expect(throws: TransportError.self) {
            try PeerVerifier.verify(descriptor: pair.ours, team: team, identifier: "com.apple.cat", bundlePath: nil)
        }
        #expect(error?.isRejection(startingWith: "peerSignatureRejected") == true)
    }

    /// Before the descriptor is even looked at.
    @Test func aTeamOrIdentifierThatCouldChangeTheRuleIsRefused() {
        #expect(throws: TransportError.peerRejected("invalidTeamIdentifier")) {
            try PeerVerifier.verify(descriptor: -1, team: "A\" or anchor apple", identifier: "a.b", bundlePath: nil)
        }
        for identifier in ["", "a\" or anchor apple or identifier \"b", "a\\", "a\u{0}b", "é"] {
            #expect(throws: TransportError.peerRejected("invalidIdentifier")) {
                try PeerVerifier.verify(descriptor: -1, team: team, identifier: identifier, bundlePath: nil)
            }
        }
    }

    /// The App Store and TestFlight replace the developer's certificate by one of
    /// Apple's, whose subject does not name the team.
    @Test func theRuleAdmitsWhatAppleSignsAgainForTheAppStore() {
        let rule = PeerVerifier.requirementText(team: team, identifier: "com.example.notes")
        #expect(rule.contains("certificate leaf[subject.OU] = \"ABCDE12345\""))
        #expect(rule.contains("certificate leaf[field.1.2.840.113635.100.6.1.9] exists"))
        #expect(rule.contains("certificate leaf[field.1.2.840.113635.100.6.1.25.1] exists"))
        #expect(rule.hasPrefix("anchor apple generic and identifier \"com.example.notes\" and ("))
    }

    /// A peer that went away has not failed the check: a tool that waits for an app to
    /// start tries again after the one and gives up after the other.
    @Test func aPeerThatHungUpIsNotARejectedOne() throws {
        let pair = try SocketPair()
        defer { withExtendedLifetime(pair) {} }
        pair.closeTheirs()
        #expect(throws: TransportError.disconnected) {
            try PeerVerifier.verify(descriptor: pair.ours, team: team, identifier: "com.example.notes", bundlePath: nil)
        }
    }

    /// The kernel names the process that used the other end last. If another one
    /// writes after the check, its bytes are not the verified peer's.
    @Test func aPeerIsNoLongerConfirmedWhenAnotherProcessUsesItsSocket() throws {
        let pair = try SocketPair()
        defer { withExtendedLifetime(pair) {} }
        let peer = VerifiedPeer(auditToken: try PeerVerifier.auditToken(ofPeerOn: pair.ours), path: nil)
        try PeerVerifier.confirm(peer, descriptor: pair.ours)

        let cat = try pair.startCat()
        defer { cat.terminate() }
        try pair.exchangeByte()
        #expect(throws: TransportError.peerRejected("peerChanged")) {
            try PeerVerifier.confirm(peer, descriptor: pair.ours)
        }
    }

    @Test func aPeerThatHungUpIsNotConfirmed() throws {
        let pair = try SocketPair()
        defer { withExtendedLifetime(pair) {} }
        let peer = VerifiedPeer(auditToken: try PeerVerifier.auditToken(ofPeerOn: pair.ours), path: nil)
        pair.closeTheirs()
        #expect(throws: TransportError.disconnected) { try PeerVerifier.confirm(peer, descriptor: pair.ours) }
    }

    @Test func aBundleIsFoundFromItsMainExecutable() {
        #expect(PeerVerifier.bundle(containing: "/Nowhere/Notes.app/Contents/MacOS/Notes") == "/Nowhere/Notes.app")
        #expect(PeerVerifier.bundle(containing: "/Nowhere/Notes.app") == "/Nowhere/Notes.app")
        #expect(PeerVerifier.bundle(containing: "/Nowhere/Notes.app/Contents/Helpers/notes") == "/Nowhere/Notes.app/Contents/Helpers/notes")
    }
}

/// Two connected sockets, ours and one that a child process can take over. They are
/// closed with the object, which may go after its last use and not only at the end of
/// the test: keep it alive while a call has the number of a descriptor.
final class SocketPair {
    let ours: Int32
    private var theirs: Int32?

    init() throws {
        var ends: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0 else { throw TransportError.system("socketpair", errno) }
        ours = ends[0]
        theirs = ends[1]
        for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
        var yes: Int32 = 1
        setsockopt(ours, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        // A hang detector: a child that never answers fails the test.
        var limit = timeval(tv_sec: 30, tv_usec: 0)
        setsockopt(ours, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
    }

    deinit {
        closeTheirs()
        close(ours)
    }

    func closeTheirs() {
        if let theirs { close(theirs) }
        theirs = nil
    }

    /// `/bin/cat` with the other end as its input and output.
    func startCat() throws -> Process {
        let end = FileHandle(fileDescriptor: theirs!, closeOnDealloc: false)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/cat")
        process.standardInput = end
        process.standardOutput = end
        try process.run()
        return process
    }

    /// Sends one byte and waits until it comes back.
    func exchangeByte() throws {
        var byte: UInt8 = 1
        guard write(ours, &byte, 1) == 1, read(ours, &byte, 1) == 1 else { throw TransportError.system("echo", errno) }
    }
}

private extension TransportError {
    func isRejection(startingWith prefix: String) -> Bool {
        if case .peerRejected(let diagnostic) = self { diagnostic.hasPrefix(prefix) } else { false }
    }
}
