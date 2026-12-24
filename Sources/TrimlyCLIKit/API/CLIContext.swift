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

    /// The id of this request. No other one has it. For a log, or to recognize the work.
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

    /// Nothing is checked or changed: the tool gets these texts as they are.
    public init(code: String, message: String, recovery: String? = nil) {
        self.code = code
        self.message = message
        self.recovery = recovery
    }
}

extension CLICommandError: LocalizedError {
    public var errorDescription: String? { message }
    public var recoverySuggestion: String? { recovery }
}
