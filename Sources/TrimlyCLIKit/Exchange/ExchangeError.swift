//
//  ExchangeError.swift
//  TrimlyCLIKit
//
//  What can go wrong with the order and the size of messages, on a connection
//  that works. The connection's own failures are `TransportError`.
//

import Foundation

/// Why an exchange with the app failed, when neither the connection nor the app
/// itself reported an error.
///
/// A later minor version may add cases, so a `switch` over them needs an
/// `@unknown default`.
#if hasAttribute(nonexhaustive)
@nonexhaustive
#endif
public enum ExchangeError: Error, Equatable, Sendable {
    /// The request does not fit in one message. Nothing was sent.
    case requestTooLarge(bytes: Int, limit: Int)
    /// A session carries one request, and it had one already. The first one is
    /// not disturbed.
    case alreadyPerformed
    /// The app sent a message that has no place in this phase. The type is the
    /// app's text.
    case unexpectedMessage(type: String, phase: ExchangePhase)
    /// A message is not UTF-8 JSON, so it was not decoded.
    case unreadableMessage
    /// A message nests deeper than this, so it was not decoded.
    case nestedTooDeep(limit: Int)
    /// The app reported progress of a request that is not this session's.
    case progressForAnotherRequest
    /// The app answered a request that is not this session's.
    case replyToAnotherRequest
    /// An answer that does not say which request it is for.
    case replyWithoutRequestID
    /// The app speaks another major version of the protocol, and the codec did
    /// not object to it.
    case protocolMismatch(peerMajor: Int, expected: Int)
    /// The connection failed after the request was sent, so the app may or may
    /// not have carried it out. The library never sends it again. A
    /// ``TransportError`` that is thrown as it is means that the app did not get
    /// the request.
    case outcomeUnknown(TransportError)
    /// App side: the tool sent something other than a cancel for its request
    /// while that request was running.
    case unexpectedClientMessage
}

extension ExchangeError: LocalizedError {
    /// A sentence in English.
    public var errorDescription: String? {
        switch self {
        case .requestTooLarge(let bytes, let limit):
            "The request is too large to send (\(bytes) bytes; the limit is \(limit))."
        case .alreadyPerformed: "The session has already carried a request."
        case .unexpectedMessage(let type, _): "The app sent an unexpected “\(type)” message."
        case .unreadableMessage: "A message could not be read."
        case .nestedTooDeep(let limit): "A message nests deeper than \(limit) levels."
        case .progressForAnotherRequest: "The app sent progress for a different request."
        case .replyToAnotherRequest: "The app answered a different request."
        case .replyWithoutRequestID: "The app's answer does not say which request it is for."
        case .protocolMismatch(let peer, let expected):
            "The app speaks version \(peer) of the protocol; this tool speaks version \(expected)."
        case .outcomeUnknown(let error):
            "The connection failed after the request was sent (\(error)). The app may have carried it out."
        case .unexpectedClientMessage: "The tool sent an unexpected message."
        }
    }
}

extension PayloadLimits {
    /// Throws what is wrong with `payload`. Every message passes this before its codec
    /// sees it.
    static func check(_ payload: Data) throws(ExchangeError) {
        guard !accepts(payload) else { return }
        throw isUTF8JSON(payload) ? .nestedTooDeep(limit: Limits.maximumDepth) : .unreadableMessage
    }
}
