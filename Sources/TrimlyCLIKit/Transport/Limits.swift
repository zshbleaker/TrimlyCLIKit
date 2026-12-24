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

    static let listenBacklog: Int32 = 16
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
}
