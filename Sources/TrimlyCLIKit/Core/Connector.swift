//
//  Connector.swift
//  TrimlyCLIKit
//
//  The tool's way to its app, for a product with a protocol of its own. It joins
//  the two halves that know nothing of each other: starting the app, and opening
//  a session with it.
//

/// Connects a tool to the app it is embedded in, and starts that app when it has to.
///
/// This is the lower of two interfaces, for a protocol that exists already. It carries
/// the messages of an ``ExchangeCodec``.
public struct Connector<Codec: ExchangeCodec>: Sendable {
    /// The app this tool belongs to.
    public let endpoint: ResolvedEndpoint

    private let codec: Codec
    private let policy: LaunchPolicy
    private let actions: any LaunchActions
    private let check: PeerCheck

    /// Finds the app that contains the running tool. Nothing is sent or started yet.
    ///
    /// Throws an ``EndpointError``.
    public init(
        _ configuration: EndpointConfiguration,
        codec: Codec,
        launching policy: LaunchPolicy = LaunchPolicy(),
        actions: any LaunchActions = WorkspaceLaunchActions()
    ) throws {
        self.init(endpoint: try .forTool(configuration), codec: codec, launching: policy, actions: actions)
    }

    /// - Parameter check: the real one, except in tests.
    init(
        endpoint: ResolvedEndpoint, codec: Codec, launching policy: LaunchPolicy, actions: any LaunchActions,
        check: PeerCheck? = nil
    ) {
        self.endpoint = endpoint
        self.codec = codec
        self.policy = policy
        self.actions = actions
        self.check = check ?? .app(at: endpoint)
    }

    /// Opens a session with the app, which is started first when nobody answers and the
    /// policy allows it. Each session carries one request.
    ///
    /// - Parameters:
    ///   - hello: the first message, sent once the app has been checked.
    ///   - onStage: called at most once, when the tool has to wait for the app.
    /// - Throws: a ``LaunchError`` when the app is not there or not ready, a
    ///   ``TransportError`` when the connection failed or the peer was not the app, an
    ///   ``ExchangeError`` when the app answered out of order, and what the codec
    ///   throws, such as its `Failure` when the app refused.
    public func connect(
        _ hello: Codec.Hello,
        onStage: @escaping @Sendable (LaunchStage) -> Void = { _ in }
    ) async throws -> ClientSession<Codec> {
        let coordinator = LaunchCoordinator(endpoint: endpoint, policy: policy, actions: actions, onStage: onStage)
        return try await coordinator.session {
            switch try await ClientSession.open(codec: codec, hello: hello, endpoint: endpoint, check: check) {
            case .ready(let session): .ready(session)
            case .starting: .starting
            }
        }
    }
}
