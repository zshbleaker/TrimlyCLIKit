//
//  Limits.swift
//  TrimlyCLIKit
//
//  Every number the transport enforces, in one place. They bound what a peer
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
}
