//
//  CommandCodec.swift
//  TrimlyCLIKit
//
//  The library's own protocol for `Connector` and `Service`.
//
//  Neither knows the types of a command, and they do not need to: a request and
//  a result are encoded and decoded where the command is known, and pass
//  through here as the bytes of the whole message.
//

import Foundation

struct CommandRequest: Sendable {
    let id: UUID
    let operation: String
    /// The whole ``RequestMessage``.
    let payload: Data

    /// The tool's. Throws before anything is sent when the input cannot be.
    init<Command: CLICommand>(_ command: Command.Type, input: Command.Input, id: UUID = UUID()) throws {
        self.id = id
        operation = Command.name
        payload = try MessageJSON.encode(RequestMessage(id: id, operation: operation, input: input))
        guard payload.count <= Limits.maximumPayload else {
            throw ExchangeError.requestTooLarge(bytes: payload.count, limit: Limits.maximumPayload)
        }
    }

    /// The app's.
    init(received payload: Data) throws {
        struct Request: Decodable {
            var type: String
            var id: UUID
            var operation: String
        }
        let request = try MessageJSON.decode(Request.self, from: payload)
        guard request.type == MessageType.request else { throw CommandCodec.Unexpected.message(request.type) }
        id = request.id
        operation = request.operation
        self.payload = payload
    }
}

enum CommandReply: Sendable {
    /// The whole ``ResultMessage``.
    case result(Data)
    case failure(UUID?, ErrorBody)
}

enum CommandProgress: Sendable {
    /// The app's. It is encoded when its turn comes, which most never have.
    case snapshot(any Codable & Sendable)
    /// The whole ``EventMessage``, in the tool.
    case message(Data)
}

/// An error message, as the tool throws it.
struct CommandFailure: Error {
    /// False when the app did not say which request it is for, and so never read it.
    let isForRequest: Bool
    let body: ErrorBody
    /// The whole ``ErrorMessage``, for the details in it.
    var payload: Data?
}

struct CommandCodec: ExchangeCodec {
    typealias Hello = ToolHandshake
    typealias Welcome = AppHandshake
    typealias Request = CommandRequest
    typealias Progress = CommandProgress
    typealias Reply = CommandReply
    typealias Failure = CommandFailure

    /// In the app: a first message that is something else.
    enum Unexpected: Error {
        case service(String)
        case message(String)
    }

    /// What the tool asks of an app before it sends a command. Nil when it only wants to
    /// know what the app says about itself.
    struct Requirement: Sendable {
        var toolVersion: CLIVersion?
        var policy: CLIVersionPolicy
        /// The command is declared to be answered while the service is off. Whether it is, the
        /// app says when it gets the request.
        var allowsDisabled = false
    }

    var requirement: Requirement?

    func requestID(of request: CommandRequest) -> UUID { request.id }

    // MARK: Tool side

    func encode(hello: ToolHandshake) throws -> Data { try MessageJSON.encode(hello) }
    func encode(request: CommandRequest) throws -> Data { request.payload }
    func encode(cancel requestID: UUID) throws -> Data { try MessageJSON.encode(CancelMessage(id: requestID)) }

    func decodeServerMessage(_ payload: Data, in phase: ExchangePhase) throws -> ServerMessage<CommandCodec> {
        let header = try MessageJSON.decode(MessageHeader.self, from: payload)
        switch (header.type, phase) {
        case (MessageType.handshake, .handshake):
            guard header.service == CommandProtocol.service else { throw CLIError.unknownService }
            // The rest of another major's handshake may look different.
            if let major = header.protocol?.major, major != CommandProtocol.version.major {
                let app = (try? MessageJSON.decode(AppHandshake.self, from: payload)).map { CLIAppInfo($0) }
                throw CLIError.protocolMismatch(appMajor: major, app: app)
            }
            return .welcome(try MessageJSON.decode(AppHandshake.self, from: payload))
        case (MessageType.event, .request):
            guard let id = header.id else { throw ExchangeError.unreadableMessage }
            return .progress(id, .message(payload))
        case (MessageType.result, .request):
            return .reply(header.id, .result(payload))
        case (MessageType.error, _):
            let body = try MessageJSON.decode(ErrorMessage.self, from: payload).error
            return .failure(header.id, CommandFailure(
                isForRequest: header.id != nil, body: body, payload: payload
            ))
        default:
            return .other(type: header.type)
        }
    }

    func protocolMajor(of welcome: AppHandshake) -> Int { welcome.protocol.major }

    func validate(_ welcome: AppHandshake, appPath: String) throws {
        let app = CLIAppInfo(welcome)
        guard app.path == appPath else {
            throw CLIError(TransportError.differentAppInstance(app.path), isRequestSent: false).answered(by: app)
        }
        guard let requirement else { return }
        if case .sameBuild = requirement.policy {
            guard let version = app.version, version == requirement.toolVersion else {
                throw CLIError.versionMismatch(app: app, tool: requirement.toolVersion)
            }
        }
        switch welcome.state {
        case AppHandshake.State.ready, AppHandshake.State.starting: break
        case AppHandshake.State.disabled where requirement.allowsDisabled: break
        case AppHandshake.State.disabled: throw CLIError.serviceDisabled.answered(by: app)
        default: throw CLIError.unknownState.answered(by: app)
        }
    }

    func isStarting(_ welcome: AppHandshake) -> Bool { welcome.state == AppHandshake.State.starting }

    // MARK: App side

    func decodeHello(_ payload: Data) throws -> ToolHandshake {
        let header = try MessageJSON.decode(MessageHeader.self, from: payload)
        guard header.type == MessageType.handshake else { throw Unexpected.message(header.type) }
        guard let service = header.service, let version = header.protocol else { throw ExchangeError.unreadableMessage }
        guard service == CommandProtocol.service else { throw Unexpected.service(service) }
        guard version.major == CommandProtocol.version.major else {
            // Only good for a refusal.
            return ToolHandshake(protocol: version)
        }
        return try MessageJSON.decode(ToolHandshake.self, from: payload)
    }

    func protocolMajor(of hello: ToolHandshake) -> Int { hello.protocol.major }
    func decodeRequest(_ payload: Data) throws -> CommandRequest { try CommandRequest(received: payload) }

    func decodeCancel(_ payload: Data) throws -> UUID {
        let cancel = try MessageJSON.decode(CancelMessage.self, from: payload)
        guard cancel.type == MessageType.cancel else { throw Unexpected.message(cancel.type) }
        return cancel.id
    }

    func encode(welcome: AppHandshake) throws -> Data { try MessageJSON.encode(welcome) }

    func encode(progress: CommandProgress, for requestID: UUID, sequence: Int) throws -> Data {
        func event(_ progress: some Codable) throws -> Data {
            try MessageJSON.encode(EventMessage(id: requestID, sequence: sequence, progress: progress))
        }
        switch progress {
        case .snapshot(let snapshot): return try event(snapshot)
        case .message(let payload): return payload
        }
    }

    func encode(reply: CommandReply) throws -> Data {
        switch reply {
        case .result(let payload): payload
        case .failure(let id, let body): try MessageJSON.encode(ErrorMessage(id: id, error: body))
        }
    }

    func refusal(for reason: RefusalReason) -> CommandReply {
        let body = switch reason {
        case .peerRejected:
            ErrorBody(.toolRejected, "The app did not accept the command-line tool.")
        case .tooManyConnections:
            ErrorBody(.tooManyConnections, "The app is busy with too many commands.")
        case .protocolMismatch(let major):
            ErrorBody(
                .protocolMismatch,
                "The command-line tool speaks version \(major) of the protocol; the app speaks version \(CommandProtocol.version.major)."
            )
        case .unreadableHello(Unexpected.service):
            ErrorBody(.unknownService, "The app does not offer the service that was asked for.")
        case .unreadableHello, .unreadableRequest:
            ErrorBody(.unreadableMessage, "The app could not read a message of the command-line tool.")
        }
        return .failure(nil, body)
    }

    func oversizedReply(for requestID: UUID, bytes: Int, limit: Int) -> CommandReply {
        .failure(requestID, ErrorBody(
            .outputTooLarge, "The command's output is too large to send (\(bytes) bytes; the limit is \(limit)).",
            details: ErrorDetails(value: OutputSize(bytes: bytes, limit: limit))
        ))
    }
}
