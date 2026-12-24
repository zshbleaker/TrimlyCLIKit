import Darwin
import Foundation
import Testing
@testable import TrimlyCLIKit

@Suite("First frame")
struct FirstFrameTests {
    @Test func aFrameIsReadHoweverItArrivesAndNothingAfterIt() async throws {
        let (ours, theirs) = try rawPair()
        defer { Darwin.close(ours); Darwin.close(theirs) }
        let payload = Data("hello".utf8)
        async let first = FirstFrame.receive(on: ours, timeout: patience)
        for byte in try Frame.encode(payload) {
            writeRaw(Data([byte]), to: theirs)
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(try await first == payload)
        #expect(!FirstFrame.hasMore(on: ours))

        writeRaw(try Frame.encode(payload) + Data([0]), to: theirs)
        #expect(try await FirstFrame.receive(on: ours, timeout: patience) == payload)
        #expect(FirstFrame.hasMore(on: ours))
        #expect(FirstFrame.hasMore(on: ours), "looking does not take it")
    }

    @Test func aFrameOfTheLargestSizeIsRead() async throws {
        let (ours, theirs) = try rawPair()
        defer { Darwin.close(ours) }
        let sender = FramedConnection(descriptor: theirs)
        defer { sender.close() }
        let payload = Data(repeating: 7, count: Limits.maximumPayload)
        async let first = FirstFrame.receive(on: ours, timeout: patience)
        try await sender.send(payload)
        #expect(try await first == payload)
    }

    @Test func aFrameThatCannotBeReadFails() async throws {
        let lengths: [(Data, Int)] = [(Data([0, 0, 0, 0]), 0), (Data([0, 0x10, 0, 1]), Limits.maximumPayload + 1)]
        for (header, length) in lengths {
            let (ours, theirs) = try rawPair()
            defer { Darwin.close(ours); Darwin.close(theirs) }
            writeRaw(header, to: theirs)
            await #expect(throws: TransportError.frame(.invalidLength(length))) {
                try await FirstFrame.receive(on: ours, timeout: patience)
            }
        }

        let (ours, theirs) = try rawPair()
        defer { Darwin.close(ours) }
        writeRaw(Data([0, 0, 0, 9, 1]), to: theirs)
        await #expect(throws: TransportError.timeout) {
            try await FirstFrame.receive(on: ours, timeout: .milliseconds(50))
        }
        Darwin.close(theirs)
        await #expect(throws: TransportError.disconnected) {
            try await FirstFrame.receive(on: ours, timeout: patience)
        }
    }
}
