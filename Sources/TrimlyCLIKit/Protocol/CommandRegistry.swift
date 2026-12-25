//
//  CommandRegistry.swift
//  TrimlyCLIKit
//
//  Which handler answers which command. The one place where a command's types
//  are erased: a route takes the bytes of a request and returns those of its
//  reply, and what goes wrong in between becomes an error the tool may see.
//

import Foundation
import Synchronization

final class CommandRegistry: Sendable {
    typealias Route = @Sendable (CommandRequest, RequestContext<CommandProgress>) async -> CommandReply

    typealias Preparation = @Sendable () async throws -> Void

    private struct Entry {
        let route: Route
        let isAnsweredWhileDisabled: Bool
    }

    private struct State {
        var entries: [String: Entry] = [:]
        /// Not nil once the registry is frozen.
        var preparation: Preparation?
        var isEnabled = true
    }

    private let state = Mutex(State())
    private let version: CLIVersion?
    private let instance = UUID()
    private let onEvent: @Sendable (CLIServerEvent) -> Void

    init(version: CLIVersion?, onEvent: @escaping @Sendable (CLIServerEvent) -> Void) {
        self.version = version
        self.onEvent = onEvent
    }

    var isEnabled: Bool {
        get { state.withLock { $0.isEnabled } }
        set { state.withLock { $0.isEnabled = newValue } }
    }

    // MARK: Registering

    func add<Command: CLICommand>(
        _ command: Command.Type,
        handler: @escaping @Sendable (Command.Input, CLIContext<Command>) async throws -> Command.Output
    ) throws {
        let name = Command.name
        guard CommandName.isValid(name) else { throw CLIServerError.invalidCommandName(name) }
        let entry = Entry(route: route(to: handler), isAnsweredWhileDisabled: Command.isAnsweredWhileDisabled)
        try state.withLock { state in
            guard state.preparation == nil else { throw CLIServerError.alreadyStarted }
            guard state.entries[name] == nil else { throw CLIServerError.duplicateCommand(name) }
            state.entries[name] = entry
        }
    }

    /// - Parameter preparation: what has to be done before the handlers run. The first one
    ///   counts, as does the first start.
    func freeze(preparing preparation: @escaping Preparation) {
        state.withLock { $0.preparation = $0.preparation ?? preparation }
    }

    // MARK: Answering

    /// The answers of an app at `appPath`, after the preparation. Call it once the registry is
    /// frozen, and only while this process has the endpoint.
    func handlers(appPath: String) async throws -> ExchangeHandlers<CommandCodec> {
        let (entries, preparation) = state.withLock { ($0.entries, $0.preparation) }
        try await preparation?()
        let commands = entries.keys.sorted()
        let app = Program(version, path: appPath)
        let welcome: @Sendable (ToolHandshake) -> AppHandshake = { [self] _ in
            AppHandshake(
                instance: instance, state: isEnabled ? AppHandshake.State.ready : AppHandshake.State.disabled,
                commands: commands, app: app
            )
        }
        return ExchangeHandlers(quickWelcome: welcome, welcome: welcome, handle: { [self] request, context in
            let entry = entries[request.operation]
            // Again: it may have been switched off since the handshake. And the tool may think
            // otherwise about which commands are exceptions.
            guard isEnabled || entry?.isAnsweredWhileDisabled == true else {
                return .failure(request.id, ErrorBody(.serviceDisabled, CLIError.serviceDisabled.message))
            }
            guard let entry else {
                return .failure(request.id, ErrorBody(.unknownCommand, "The app does not know this command."))
            }
            return await entry.route(request, context)
        })
    }

    private func route<Command: CLICommand>(
        to handler: @escaping @Sendable (Command.Input, CLIContext<Command>) async throws -> Command.Output
    ) -> Route {
        { [onEvent] request, context in
            func failure(_ code: ServiceCode, _ message: String, _ error: any Error) -> CommandReply {
                onEvent(.commandFailed(name: request.operation, request: request.id, error))
                return .failure(request.id, ErrorBody(code, message))
            }

            let input: Command.Input
            do {
                input = try MessageJSON.decode(RequestMessage<Command.Input>.self, from: request.payload).input
            } catch {
                return failure(.invalidInput, "The app could not read the command's input.", error)
            }
            let output: Command.Output
            do {
                output = try await handler(input, CLIContext(base: context))
            } catch let error as CLICommandError {
                var reply = CommandReply.failure(request.id, ErrorBody(error))
                if error.details != nil {
                    do {
                        try Self.checkSize(of: reply)
                    } catch let problem {
                        // The error is worth more than its details.
                        onEvent(.commandFailed(name: request.operation, request: request.id, problem))
                        reply = .failure(request.id, ErrorBody(error.withoutDetails))
                    }
                }
                return reply
            } catch is CancellationError where context.isCancelled {
                return .failure(request.id, ErrorBody(.cancelled, "The command was cancelled."))
            } catch {
                return failure(.commandFailed, "The app could not complete the command.", error)
            }
            do {
                return .result(try MessageJSON.encode(ResultMessage(id: request.id, output: output)))
            } catch {
                return failure(.unsendableOutput, "The command's output could not be encoded.", error)
            }
        }
    }
}

extension CommandRegistry {
    /// Throws when `reply` cannot be sent as it is.
    private static func checkSize(of reply: CommandReply) throws {
        let bytes = try CommandCodec().encode(reply: reply).count
        guard bytes <= Limits.maximumPayload else {
            throw EncodingError.invalidValue(bytes, EncodingError.Context(
                codingPath: [], debugDescription: "The error's details are too large to send (\(bytes) bytes)."
            ))
        }
    }
}

enum CommandName {
    /// See ``CLICommand/name``.
    static func isValid(_ name: String) -> Bool {
        name.utf8.count <= Limits.maximumCommandNameBytes
            && name.utf8.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false).allSatisfy { part in
                !part.isEmpty && part.allSatisfy { byte in
                    switch byte {
                    case UInt8(ascii: "A")...UInt8(ascii: "Z"),
                         UInt8(ascii: "a")...UInt8(ascii: "z"),
                         UInt8(ascii: "0")...UInt8(ascii: "9"),
                         UInt8(ascii: "-"), UInt8(ascii: "_"):
                        true
                    default:
                        false
                    }
                }
            }
    }
}
