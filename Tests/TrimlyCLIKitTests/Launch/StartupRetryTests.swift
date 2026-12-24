//
//  StartupRetryTests.swift
//  TrimlyCLIKitTests
//
//  Which failures a tool waits out while its app starts. An app that is busy
//  starting can miss the handshake's time limit, so a timeout is one of them.
//

import Testing
@testable import TrimlyCLIKit

@Suite("Startup retry")
struct StartupRetryTests {
    @Test(arguments: [TransportError.endpointMissing, .disconnected, .timeout])
    func whatAStartingAppCausesIsWaitedOut(error: TransportError) {
        #expect(error.passesDuringStartup)
    }

    @Test(arguments: [
        TransportError.peerRejected("x"),
        .differentAppInstance("/Applications/Notes.app"),
        .system("connect", 13),
        .frame(.invalidLength(0)),
    ])
    func realAnswersAreNot(error: TransportError) {
        #expect(!error.passesDuringStartup)
    }
}
