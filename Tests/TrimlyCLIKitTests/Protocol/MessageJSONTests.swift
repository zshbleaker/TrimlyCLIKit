//
//  MessageJSONTests.swift
//  TrimlyCLIKitTests
//
//  The rules for values that no sample can show: what is refused, what is read in
//  more than one form, what survives any number of trips.
//

import Foundation
import Testing
@testable import TrimlyCLIKit

@Suite("Message JSON")
struct MessageJSONTests {
    private struct Box<Value: Codable & Equatable>: Codable, Equatable { var value: Value }

    private func text(_ value: some Codable & Equatable) throws -> String {
        String(decoding: try MessageJSON.encode(Box(value: value)), as: UTF8.self)
    }

    private func read<Value: Codable & Equatable>(_ json: String, as type: Value.Type) throws -> Value {
        try MessageJSON.decode(Box<Value>.self, from: Data(json.utf8)).value
    }

    /// Most milliseconds have no exact `Double`.
    @Test func aDateKeepsItsMilliseconds() throws {
        for step in 0..<500 {
            let milliseconds = -1_000_000_000_000 + step * 7_919_123_457
            let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
            let once = try read(text(date), as: Date.self)
            #expect(Int((once.timeIntervalSince1970 * 1000).rounded()) == milliseconds)
            #expect(try text(once) == text(date))
        }
        #expect(try text(Date(timeIntervalSince1970: 0.9996)) == #"{"value":"1970-01-01T00:00:01.000Z"}"#)
    }

    @Test(arguments: [
        "2026-12-24T10:00:00Z", "2026-12-24T10:00:00.000Z", "2026-12-24T12:00:00+02:00", "2026-12-24T05:00:00.000-05:00",
    ])
    func aDateIsReadInAnyOffset(_ text: String) throws {
        #expect(try read("{\"value\":\"\(text)\"}", as: Date.self) == Date(timeIntervalSince1970: 1_798_106_400))
    }

    @Test func whatIsNoDateIsRefused() {
        for json in [#"{"value":"yesterday"}"#, #"{"value":1798106400}"#, #"{"value":"2026-12-24"}"#] {
            #expect(throws: DecodingError.self) { try read(json, as: Date.self) }
        }
    }

    @Test func aDateHasFourDigitsForItsYear() throws {
        for date in [Date.distantPast, .distantFuture] {
            #expect(try read(text(date), as: Date.self) == date)
        }
        for seconds in [1e12, -1e12, .infinity, .nan] {
            #expect(throws: EncodingError.self) { try text(Date(timeIntervalSince1970: seconds)) }
        }
    }

    @Test func aNumberThatIsNoneCannotBeSent() {
        #expect(throws: EncodingError.self) { try text(Double.nan) }
        #expect(throws: EncodingError.self) { try text(-Double.infinity) }
    }

    @Test func nothingIsNullOrNoKey() throws {
        struct Maybe: Codable { var value: Int? }
        #expect(String(decoding: try MessageJSON.encode(Maybe()), as: UTF8.self) == "{}")
        for json in ["{}", #"{"value":null}"#] {
            #expect(try MessageJSON.decode(Maybe.self, from: Data(json.utf8)).value == nil)
        }
        #expect(throws: DecodingError.self) { try read(#"{"value":null}"#, as: Int.self) }

        // The whole output can be nil too.
        let result = try MessageJSON.encode(ResultMessage(id: UUID(), output: Int?.none))
        #expect(try MessageJSON.decode(ResultMessage<Int?>.self, from: result).output == nil)
    }

    @Test func unknownFieldsAreIgnored() throws {
        #expect(try read(#"{"more":[1,{}],"value":7}"#, as: Int.self) == 7)
    }

    /// The peer would not read it, and could not say why.
    @Test func whatIsNestedTooDeeplyIsNotSent() throws {
        #expect(throws: Never.self) { try MessageJSON.encode(Nested.of(depth: Limits.maximumDepth)) }
        #expect(throws: MessageJSON.Failure.nestedTooDeeply) {
            try MessageJSON.encode(Nested.of(depth: Limits.maximumDepth + 1))
        }
    }
}

/// Arrays in arrays.
struct Nested: Codable, Sendable {
    var inner: [Nested]

    static func of(depth: Int) -> Nested {
        (1..<depth).reduce(Nested(inner: [])) { nested, _ in Nested(inner: [nested]) }
    }

    init(inner: [Nested]) { self.inner = inner }
    init(from decoder: any Decoder) throws { inner = try decoder.singleValueContainer().decode([Nested].self) }
    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(inner)
    }
}
