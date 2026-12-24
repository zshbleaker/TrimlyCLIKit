//
//  CLIError.swift
//  TrimlyCLIKit
//
//  The one error a tool gets. The errors of the layers below say precisely what
//  happened; what a tool needs is how far it came, a word for scripts, and
//  whether it may try again.
//

import Foundation

/// Why a command did not return its output.
public struct CLIError: Error, Sendable {
    /// Where a command failed, in the order in which it gets there.
    ///
    /// A later minor version may add cases, so a `switch` over them needs an
    /// `@unknown default`.
    #if hasAttribute(nonexhaustive)
    @nonexhaustive
    #endif
    public enum Stage: String, Sendable {
        /// The tool is not set up for this: its place in the app, its entitlements, its
        /// Info.plist, or a value in the code.
        case configuration
        /// The tool or the app is not the one it must be.
        case identity
        /// The app does not run or is not ready.
        case launch
        /// The two did not understand each other.
        case `protocol`
        /// The connection failed.
        case transport
        /// The app said no.
        case remote
        /// The command was stopped, by the tool or at its request.
        case cancelled
    }

    /// What became of the command in the app.
    ///
    /// A later minor version may add cases, so a `switch` over them needs an
    /// `@unknown default`.
    #if hasAttribute(nonexhaustive)
    @nonexhaustive
    #endif
    public enum Outcome: Sendable {
        /// It was not sent, or the app turned it away before it began. Trying again cannot do
        /// anything twice.
        case notRun
        /// It ended with this error, or its output did not make it to the tool.
        case ended
        /// The connection was lost, or given up, after the command was sent. The app may have
        /// carried it out in full, in part or not at all. The library never sends it again.
        case unknown
    }

    /// How far the command came.
    public let stage: Stage
    /// A word for scripts. It stays the same in every version of the library.
    ///
    /// When the stage is ``Stage/remote``, it is the code of the ``CLICommandError`` the app
    /// threw, whether or not this tool knows it, or one of these:
    /// - `service-disabled`: see ``CLIServer/isEnabled``
    /// - `command-failed`: the app gives no reason
    ///
    /// The others:
    /// - configuration: `invalid-configuration`, `invalid-command-name`,
    ///   `missing-tool-version`, `tool-not-in-app`, `app-group-unavailable`,
    ///   `endpoint-directory-unavailable`, `socket-path-too-long`
    /// - identity: `unexpected-app`, `missing-team`, `app-rejected`, `tool-rejected`,
    ///   `different-app-copy`, `app-version-mismatch`
    /// - launch: `app-not-running`, `app-not-serving`, `app-still-starting`,
    ///   `app-start-timeout`, `app-open-failed`, `other-launch-timeout`,
    ///   `launch-ticket-not-writable`
    /// - protocol: `protocol-version-mismatch`, `unknown-service`, `unknown-app-state`,
    ///   `unknown-command`, `invalid-input`, `unsendable-input`, `input-too-large`,
    ///   `unsendable-output`, `output-too-large`, `unreadable-output`, `unreadable-message`,
    ///   `unexpected-message`
    /// - transport: `endpoint-missing`, `disconnected`, `timeout`, `system-error`,
    ///   `too-many-connections`
    /// - cancelled: `cancelled`
    ///
    /// A newer app can answer with a code that is not in this list.
    public let code: String
    /// What went wrong, for a person. The library's own messages are in English; those of a
    /// ``CLICommandError`` are the app's.
    public let message: String
    /// What a person can do about it, if the app said so. The library gives no advice, which
    /// depends on the product.
    public let recovery: String?
    /// Whether the app has carried out the command. Ask this before trying again.
    public let outcome: Outcome
    /// The error of a lower layer that led to this one, for diagnosis. It can contain paths and
    /// details of a signature.
    public let underlyingError: (any Error)?

    init(
        _ stage: Stage, _ code: String, _ message: String, recovery: String? = nil,
        outcome: Outcome = .notRun, underlying: (any Error)? = nil
    ) {
        self.stage = stage
        self.code = code
        self.message = message
        self.recovery = recovery
        self.outcome = outcome
        underlyingError = underlying
    }
}

extension CLIError: LocalizedError {
    public var errorDescription: String? { message }
    public var recoverySuggestion: String? { recovery }
}
