//
//  Service.swift
//  TrimlyCLIKit
//
//  The app's end, for a product with a protocol of its own. It joins the owner of
//  the endpoint, who decides when this process may serve, with the server that
//  does.
//

/// Answers the app's command-line tool for as long as this process owns the endpoint.
///
/// Only one copy of an app serves at a time. When another one has the endpoint, this one
/// keeps trying in the background and takes over once the other has quit.
///
/// This is the lower of two interfaces, for a protocol that exists already. It carries
/// the messages of an ``ExchangeCodec``.
public final class Service<Codec: ExchangeCodec>: Sendable {
    /// The connections being served, for an app that wants to know whether it is needed.
    public let activity: ConnectionActivity

    private let owner: EndpointOwner

    /// - Parameters:
    ///   - host: what ``PreparedHost/prepare(_:)`` returned. One host serves once. If it
    ///     has an ``PreparedHost/unavailabilityReason``, the service never starts.
    ///   - codec: the messages of the protocol.
    ///   - onEvent: for a log. Called on any thread; return quickly.
    ///   - makeHandlers: builds the answers. It is only called when this process owns the
    ///     endpoint, so it may take up what another copy must not touch while it serves.
    ///     It is called again when the socket could not be bound.
    public convenience init(
        host: PreparedHost,
        codec: Codec,
        onEvent: @escaping @Sendable (ServerEvent) -> Void = { _ in },
        makeHandlers: @escaping @Sendable () async throws -> ExchangeHandlers<Codec>
    ) {
        self.init(host: host, codec: codec, check: nil, onEvent: onEvent, makeHandlers: makeHandlers)
    }

    /// - Parameter check: nil for the real one. Tests pass another.
    init(
        host: PreparedHost,
        codec: Codec,
        check: PeerCheck?,
        onEvent: @escaping @Sendable (ServerEvent) -> Void,
        makeHandlers: @escaping @Sendable () async throws -> ExchangeHandlers<Codec>
    ) {
        let activity = ConnectionActivity()
        self.activity = activity
        owner = EndpointOwner(host: host, onEvent: { event in
            switch event {
            case .serving(let tookOver): onEvent(.serving(tookOver: tookOver))
            case .failed(let error): onEvent(.cannotServe(error))
            }
        }, serve: { endpoint in
            let server = ConnectionServer(
                codec: codec, handlers: try await makeHandlers(), endpoint: endpoint,
                activity: activity, check: check, onEvent: onEvent
            )
            try server.start(socketPath: endpoint.socketPath)
            return { server.stop() }
        })
    }

    /// Begins to serve, or to wait for the endpoint. Returns at once. Idempotent, and
    /// without effect after ``stop()``.
    public func start() {
        owner.start()
    }

    /// Stops accepting connections, removes the socket and gives the endpoint to the next
    /// copy of the app. Requests that are running go on to their end. Final and
    /// idempotent. Call it when the app quits: a tool then learns at once that nobody
    /// serves.
    public func stop() {
        owner.stop()
    }
}
