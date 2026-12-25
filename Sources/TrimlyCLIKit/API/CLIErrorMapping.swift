//
//  CLIErrorMapping.swift
//  TrimlyCLIKit
//
//  From the errors of the layers below to a `CLIError`: every code there is, in one
//  file. The codes are listed for users at `CLIError.code`.
//

import Foundation

extension CLIError {
    /// - Parameter isRequestSent: whether the app may have the request. Errors that are known to
    ///   come from before that say so whatever this is.
    init(_ error: any Error, isRequestSent: Bool) {
        let outcome: Outcome = isRequestSent ? .unknown : .notRun
        switch error {
        case let error as CLIError: self = error
        case let error as CommandFailure: self.init(error)
        case let error as EndpointError: self.init(error)
        case let error as LaunchError: self.init(error)
        // Thrown as it is, it means that the app did not get the request.
        case let error as TransportError: self.init(error, outcome: .notRun)
        case let error as ExchangeError: self.init(error, outcome: outcome)
        case is EncodingError, is MessageJSON.Failure:
            self.init(.protocol, "unsendable-input", "The command's input could not be encoded.", underlying: error)
        case is DecodingError:
            self.init(
                .protocol, "unreadable-message", "The app's message could not be read.",
                outcome: outcome, underlying: error
            )
        case is CancellationError:
            self.init(.cancelled, "cancelled", "The command was given up.", outcome: outcome)
        default:
            self.init(
                .transport, "system-error", "The command failed: \(error.localizedDescription)",
                outcome: outcome, underlying: error
            )
        }
    }

    // MARK: The app's answers

    private init(_ failure: CommandFailure) {
        let body = failure.body
        guard body.source != ErrorBody.Source.command else {
            self.init(
                .remote, body.code, body.message, recovery: body.recovery, outcome: .ended, appMessage: failure.payload
            )
            return
        }
        let (stage, outcome): (Stage, Outcome) = switch ServiceCode(rawValue: body.code) {
        case .toolRejected: (.identity, .notRun)
        case .tooManyConnections: (.transport, .notRun)
        case .unknownService, .protocolMismatch, .unreadableMessage, .unknownCommand, .invalidInput: (.protocol, .notRun)
        case .serviceDisabled: (.remote, .notRun)
        case .commandFailed: (.remote, .ended)
        case .cancelled: (.cancelled, .ended)
        case .unsendableOutput, .outputTooLarge: (.protocol, .ended)
        // From a newer app.
        case nil: (.protocol, failure.isForRequest ? .unknown : .notRun)
        }
        self.init(
            stage, body.code, body.message, recovery: body.recovery, outcome: outcome, appMessage: failure.payload
        )
    }

    static func unreadableOutput(_ error: any Error) -> CLIError {
        CLIError(
            .protocol, "unreadable-output", "The command's output could not be read.", outcome: .ended, underlying: error
        )
    }

    // MARK: What the tool finds wrong

    static func invalidCommandName(_ name: String) -> CLIError {
        CLIError(.configuration, "invalid-command-name", "“\(name)” cannot be the name of a command.")
    }

    static let missingToolVersion = CLIError(
        .configuration, "missing-tool-version",
        "The command-line tool has no version and build number in its executable."
    )

    static func versionMismatch(app: CLIAppInfo, tool: CLIVersion?) -> CLIError {
        func text(_ version: CLIVersion?) -> String { version?.description ?? "of unknown version" }
        return CLIError(
            .identity, "app-version-mismatch",
            "The running app is \(text(app.version)); the command-line tool is \(text(tool)).", app: app
        )
    }

    static let serviceDisabled = CLIError(
        .remote, ServiceCode.serviceDisabled.rawValue, "The app's command-line service is switched off."
    )

    static func protocolMismatch(appMajor: Int, app: CLIAppInfo? = nil) -> CLIError {
        let own = CommandProtocol.version.major
        return CLIError(
            .protocol, ServiceCode.protocolMismatch.rawValue,
            "The app speaks version \(appMajor) of the protocol; the command-line tool speaks version \(own).",
            underlying: ExchangeError.protocolMismatch(peerMajor: appMajor, expected: own), app: app
        )
    }

    static let unknownService = CLIError(
        .protocol, ServiceCode.unknownService.rawValue, "The app offers another service than the command-line tool needs."
    )

    static let unknownState = CLIError(
        .protocol, "unknown-app-state", "The app is in a state that the command-line tool does not know."
    )

    // MARK: Errors of the layers below

    private init(_ error: EndpointError) {
        let (stage, code): (Stage, String) = switch error {
        case .invalidConfiguration: (.configuration, "invalid-configuration")
        case .toolNotInsideApp: (.configuration, "tool-not-in-app")
        case .unexpectedApp: (.identity, "unexpected-app")
        case .noTeamIdentifier: (.identity, "missing-team")
        case .groupUnavailable: (.configuration, "app-group-unavailable")
        case .directoryUnavailable: (.configuration, "endpoint-directory-unavailable")
        case .socketPathTooLong: (.configuration, "socket-path-too-long")
        }
        self.init(stage, code, error.localizedDescription, underlying: error)
    }

    private init(_ error: LaunchError) {
        let code = switch error {
        case .notRunning: "app-not-running"
        case .notServing: "app-not-serving"
        case .otherLaunchTimedOut: "other-launch-timeout"
        case .stillStarting: "app-still-starting"
        case .startTimedOut: "app-start-timeout"
        case .ticketNotWritable: "launch-ticket-not-writable"
        case .openFailed: "app-open-failed"
        }
        self.init(.launch, code, error.localizedDescription, underlying: error)
    }

    private init(_ error: TransportError, outcome: Outcome) {
        switch error {
        case .endpointMissing:
            self.init(.transport, "endpoint-missing", "The app does not answer.", outcome: outcome, underlying: error)
        case .system:
            self.init(.transport, "system-error", "The connection to the app failed.", outcome: outcome, underlying: error)
        case .peerRejected:
            self.init(
                .identity, "app-rejected", "The app that answered does not have the expected signature.",
                outcome: outcome, underlying: error
            )
        case .differentAppInstance:
            self.init(.identity, "different-app-copy", "Another copy of the app is running.", underlying: error)
        case .timeout:
            self.init(.transport, "timeout", "The app did not answer in time.", outcome: outcome, underlying: error)
        case .disconnected:
            self.init(.transport, "disconnected", "The app closed the connection.", outcome: outcome, underlying: error)
        case .frame:
            self.init(
                .protocol, "unreadable-message", "The app's message could not be read.",
                outcome: outcome, underlying: error
            )
        }
    }

    private init(_ error: ExchangeError, outcome: Outcome) {
        switch error {
        case .requestTooLarge(let bytes, let limit):
            self.init(
                .protocol, "input-too-large",
                "The command's input is too large to send (\(bytes) bytes; the limit is \(limit)).", underlying: error
            )
        case .protocolMismatch(let major, _):
            self = .protocolMismatch(appMajor: major)
        case .outcomeUnknown(let cause):
            self.init(cause, outcome: .unknown)
        case .unreadableMessage, .nestedTooDeep:
            self.init(
                .protocol, "unreadable-message", "The app's message could not be read.",
                outcome: outcome, underlying: error
            )
        case .unexpectedMessage, .progressForAnotherRequest, .replyToAnotherRequest, .replyWithoutRequestID,
             .alreadyPerformed, .unexpectedClientMessage:
            self.init(
                .protocol, "unexpected-message", "The app sent something that does not belong here.",
                outcome: outcome, underlying: error
            )
        }
    }
}
