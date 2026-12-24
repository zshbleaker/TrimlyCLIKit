//
//  PayloadLimitsTests.swift
//  TransportTests
//
//  What a payload is refused for before anything decodes it.
//

import Foundation
import Testing
@testable import TrimlyCLIKit

@Suite("Payload limits")
struct PayloadLimitsTests {
    private func nested(_ depth: Int) -> String {
        String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
    }

    @Test func nestingPastTheLimitIsRefused() {
        #expect(PayloadLimits.accepts(Data(nested(Limits.maximumDepth).utf8)))
        #expect(!PayloadLimits.accepts(Data(nested(Limits.maximumDepth + 1).utf8)))
        #expect(PayloadLimits.nestingDepth(of: Data(nested(40).utf8)) == 40)
    }

    @Test func bracketsInsideStringsDoNotNest() {
        let quoted = Data(#"{"a":"[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[\"]"}"#.utf8)
        #expect(PayloadLimits.nestingDepth(of: quoted) == 1)
        #expect(PayloadLimits.accepts(quoted))
    }

    /// `JSONDecoder` also reads UTF-16 and UTF-32, where a character inside a
    /// string can carry the byte of a quote and hide every bracket after it
    /// from a byte scan. Only UTF-8 is on the wire.
    @Test(arguments: [String.Encoding.utf16LittleEndian, .utf16BigEndian, .utf16, .utf32LittleEndian, .utf32])
    func anotherEncodingCannotHideItsNesting(_ encoding: String.Encoding) throws {
        let json = "[\"\u{2200}\"," + nested(40) + "]"
        #expect(!PayloadLimits.accepts(try #require(json.data(using: encoding))))
    }

    @Test func utf8BeyondASCIIIsAccepted() {
        #expect(PayloadLimits.accepts(Data("{\"名前\":\"∀ é \\u0000\"}".utf8)))
    }
}
