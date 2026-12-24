//
//  Limits.swift
//  TrimlyCLIKit
//
//  Every number the library enforces, in one place. They bound what a peer
//  can make this process allocate, hold or wait for.
//

enum Limits {
    // MARK: Framing

    /// The ceiling on one frame's payload, for both peers. A reply that could
    /// grow past it has to be refused by its sender, not truncated.
    static let maximumPayload = 1_048_576
    static let headerLength = 4
    /// Array and object nesting in a payload. No message comes close; it
    /// bounds the recursion a peer can ask of a decoder.
    static let maximumDepth = 32

    // MARK: Connection

    /// Bytes read but not yet received, at most, headers included. The
    /// protocol is request and reply, so a peer past this does not follow it.
    static let maximumBufferedBytes = 2 * (maximumPayload + headerLength)
    static let readChunk = 64 * 1024
    static let sendTimeout: Duration = .seconds(30)

    // MARK: Socket and lock

    /// The system's own maximum. A connection that finds the queue full is told
    /// the same as when nobody listens, so a busy app would look like none.
    static let listenBacklog: Int32 = 128
    /// How long the listener stays suspended after `accept` fails in a way
    /// that does not clear by itself.
    static let acceptBackOff: Duration = .milliseconds(100)
    /// `sun_path` is 104 bytes on Darwin, one of them the terminating NUL.
    static let maximumSocketPathBytes = 103
    static let lockPollInterval: Duration = .milliseconds(50)

    // MARK: Launch and ownership

    /// One budget for the launch lock, the request to open the app and the
    /// wait for it to answer.
    static let startupTimeout: Duration = .seconds(30)
    static let startupPollInterval: Duration = .milliseconds(100)
    /// The system can refuse an app for a moment after its old process ended.
    static let openRetryDelay: Duration = .milliseconds(500)
    /// Between tries for the owner lock while another copy holds it.
    static let ownerPollInterval: Duration = .seconds(2)
    /// After a failure to serve, which tends to repeat itself.
    static let ownerRetryInterval: Duration = .seconds(10)

    // MARK: Exchange, tool side

    /// The app answers a hello without its main actor when it can, so this is
    /// short: a longer silence means that it is not ready.
    static let welcomeTimeout: Duration = .seconds(2)
    /// For each message after the request, unless the caller names another.
    static let replyTimeout: Duration = .seconds(60)
    /// How long to look for a refusal the app wrote before it hung up on us.
    static let refusalGrace: Duration = .milliseconds(500)

    // MARK: Exchange, app side

    /// Connections served at a time; one more is refused.
    static let maximumConnections = 16
    static let helloTimeout: Duration = .seconds(5)
    static let requestTimeout: Duration = .seconds(30)
    /// How long the watch for a cancel or a disconnect lasts. Far past any
    /// request: a request's own limits end it sooner.
    static let peerWatchLimit: Duration = .seconds(7 * 24 * 3600)
    /// How long the reply waits for a progress write the tool has not taken,
    /// once the handler is done. Never applied while the handler runs.
    static let stalledWriteLimit: Duration = .seconds(30)

    // MARK: Commands

    static let maximumCommandNameBytes = 100
}
