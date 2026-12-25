//
//  CLIContext.swift
//  TrimlyCLIKit
//
//  What a handler gets besides its input, and how it says no.
//

import Foundation

/// One running command, as its handler sees it. Can be used from any thread.
public struct CLIContext<Command: CLICommand>: Sendable {
    let base: RequestContext<CommandProgress>

    /// The id of this request. No other one has it, unless the tool chose it, see
    /// ``CLIClient/start(_:input:requestID:replyTimeout:onProgress:)``. For a log, or to
    /// recognize the work.
    public var requestID: UUID { base.requestID }

    /// Sends `progress` to the tool. Returns at once. Only the newest snapshot waits while
    /// the one before is being sent, so a snapshot must say where things stand and not what
    /// has changed. One that cannot be encoded or is too large is left out. After the
    /// handler has returned this does nothing.
    public func report(_ progress: Command.Progress) {
        base.report(.snapshot(progress))
    }

    /// Whether the handler should stop, because the tool asked for it or went away. The same
    /// as `Task.isCancelled` in the handler's own task, for code outside of it.
    public var isCancelled: Bool { base.isCancelled }

    /// Whether anybody waits for the answer. It tells a handler that was cancelled why: true
    /// when the tool asked it to stop and wants to hear how it ended, false when the tool went
    /// away and what the handler returns is not sent.
    ///
    /// For work that is to go on when its tool is gone, and stop when somebody says so.
    public var isToolWaiting: Bool { base.isToolWaiting }
}

/// An error that a handler throws for the tool to see.
///
/// The tool gets it as a ``CLIError`` of the stage ``CLIError/Stage/remote`` with the same
/// code and texts. Whatever else a handler throws is only reported as `command-failed`,
/// since it may say things that are not meant for the tool.
public struct CLICommandError: Error, Equatable, Sendable {
    /// For scripts, such as `note-not-found`. Keep it the same in every version.
    public let code: String
    /// What went wrong, for a person.
    public let message: String
    /// What a person can do about it.
    public let recovery: String?
    let details: ErrorDetails?

    /// Nothing is checked or changed: the tool gets these texts as they are.
    public init(code: String, message: String, recovery: String? = nil) {
        self.init(code, message, recovery, nil)
    }

    /// An error with something in it for a script or for the tool's own logic: the candidates
    /// of an ambiguous name, the revision that is in the way. The tool reads it with
    /// ``CLIError/details(as:)``.
    ///
    /// `details` travels like the output of a command. If it cannot be encoded, or the error
    /// is too large with it, the tool gets the error without it, and the app a
    /// ``CLIServerEvent/commandFailed(name:request:_:)``. A tool that was built with version 1.0
    /// of the library does not see it.
    public init<Details: Encodable & Sendable>(
        code: String, message: String, recovery: String? = nil, details: Details
    ) {
        self.init(code, message, recovery, ErrorDetails(value: details))
    }

    private init(_ code: String, _ message: String, _ recovery: String?, _ details: ErrorDetails?) {
        self.code = code
        self.message = message
        self.recovery = recovery
        self.details = details
    }

    var withoutDetails: CLICommandError { CLICommandError(code: code, message: message, recovery: recovery) }
}

extension CLICommandError: LocalizedError {
    public var errorDescription: String? { message }
    public var recoverySuggestion: String? { recovery }
}
