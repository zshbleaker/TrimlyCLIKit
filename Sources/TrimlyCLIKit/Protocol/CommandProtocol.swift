//
//  CommandProtocol.swift
//  TrimlyCLIKit
//
//  The messages of the library's own protocol, version 1.1:
//
//      tool → app   handshake   service, protocol, client
//      app → tool   handshake   service, protocol, instance, state, commands, app
//      tool → app   request     id, operation, input
//      app → tool   event       id, sequence, progress
//      tool → app   cancel      id
//      app → tool   result      id, output
//      app → tool   error       id, error; without an id when the app turned the
//                               tool away before it knew the request
//
//  Every message is one JSON object that names its `type`. How values are written
//  is in `MessageJSON`.
//
//  Another major version is refused. A minor version may only add: optional
//  fields, which an older peer ignores, and codes and states, which an older
//  tool must be able to fail on in a sensible way. The library's own version has
//  nothing to do with either number.
//
//      1.1   `error.details`; a tool may ask an app that is `disabled`
//
//  So that two majors can still tell each other what is wrong, these keep their
//  form in every version: `type`, `service` and `protocol` of a handshake, and the
//  whole `error` message.
//

import Foundation

enum CommandProtocol {
    /// Tells this protocol from another one on the same socket.
    static let service = "TrimlyCLIKit"
    static let version = ProtocolVersion(major: 1, minor: 1)
}

struct ProtocolVersion: Codable, Equatable, Sendable {
    var major: Int
    var minor: Int
}

enum MessageType {
    static let handshake = "handshake"
    static let request = "request"
    static let event = "event"
    static let cancel = "cancel"
    static let result = "result"
    static let error = "error"
}

/// What a message must have before the rest of it is looked at.
struct MessageHeader: Decodable {
    var type: String
    var id: UUID?
    var service: String?
    var `protocol`: ProtocolVersion?
}

// MARK: - Handshake

/// A tool or an app, as it describes itself. Nobody trusts this: who the peer is
/// has been settled by its signature.
struct Program: Codable, Equatable, Sendable {
    var version: String?
    var build: String?
    /// Only of an app.
    var path: String?

    init(_ version: CLIVersion?, path: String? = nil) {
        self.version = version?.version
        build = version?.build
        self.path = path
    }

    var fullVersion: CLIVersion? {
        guard let version, let build else { return nil }
        return CLIVersion(version: version, build: build)
    }
}

struct ToolHandshake: Codable, Equatable, Sendable {
    var type = MessageType.handshake
    var service = CommandProtocol.service
    var `protocol` = CommandProtocol.version
    var client: Program?
}

struct AppHandshake: Codable, Equatable, Sendable {
    enum State {
        static let ready = "ready"
        /// Not sent by this version, which only serves an app that is ready.
        static let starting = "starting"
        /// Every request is refused, except those of a command that is declared to be
        /// answered all the same. The app decides that when it is asked. An app of version
        /// 1.0 refuses them all.
        static let disabled = "disabled"
    }

    var type = MessageType.handshake
    var service = CommandProtocol.service
    var `protocol` = CommandProtocol.version
    /// Names one run of the app.
    var instance: UUID
    var state: String
    /// The names of the commands the app answers, sorted.
    var commands: [String]
    var app: Program
}

// MARK: - The request and its answers

struct RequestMessage<Input: Codable>: Codable {
    var type = MessageType.request
    var id: UUID
    var operation: String
    var input: Input
}

struct EventMessage<Progress: Codable>: Codable {
    var type = MessageType.event
    var id: UUID
    /// Counts from 1. A number is missing when a snapshot was not sent.
    var sequence: Int
    var progress: Progress
}

struct CancelMessage: Codable {
    var type = MessageType.cancel
    var id: UUID
}

struct ResultMessage<Output: Codable>: Codable {
    var type = MessageType.result
    var id: UUID
    var output: Output
}

struct ErrorMessage: Codable, Equatable {
    var type = MessageType.error
    var id: UUID?
    var error: ErrorBody
}

/// `details` is only written here. Which type it has is known where the error is looked
/// at, and that reads it from the bytes of the whole message.
struct ErrorBody: Codable, Equatable, Sendable {
    enum Source {
        /// The command's own error. The code is the app's.
        static let command = "command"
        /// The library's. The code is a ``ServiceCode``, or a newer one.
        static let service = "service"
    }

    var source: String
    var code: String
    var message: String
    var recovery: String?
    /// Since 1.1, and nil in a message that was read.
    var details: ErrorDetails?

    init(_ error: CLICommandError) {
        source = Source.command
        code = error.code
        message = error.message
        recovery = error.recovery
        details = error.details
    }

    init(_ code: ServiceCode, _ message: String, details: ErrorDetails? = nil) {
        source = Source.service
        self.code = code.rawValue
        self.message = message
        self.details = details
    }

    private enum CodingKeys: CodingKey {
        case source, code, message, recovery, details
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        source = try container.decode(String.self, forKey: .source)
        code = try container.decode(String.self, forKey: .code)
        message = try container.decode(String.self, forKey: .message)
        recovery = try container.decodeIfPresent(String.self, forKey: .recovery)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(source, forKey: .source)
        try container.encode(code, forKey: .code)
        try container.encode(message, forKey: .message)
        try container.encodeIfPresent(recovery, forKey: .recovery)
        try container.encodeIfPresent(details, forKey: .details)
    }
}

/// A value of any type, on its way into an error message.
struct ErrorDetails: Encodable, Equatable, Sendable {
    let value: any Encodable & Sendable

    func encode(to encoder: any Encoder) throws {
        // Not `value.encode(to:)`, which would go past what `MessageJSON` does to a date.
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }

    /// Whether a tool would get the same.
    static func == (left: ErrorDetails, right: ErrorDetails) -> Bool {
        (try? MessageJSON.encode(left)) == (try? MessageJSON.encode(right))
    }
}

/// An error message, for its details alone.
struct DetailsMessage<Details: Decodable>: Decodable {
    struct Body: Decodable {
        var details: Details
    }
    var error: Body
}

/// The details of ``ServiceCode/outputTooLarge``, which are promised at `CLIError.code`.
struct OutputSize: Encodable, Sendable {
    var bytes: Int
    var limit: Int
}

/// The errors the library reports from the app's side.
enum ServiceCode: String, CaseIterable {
    case toolRejected = "tool-rejected"
    case tooManyConnections = "too-many-connections"
    case unknownService = "unknown-service"
    case protocolMismatch = "protocol-version-mismatch"
    case unreadableMessage = "unreadable-message"
    case serviceDisabled = "service-disabled"
    case unknownCommand = "unknown-command"
    case invalidInput = "invalid-input"
    case commandFailed = "command-failed"
    case cancelled = "cancelled"
    case unsendableOutput = "unsendable-output"
    case outputTooLarge = "output-too-large"
}
