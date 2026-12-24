//
//  CLIErrorTests.swift
//  TrimlyCLIKitTests
//
//  Every error of the layers below, and the one a tool makes of it. Scripts compare
//  the codes, so a row may be added but not changed.
//

import Foundation
import Testing
@testable import TrimlyCLIKit

@Suite("Client errors")
struct CLIErrorTests {
    private func check(_ rows: [(any Error, Verdict)], isRequestSent: Bool, _ location: SourceLocation = #_sourceLocation) {
        for (error, expected) in rows {
            let found = CLIError(error, isRequestSent: isRequestSent)
            #expect(Verdict(found) == expected, "\(error)", sourceLocation: location)
            #expect(!found.message.isEmpty, sourceLocation: location)
            #expect(found.recovery == nil, sourceLocation: location)
            #expect(found.errorDescription == found.message, sourceLocation: location)
        }
    }

    @Test func beforeTheRequest() {
        check([
            (EndpointError.invalidConfiguration(.groupSuffix), Verdict(.configuration, "invalid-configuration", .notRun)),
            (EndpointError.toolNotInsideApp, Verdict(.configuration, "tool-not-in-app", .notRun)),
            (EndpointError.unexpectedApp(bundleIdentifier: nil), Verdict(.identity, "unexpected-app", .notRun)),
            (EndpointError.noTeamIdentifier, Verdict(.identity, "missing-team", .notRun)),
            (EndpointError.groupUnavailable("x"), Verdict(.configuration, "app-group-unavailable", .notRun)),
            (EndpointError.directoryUnavailable(1), Verdict(.configuration, "endpoint-directory-unavailable", .notRun)),
            (EndpointError.socketPathTooLong(bytes: 200), Verdict(.configuration, "socket-path-too-long", .notRun)),

            (LaunchError.notRunning, Verdict(.launch, "app-not-running", .notRun)),
            (LaunchError.notServing, Verdict(.launch, "app-not-serving", .notRun)),
            (LaunchError.otherLaunchTimedOut(after: .seconds(1)), Verdict(.launch, "other-launch-timeout", .notRun)),
            (LaunchError.stillStarting(after: nil), Verdict(.launch, "app-still-starting", .notRun)),
            (LaunchError.startTimedOut(after: .seconds(1)), Verdict(.launch, "app-start-timeout", .notRun)),
            (LaunchError.ticketNotWritable, Verdict(.launch, "launch-ticket-not-writable", .notRun)),
            (LaunchError.openFailed("no"), Verdict(.launch, "app-open-failed", .notRun)),

            (TransportError.endpointMissing, Verdict(.transport, "endpoint-missing", .notRun)),
            (TransportError.system("connect", 1), Verdict(.transport, "system-error", .notRun)),
            (TransportError.peerRejected("x"), Verdict(.identity, "app-rejected", .notRun)),
            (TransportError.differentAppInstance("/x"), Verdict(.identity, "different-app-copy", .notRun)),
            (TransportError.timeout, Verdict(.transport, "timeout", .notRun)),
            (TransportError.disconnected, Verdict(.transport, "disconnected", .notRun)),
            (TransportError.frame(.truncated), Verdict(.protocol, "unreadable-message", .notRun)),

            (ExchangeError.unexpectedMessage(type: "x", phase: .handshake), Verdict(.protocol, "unexpected-message", .notRun)),
            (ExchangeError.unreadableMessage, Verdict(.protocol, "unreadable-message", .notRun)),
            (CancellationError(), Verdict(.cancelled, "cancelled", .notRun)),
            (Trouble(text: "?"), Verdict(.transport, "system-error", .notRun)),
        ], isRequestSent: false)
    }

    @Test func afterTheRequest() {
        check([
            // These say themselves that the app does not have it.
            (TransportError.disconnected, Verdict(.transport, "disconnected", .notRun)),
            (ExchangeError.requestTooLarge(bytes: 2, limit: 1), Verdict(.protocol, "input-too-large", .notRun)),

            (ExchangeError.outcomeUnknown(.disconnected), Verdict(.transport, "disconnected", .unknown)),
            (ExchangeError.outcomeUnknown(.timeout), Verdict(.transport, "timeout", .unknown)),
            (ExchangeError.outcomeUnknown(.frame(.truncated)), Verdict(.protocol, "unreadable-message", .unknown)),
            (ExchangeError.unexpectedMessage(type: "x", phase: .request), Verdict(.protocol, "unexpected-message", .unknown)),
            (ExchangeError.unreadableMessage, Verdict(.protocol, "unreadable-message", .unknown)),
            (ExchangeError.progressForAnotherRequest, Verdict(.protocol, "unexpected-message", .unknown)),
            (ExchangeError.replyToAnotherRequest, Verdict(.protocol, "unexpected-message", .unknown)),
            (ExchangeError.replyWithoutRequestID, Verdict(.protocol, "unexpected-message", .unknown)),
            (CancellationError(), Verdict(.cancelled, "cancelled", .unknown)),
            (Trouble(text: "?"), Verdict(.transport, "system-error", .unknown)),
        ], isRequestSent: true)
    }

    @Test func fromTheApp() {
        let expected: [ServiceCode: Verdict] = [
            .toolRejected: Verdict(.identity, "tool-rejected", .notRun),
            .tooManyConnections: Verdict(.transport, "too-many-connections", .notRun),
            .unknownService: Verdict(.protocol, "unknown-service", .notRun),
            .protocolMismatch: Verdict(.protocol, "protocol-version-mismatch", .notRun),
            .unreadableMessage: Verdict(.protocol, "unreadable-message", .notRun),
            .serviceDisabled: Verdict(.remote, "service-disabled", .notRun),
            .unknownCommand: Verdict(.protocol, "unknown-command", .notRun),
            .invalidInput: Verdict(.protocol, "invalid-input", .notRun),
            .commandFailed: Verdict(.remote, "command-failed", .ended),
            .cancelled: Verdict(.cancelled, "cancelled", .ended),
            .unsendableOutput: Verdict(.protocol, "unsendable-output", .ended),
            .outputTooLarge: Verdict(.protocol, "output-too-large", .ended),
        ]
        for code in ServiceCode.allCases {
            let failure = CommandFailure(isForRequest: true, body: ErrorBody(code, "text"))
            #expect(Verdict(CLIError(failure, isRequestSent: true)) == expected[code])
        }
    }

    /// The app may use a word the library uses too. The stage tells them apart.
    @Test func theAppsOwnCodesAreItsOwn() {
        let body = ErrorBody(CLICommandError(code: "unknown-command", message: "?"))
        let error = CLIError(CommandFailure(isForRequest: true, body: body), isRequestSent: true)
        #expect(Verdict(error) == Verdict(.remote, "unknown-command", .ended))
    }

    @Test func theCauseIsKeptForDiagnosis() {
        let error = CLIError(TransportError.peerRejected("wrong team"), isRequestSent: false)
        #expect(error.underlyingError as? TransportError == .peerRejected("wrong team"))
        #expect(!error.message.contains("wrong team"))
    }
}
