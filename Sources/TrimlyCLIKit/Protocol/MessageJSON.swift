//
//  MessageJSON.swift
//  TrimlyCLIKit
//
//  How a Swift value becomes JSON in a message, and back. The only place that
//  decides it:
//
//      Date       a string, ISO 8601 in UTC with milliseconds:
//                 "2026-12-24T10:00:00.123Z". Finer parts are rounded. Any offset
//                 is read, and the milliseconds may be missing. Years 1 to 9999.
//      Data       a string, Base64
//      URL, UUID  a string
//      Integers   a number with all its digits. `Int64` and `UInt64` arrive as
//                 they were sent. Beyond 2^53 other JSON readers may round them.
//      Floating   a number. NaN and infinity cannot be sent.
//      nil        in a property, no key at all; null means the same when read.
//                 In an array, or as the whole output, null.
//      Unknown    fields are ignored when read.
//
//  Keys are sorted and slashes are not escaped, so equal values are equal bytes.
//  A type's own `encode(to:)` and `init(from:)` have the last word, as always.
//

import Foundation

enum MessageJSON {
    enum Failure: Error, Equatable {
        /// The peer would refuse to decode it.
        case nestedTooDeeply
    }

    static func encode(_ message: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            guard let text = text(of: date) else {
                throw EncodingError.invalidValue(date, EncodingError.Context(
                    codingPath: encoder.codingPath, debugDescription: "The date is outside of the years 1 to 9999."
                ))
            }
            var container = encoder.singleValueContainer()
            try container.encode(text)
        }
        let payload = try encoder.encode(message)
        guard PayloadLimits.accepts(payload) else { throw Failure.nestedTooDeeply }
        return payload
    }

    static func decode<Message: Decodable>(_ type: Message.Type, from payload: Data) throws -> Message {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            guard let date = try? dateStyle.parse(container.decode(String.self)) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not an ISO 8601 date.")
            }
            return date
        }
        return try decoder.decode(type, from: payload)
    }

    private static let dateStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    private static func text(of date: Date) -> String? {
        // The style cuts off what is below a millisecond, and most milliseconds have no
        // exact `Double`: without this a date would lose one on every trip.
        let milliseconds = (date.timeIntervalSince1970 * 1000).rounded()
        // The first day of year 1 is the one of the Julian calendar, as in `Date.distantPast`.
        guard (-62_135_769_600_000..<253_402_300_800_000).contains(milliseconds) else { return nil }
        return dateStyle.format(Date(timeIntervalSince1970: (milliseconds + 0.5) / 1000))
    }
}
