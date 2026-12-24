//
//  FrameTests.swift
//  TransportTests
//
//  The framing over arbitrary chunks of a byte stream.
//

import Foundation
import Testing
@testable import TrimlyCLIKit

@Suite("Frame")
struct FrameTests {
    private func payload(_ text: String) -> Data { Data(text.utf8) }

    @Test func aFrameIsALengthPrefixAndThePayload() throws {
        let frame = try Frame.encode(payload("{}"))
        #expect(Array(frame) == [0, 0, 0, 2, UInt8(ascii: "{"), UInt8(ascii: "}")])
    }

    @Test func halfAFrameWaitsForTheRest() throws {
        let frame = try Frame.encode(payload("{\"a\":1}"))
        var decoder = FrameDecoder()
        decoder.append(frame.prefix(3))
        #expect(try decoder.nextFrame() == nil)
        decoder.append(frame.dropFirst(3).prefix(4))
        #expect(try decoder.nextFrame() == nil)
        decoder.append(frame.dropFirst(7))
        #expect(try decoder.nextFrame() == payload("{\"a\":1}"))
        #expect(try decoder.nextFrame() == nil)
        try decoder.finish()
    }

    @Test func framesStuckTogetherComeOutOneByOne() throws {
        var stream = try Frame.encode(payload("1"))
        stream.append(try Frame.encode(payload("22")))
        stream.append(try Frame.encode(payload("333")).prefix(5))
        var decoder = FrameDecoder()
        decoder.append(stream)
        #expect(try decoder.nextFrame() == payload("1"))
        #expect(try decoder.nextFrame() == payload("22"))
        #expect(try decoder.nextFrame() == nil)
        #expect(throws: FrameError.truncated) { try decoder.finish() }
    }

    @Test func zeroAndOversizedLengthsAreRefused() throws {
        #expect(throws: FrameError.invalidLength(0)) { try Frame.encode(Data()) }
        let tooBig = Limits.maximumPayload + 1
        #expect(throws: FrameError.invalidLength(tooBig)) {
            try Frame.encode(Data(count: tooBig))
        }

        var zero = FrameDecoder()
        zero.append(Data([0, 0, 0, 0]))
        #expect(throws: FrameError.invalidLength(0)) { try zero.nextFrame() }

        var huge = FrameDecoder()
        huge.append(Data([0xFF, 0xFF, 0xFF, 0xFF]))
        #expect(throws: FrameError.invalidLength(0xFFFF_FFFF)) { try huge.nextFrame() }
    }

    @Test func theLargestFrameRoundTrips() throws {
        let big = Data(repeating: UInt8(ascii: "x"), count: Limits.maximumPayload)
        var decoder = FrameDecoder()
        decoder.append(try Frame.encode(big))
        #expect(try decoder.nextFrame() == big)
    }
}
