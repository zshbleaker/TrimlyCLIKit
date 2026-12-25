//
//  CLIClient.swift
//  TrimlyCLIKit
//
//  The tool's end: one connection for each command, to the app the tool is
//  inside of.
//

import Foundation

/// Calls the app that the running command-line tool is embedded in, and starts that app in
/// the background when it has to.
///
/// ```swift
/// let client = CLIClient(config)
/// let notes = try await client.send(ListNotes.self, input: .init(limit: 20))
/// ```
///
/// Making a client does nothing yet. Every command gets a connection of its own, and is sent
/// at most once. The library does not touch signals, standard streams or the exit status:
/// those are the tool's.
public struct CLIClient: Sendable {
    private let configuration: CLIConfiguration
    private let launching: LaunchPolicy
    private let onLaunchStage: @Sendable (LaunchStage) -> Void
    private let environment: ClientEnvironment

    /// - Parameters:
    ///   - configuration: the one the app is prepared with.
    ///   - launching: whether to start the app if it does not run, and how long to wait for it.
    ///   - onLaunchStage: called at most once per command, when it has to wait for the app. For
    ///     a line such as “Starting Notes…”.
    public init(
        _ configuration: CLIConfiguration,
        launching: LaunchPolicy = LaunchPolicy(),
        onLaunchStage: @escaping @Sendable (LaunchStage) -> Void = { _ in }
    ) {
        self.init(configuration, launching: launching, environment: ClientEnvironment(), onLaunchStage: onLaunchStage)
    }

    init(
        _ configuration: CLIConfiguration, launching: LaunchPolicy, environment: ClientEnvironment,
        onLaunchStage: @escaping @Sendable (LaunchStage) -> Void = { _ in }
    ) {
        self.configuration = configuration
        self.launching = launching
        self.environment = environment
        self.onLaunchStage = onLaunchStage
    }

    /// Has the app carry out `command`, and returns its output.
    ///
    /// Cancelling the task gives up, as ``CLICall/value()`` does.
    ///
    /// - Parameters:
    ///   - command: the command, which the app has registered a handler for.
    ///   - input: what it needs.
    ///   - replyTimeout: as for ``start(_:input:replyTimeout:onProgress:)``.
    public func send<Command: CLICommand>(
        _ command: Command.Type,
        input: Command.Input,
        replyTimeout: Duration? = nil
    ) async throws(CLIError) -> Command.Output {
        try await start(command, input: input, replyTimeout: replyTimeout).value()
    }

    /// Has the app carry out `command` under an id that the caller chose, and returns its output.
    ///
    /// Cancelling the task gives up, as ``CLICall/value()`` does.
    ///
    /// - Parameters:
    ///   - command: the command, which the app has registered a handler for.
    ///   - input: what it needs.
    ///   - requestID: as for ``start(_:input:requestID:replyTimeout:onProgress:)``.
    ///   - replyTimeout: as for ``start(_:input:requestID:replyTimeout:onProgress:)``.
    public func send<Command: CLICommand>(
        _ command: Command.Type,
        input: Command.Input,
        requestID: UUID,
        replyTimeout: Duration? = nil
    ) async throws(CLIError) -> Command.Output {
        try await start(command, input: input, requestID: requestID, replyTimeout: replyTimeout).value()
    }

    /// Has the app begin with `command`, and returns once the app is there to take it.
    ///
    /// Use this for a command that takes a while: the ``CLICall`` can ask the app to stop, and
    /// still learn how the command ended. Cancel the task to stop waiting for the app before
    /// there is a call; the command has not run then.
    ///
    /// - Parameters:
    ///   - command: the command, which the app has registered a handler for.
    ///   - input: what it needs.
    ///   - replyTimeout: how long the app may be silent, not how long the command may take:
    ///     each progress report starts it again. Nil stands for 60 seconds. Allow more for a
    ///     command that works for long without a report.
    ///   - onProgress: gets the reports in order, on any thread, and none after the command has
    ///     ended. While it runs only the newest report waits for it, so a slow one sees fewer of
    ///     them. One that this tool cannot read is left out.
    public func start<Command: CLICommand>(
        _ command: Command.Type,
        input: Command.Input,
        replyTimeout: Duration? = nil,
        onProgress: (@Sendable (Command.Progress) -> Void)? = nil
    ) async throws(CLIError) -> CLICall<Command.Output> {
        try await start(command, input: input, requestID: UUID(), replyTimeout: replyTimeout, onProgress: onProgress)
    }

    /// Has the app begin with `command` under an id that the caller chose. Otherwise like
    /// ``start(_:input:replyTimeout:onProgress:)``, which makes a new id every time.
    ///
    /// The handler sees the id as ``CLIContext/requestID``. Send the same one again after an
    /// error with the outcome ``CLIError/Outcome/unknown``, and the app can recognize the work
    /// and return to it instead of doing it twice. That is up to its handler: the library does
    /// not remember ids, and runs the handler once for every request.
    ///
    /// - Parameters:
    ///   - command: the command, which the app has registered a handler for.
    ///   - input: what it needs.
    ///   - requestID: the id. Never use one again for something else.
    ///   - replyTimeout: how long the app may be silent, not how long the command may take:
    ///     each progress report starts it again. Nil stands for 60 seconds. Allow more for a
    ///     command that works for long without a report.
    ///   - onProgress: as for ``start(_:input:replyTimeout:onProgress:)``.
    public func start<Command: CLICommand>(
        _ command: Command.Type,
        input: Command.Input,
        requestID: UUID,
        replyTimeout: Duration? = nil,
        onProgress: (@Sendable (Command.Progress) -> Void)? = nil
    ) async throws(CLIError) -> CLICall<Command.Output> {
        guard CommandName.isValid(Command.name) else { throw .invalidCommandName(Command.name) }
        let request: CommandRequest
        let session: ClientSession<CommandCodec>
        do {
            // First: it can fail, and then there is no reason to start the app.
            request = try CommandRequest(command, input: input, id: requestID)
            session = try await connect(requiring: requirement(for: command))
        } catch {
            throw CLIError(error, isRequestSent: false)
        }
        let app = CLIAppInfo(session.welcome)
        if Task.isCancelled { throw CLIError(CancellationError(), isRequestSent: false).answered(by: app) }

        return CLICall(session: session) { () throws(CLIError) in
            let reports = onProgress.map { ProgressReports($0) }
            let reply: CommandReply
            do {
                reply = try await session.perform(request, replyTimeout: replyTimeout, onProgress: reports?.receive)
            } catch {
                await reports?.finish()
                throw CLIError(error, isRequestSent: true).answered(by: app)
            }
            await reports?.finish()
            switch reply {
            case .failure(let id, let body):
                // The codec throws an app's errors. This is not one of them.
                throw CLIError(CommandFailure(isForRequest: id != nil, body: body), isRequestSent: true).answered(by: app)
            case .result(let payload):
                do {
                    return try MessageJSON.decode(ResultMessage<Command.Output>.self, from: payload).output
                } catch {
                    throw .unreadableOutput(error).answered(by: app)
                }
            }
        }
    }

    /// Asks the app what it is and which commands it answers, for a command such as `doctor`.
    ///
    /// Works also when the app is of another build or its service is switched off, which
    /// ``send(_:input:replyTimeout:)`` does not. It starts the app like any command; give the
    /// client a ``LaunchPolicy`` that does not allow it, if looking must not change anything.
    public func appInfo() async throws(CLIError) -> CLIAppInfo {
        do {
            let session = try await connect(requiring: nil)
            defer { session.close() }
            return CLIAppInfo(session.welcome)
        } catch {
            throw CLIError(error, isRequestSent: false)
        }
    }

    // MARK: Private

    private func requirement<Command: CLICommand>(for command: Command.Type) throws -> CommandCodec.Requirement {
        let version = environment.version()
        if case .sameBuild = configuration.acceptedApps, version == nil { throw CLIError.missingToolVersion }
        return CommandCodec.Requirement(
            toolVersion: version, policy: configuration.acceptedApps, allowsDisabled: Command.isAnsweredWhileDisabled
        )
    }

    private func connect(requiring requirement: CommandCodec.Requirement?) async throws -> ClientSession<CommandCodec> {
        let endpoint = try ResolvedEndpoint.forTool(configuration.endpoint, system: environment.system)
        let connector = Connector(
            endpoint: endpoint, codec: CommandCodec(requirement: requirement),
            launching: launching, actions: environment.actions, check: environment.check
        )
        return try await connector.connect(
            ToolHandshake(client: environment.version().map { Program($0) }), onStage: onLaunchStage
        )
    }
}

/// What an app says about itself. See ``CLIClient/appInfo()`` and ``CLIError/app``.
public struct CLIAppInfo: Equatable, Sendable {
    /// Where the app is.
    public let path: String
    /// Nil when the app's Info.plist lacks one of the two numbers.
    public let version: CLIVersion?
    /// The names of the commands the app answers, sorted. It may still refuse one, and does when
    /// its service is switched off, unless the command is ``CLICommand/isAnsweredWhileDisabled``.
    public let commands: [String]
    /// Whether the app answers commands at the moment. See ``CLIServer/isEnabled``.
    public let isEnabled: Bool

    init(_ handshake: AppHandshake) {
        path = handshake.app.path ?? ""
        version = handshake.app.fullVersion
        commands = handshake.commands
        isEnabled = handshake.state == AppHandshake.State.ready
    }
}

/// Calls a tool's progress function outside of the loop that reads from the app. That function
/// tends to write to a terminal, which can stand still for hours (Ctrl-S). If reading stood
/// still too, reports would pile up until the connection fails, and with it the command.
struct ProgressReports<Progress: Codable & Sendable>: Sendable {
    let receive: @Sendable (CommandProgress) -> Void
    private let sink: AsyncStream<Data>.Continuation
    private let task: Task<Void, Never>

    init(_ onProgress: @escaping @Sendable (Progress) -> Void) {
        let (payloads, sink) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .bufferingNewest(1))
        self.sink = sink
        receive = { progress in
            if case .message(let payload) = progress { sink.yield(payload) }
        }
        task = Task {
            for await payload in payloads {
                guard let event = try? MessageJSON.decode(EventMessage<Progress>.self, from: payload) else { continue }
                onProgress(event.progress)
            }
        }
    }

    /// Waits for the last report.
    func finish() async {
        sink.finish()
        await task.value
    }
}

/// What a client asks of the process it runs in. Tests answer instead.
struct ClientEnvironment: Sendable {
    var system = EndpointSystem.live
    var actions: any LaunchActions = WorkspaceLaunchActions()
    /// Nil for the real one. Nothing public leads to it.
    var check: PeerCheck?
    var version: @Sendable () -> CLIVersion? = { .ofRunningTool() }
}
