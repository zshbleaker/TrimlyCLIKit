//
//  ExchangeCodec.swift
//  TrimlyCLIKit
//
//  The seam between an exchange and the messages it carries. The library runs
//  the exchange (order, limits, timeouts, request ids, cancellation); a codec
//  says what each message looks like and what a product thinks of a welcome.
//

import Foundation

/// The messages of one protocol, for both ends of a connection.
///
/// One connection carries one exchange:
///
///     tool → hello
///     app  → welcome, or a refusal
///     tool → request
///     app  → progress…             tool → cancel, at any time meanwhile
///     app  → reply or failure
///
/// A codec turns messages into payloads and back, and answers questions about
/// decoded ones. It is only given payloads from a peer whose signature was
/// checked, within the limits on length and nesting. It never sees a socket and
/// cannot raise a limit or send anything again.
///
/// An error that a codec throws on the tool's side reaches the caller unchanged.
///
/// Its functions are called from any thread, and must not block.
public protocol ExchangeCodec: Sendable {
    /// The tool's first message. It says at least which version of the protocol the tool
    /// speaks.
    associatedtype Hello: Sendable
    /// The app's answer to the hello.
    associatedtype Welcome: Sendable
    /// What the tool wants. It carries an id that no other request has.
    associatedtype Request: Sendable
    /// How far a request has come. A snapshot, not a change: some are never sent.
    associatedtype Progress: Sendable
    /// What the app's handler returns. It may itself say that the request failed.
    associatedtype Reply: Sendable
    /// What the tool throws when the app answers with an error or refuses.
    associatedtype Failure: Error

    /// The id that ties progress, a cancel and the reply to `request`.
    func requestID(of request: Request) -> UUID

    // MARK: Tool side

    /// The payload of the first message.
    func encode(hello: Hello) throws -> Data
    /// The payload of the request, after ``prepared(_:at:)``. One over 1 MiB is not sent.
    func encode(request: Request) throws -> Data
    /// The payload that asks the app to stop the request with this id.
    func encode(cancel requestID: UUID) throws -> Data

    /// Reads a message from the app. What may arrive depends on `phase`: a type
    /// that has no place there is ``ServerMessage/other(type:)``.
    func decodeServerMessage(_ payload: Data, in phase: ExchangePhase) throws -> ServerMessage<Self>

    /// The major version of the protocol the app speaks. It must be the tool's own.
    func protocolMajor(of welcome: Welcome) -> Int

    /// Throws the product's own error when this tool must not use the app that
    /// sent `welcome`: another copy, another version, a service that is off.
    ///
    /// Compare paths with `appPath`, the canonical path of the app the tool
    /// belongs to. Called before the library compares the protocol major, so a
    /// codec can report a mismatch in its own words. An app that is still
    /// starting is not an error here, see ``isStarting(_:)``.
    func validate(_ welcome: Welcome, appPath: String) throws

    /// Whether the app cannot take requests yet and asks to be tried again.
    func isStarting(_ welcome: Welcome) -> Bool

    /// `request` as it is sent at `date`. Called on the open connection just
    /// before sending, which can be long after the request was made: the app may
    /// have been launched in between. The default changes nothing.
    func prepared(_ request: Request, at date: Date) -> Request

    // MARK: App side

    /// Reads the tool's first message. Must succeed for another major version, or the tool
    /// is told that its message is unreadable instead of what is wrong.
    func decodeHello(_ payload: Data) throws -> Hello
    /// The major version of the protocol the tool speaks. The app turns another one than its
    /// own away with ``RefusalReason/protocolMismatch(peerMajor:)``.
    func protocolMajor(of hello: Hello) -> Int
    /// Reads the request. An error turns the tool away with
    /// ``RefusalReason/unreadableRequest(_:)``.
    func decodeRequest(_ payload: Data) throws -> Request
    /// The id of the request to cancel. Throws when `payload` is not a cancel.
    func decodeCancel(_ payload: Data) throws -> UUID

    /// The payload of the answer to a hello.
    func encode(welcome: Welcome) throws -> Data
    /// The payload of one progress message. One that throws or is over 1 MiB is skipped.
    /// - Parameters:
    ///   - progress: the snapshot to send.
    ///   - requestID: the id of the request it belongs to.
    ///   - sequence: counts from 1. A number is missing when a snapshot could not
    ///     be sent.
    func encode(progress: Progress, for requestID: UUID, sequence: Int) throws -> Data
    /// The payload of the last message. One over 1 MiB is replaced, see
    /// ``oversizedReply(for:bytes:limit:)``.
    func encode(reply: Reply) throws -> Data

    /// The answer to a tool that is turned away before its request is known. Put
    /// nothing in it that only a trusted peer may read.
    func refusal(for reason: RefusalReason) -> Reply

    /// The small answer sent instead of one of `bytes` bytes, which is over `limit`.
    func oversizedReply(for requestID: UUID, bytes: Int, limit: Int) -> Reply
}

extension ExchangeCodec {
    /// `request`, unchanged.
    public func prepared(_ request: Request, at date: Date) -> Request { request }
}

/// What the tool is waiting for.
public enum ExchangePhase: Sendable {
    /// A welcome, or a refusal.
    case handshake
    /// Progress, or the answer to the request.
    case request
}

/// A message from the app, as a codec read it.
public enum ServerMessage<Codec: ExchangeCodec>: Sendable {
    /// The answer to the hello.
    case welcome(Codec.Welcome)
    /// How far the request with this id has come.
    case progress(UUID, Codec.Progress)
    /// The answer. An answer without an id is an error.
    case reply(UUID?, Codec.Reply)
    /// The app refused, or the request failed. The id is nil when the app never
    /// learned which request it was.
    case failure(UUID?, Codec.Failure)
    /// A message that has no place in this phase, by the name of its type.
    case other(type: String)
}

/// Why the app turns a tool away before it handles a request.
///
/// A later minor version may add cases, so a `switch` over them needs an
/// `@unknown default`.
#if hasAttribute(nonexhaustive)
@nonexhaustive
#endif
public enum RefusalReason: Sendable {
    /// The peer is not the app's own tool, or another process used its connection.
    case peerRejected
    /// Too many connections are open.
    case tooManyConnections
    /// The tool speaks another major version of the protocol.
    case protocolMismatch(peerMajor: Int)
    /// The first message could not be read. The error is the codec's own, or
    /// ``ExchangeError/unreadableMessage`` or ``ExchangeError/nestedTooDeep(limit:)``
    /// when the codec never saw it.
    case unreadableHello(any Error)
    /// The request could not be read. The error is as for ``unreadableHello(_:)``.
    case unreadableRequest(any Error)
}
