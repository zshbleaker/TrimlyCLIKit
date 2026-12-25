//
//  CLIServer.swift
//  TrimlyCLIKit
//
//  The app's end: which commands it answers, and when.
//

import Foundation

/// Answers the commands of the app's own command-line tool.
///
/// ```swift
/// let server = CLIServer(prepared)
/// try server.handle(ListNotes.self) { input, context in
///     try await notes.list(limit: input.limit)
/// }
/// try server.start()
/// ```
///
/// Keep the server as long as the app runs: it stops when it is released. All of it can be
/// used from any thread.
///
/// Only the app's own tool gets through, but anybody who may run that tool can call every
/// command, a script or an agent included. Check in the handler whether the app allows what
/// it is asked to do.
public final class CLIServer: Sendable {
    private let host: PreparedHost
    private let registry: CommandRegistry
    private let service: Service<CommandCodec>

    /// - Parameters:
    ///   - host: what ``CLILaunch/prepare(_:)`` returned. One host is good for one server.
    ///   - onEvent: for a log. Called on any thread; return quickly.
    public convenience init(
        _ host: PreparedHost,
        onEvent: @escaping @Sendable (CLIServerEvent) -> Void = { _ in }
    ) {
        self.init(host, version: .ofRunningApp(), check: nil, onEvent: onEvent)
    }

    /// - Parameter check: nil for the real one. Tests pass another.
    init(
        _ host: PreparedHost, version: CLIVersion?, check: PeerCheck?,
        onEvent: @escaping @Sendable (CLIServerEvent) -> Void
    ) {
        let registry = CommandRegistry(version: version, onEvent: onEvent)
        self.host = host
        self.registry = registry
        service = Service(
            host: host, codec: CommandCodec(), check: check, onEvent: { onEvent(.service($0)) },
            makeHandlers: { [appPath = host.appPath] in try await registry.handlers(appPath: appPath) }
        )
    }

    /// Answers `command` with `handler`. Register every command before ``start()``.
    ///
    /// The handler runs once per request, several at a time, and not on the main actor unless
    /// it says so: call an actor with `await`, or write `{ @MainActor input, context in … }`.
    /// It can take as long as it needs, but report progress if it takes long: a tool gives up
    /// after a silence, of 60 seconds unless it asks for more.
    ///
    /// When the tool asks to cancel or goes away, the handler's task is cancelled. What the
    /// handler does then is still sent if the tool waits for it: a result, when the work was
    /// done after all, or a ``CLICommandError``. A `CancellationError` becomes `cancelled`.
    ///
    /// - Throws: a ``CLIServerError``.
    public func handle<Command: CLICommand>(
        _ command: Command.Type,
        handler: @escaping @Sendable (Command.Input, CLIContext<Command>) async throws -> Command.Output
    ) throws {
        try registry.add(command, handler: handler)
    }

    /// Begins to serve, and returns at once. Call it when the app is ready to answer. From
    /// now on no command can be added.
    ///
    /// When another copy of the app serves already, this one takes over once the other has
    /// quit. A failure to open the endpoint is reported as an event and tried again.
    ///
    /// Starting twice does nothing, and neither does starting after ``stop()``.
    ///
    /// - Throws: the ``PreparedHost/unavailabilityReason`` of an app that can never serve.
    public func start() throws {
        try start(preparing: {})
    }

    /// Begins to serve like ``start()``, and runs `prepare` first whenever this copy of the app
    /// gets to serve. No command is accepted before it has returned.
    ///
    /// This is the place to take up what only one copy may use at a time: to read a journal of
    /// unfinished work, or to clean up after a run that crashed. Another copy of the app may be
    /// in the middle of that very work until this one has the endpoint, which can be long after
    /// the start.
    ///
    /// If `prepare` throws, that is a failure to open the endpoint: it is reported as an event,
    /// the endpoint is given back and everything is tried again after a while. It is also run
    /// again when it succeeded and the endpoint could not be opened after it. So it must be
    /// able to run more than once, but never does after this copy has begun to serve.
    ///
    /// - Throws: the ``PreparedHost/unavailabilityReason`` of an app that can never serve.
    public func start(preparing prepare: @escaping @Sendable () async throws -> Void) throws {
        if let reason = host.unavailabilityReason { throw reason }
        registry.freeze(preparing: prepare)
        service.start()
    }

    /// Stops accepting commands, for good. The ones that are running go on to their end. Call
    /// it when the app quits, so that the tool learns at once that nobody serves.
    public func stop() {
        service.stop()
    }

    /// Whether commands are answered, true at first. Can change at any time and counts for the
    /// next command; the ones that are running are not affected. While it is false the tool
    /// gets the error `service-disabled`. ``CLIClient/appInfo()`` still works, and so does a
    /// command that declares ``CLICommand/isAnsweredWhileDisabled``.
    ///
    /// This is for a switch in the app's settings. The app goes on to listen, so that its
    /// tool can say what is wrong.
    public var isEnabled: Bool {
        get { registry.isEnabled }
        set { registry.isEnabled = newValue }
    }

    /// The connections being served, for an app that was started by its tool and quits when
    /// nobody needs it. The library never quits an app.
    public var activity: ConnectionActivity { service.activity }
}

/// Why a command could not be registered.
///
/// A later minor version may add cases, so a `switch` over them needs an
/// `@unknown default`.
#if hasAttribute(nonexhaustive)
@nonexhaustive
#endif
public enum CLIServerError: Error, Equatable, Sendable {
    /// The name breaks the rules of ``CLICommand/name``.
    case invalidCommandName(String)
    /// There is a handler for a command of this name.
    case duplicateCommand(String)
    /// Commands can only be added before ``CLIServer/start()``.
    case alreadyStarted
}

extension CLIServerError: LocalizedError {
    /// A sentence in English.
    public var errorDescription: String? {
        switch self {
        case .invalidCommandName(let name): "“\(name)” cannot be the name of a command."
        case .duplicateCommand(let name): "The command “\(name)” already has a handler."
        case .alreadyStarted: "Commands cannot be added after the server was started."
        }
    }
}

/// Something that happened to a ``CLIServer``, for a log.
///
/// A later minor version may add cases, so a `switch` over them needs an
/// `@unknown default`.
#if hasAttribute(nonexhaustive)
@nonexhaustive
#endif
public enum CLIServerEvent: Sendable {
    /// Something about the endpoint or a connection.
    case service(ServerEvent)
    /// A command failed with an error that the tool is not told: the handler threw something
    /// other than a ``CLICommandError``, or the input or the output did not fit the command. Or
    /// it threw a ``CLICommandError`` whose details could not be sent, and the tool got that
    /// without them.
    /// The error may describe what the command was working on, so think before you write it to
    /// a log that others can read.
    case commandFailed(name: String, request: UUID, any Error)
}
