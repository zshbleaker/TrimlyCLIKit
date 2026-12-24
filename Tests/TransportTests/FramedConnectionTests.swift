//
//  FramedConnectionTests.swift
//  TransportTests
//
//  Framed round trips on a socketpair: ordering, the 1 MiB ceiling, timeouts,
//  cancellation, and a peer that goes away or breaks the protocol. Peer
//  signatures are not tested here: a test cannot fake a code signature.
//

import Darwin
import Foundation
import Synchronization
import Testing
@testable import TrimlyCLIKit

@Suite("Framed connection")
struct FramedConnectionTests {
    private func payload(_ text: String) -> Data { Data(text.utf8) }

    @Test func aFrameRoundTripsBothWays() async throws {
        let (client, server) = try connectedPair()
        defer { client.close(); server.close() }

        try await client.send(payload(#"{"type":"handshake"}"#))
        #expect(try await server.receive(timeout: patience) == payload(#"{"type":"handshake"}"#))

        try await server.send(payload(#"{"type":"result"}"#))
        #expect(try await client.receive(timeout: patience) == payload(#"{"type":"result"}"#))
    }

    @Test func framesSentBackToBackArriveInOrder() async throws {
        let (client, server) = try connectedPair()
        defer { client.close(); server.close() }

        for index in 0..<20 {
            try await client.send(payload("frame \(index)"))
        }
        for index in 0..<20 {
            #expect(try await server.receive(timeout: patience) == payload("frame \(index)"))
        }
    }

    @Test func theLargestFrameCrossesWhole() async throws {
        let (client, server) = try connectedPair()
        defer { client.close(); server.close() }
        let big = Data((0..<Limits.maximumPayload).map { UInt8(truncatingIfNeeded: $0 &* 31) })

        // Bigger than the socket buffer: the reader drains while the writer writes.
        async let sent: Void = client.send(big)
        let received = try await server.receive(timeout: patience)
        try await sent
        #expect(received == big)
    }

    @Test func anOversizedPayloadIsRefusedBeforeWriting() async throws {
        let (client, server) = try connectedPair()
        defer { client.close(); server.close() }
        let tooBig = Limits.maximumPayload + 1
        await #expect(throws: TransportError.frame(.invalidLength(tooBig))) {
            try await client.send(Data(count: tooBig))
        }
    }

    @Test func aReceiveTimesOutAndLeavesTheConnectionUsable() async throws {
        let (client, server) = try connectedPair()
        defer { client.close(); server.close() }

        let started = ContinuousClock.now
        await #expect(throws: TransportError.timeout) {
            try await server.receive(timeout: .milliseconds(150))
        }
        #expect(ContinuousClock.now - started >= .milliseconds(100))

        try await client.send(payload("late"))
        #expect(try await server.receive(timeout: patience) == payload("late"))
    }

    @Test func aPeerThatClosesDisconnectsAfterItsLastFrame() async throws {
        let (client, server) = try connectedPair()
        defer { server.close() }

        try await client.send(payload("last words"))
        client.close()

        #expect(try await server.receive(timeout: patience) == payload("last words"))
        await #expect(throws: TransportError.disconnected) {
            try await server.receive(timeout: patience)
        }
    }

    @Test(arguments: [[0, 0], [0, 0, 0, 10, 0x7B, 0x22, 0x61]] as [[UInt8]])
    func halfAFrameThenEndOfStreamDisconnects(_ bytes: [UInt8]) async throws {
        let (raw, other) = try rawPair()
        let connection = FramedConnection(descriptor: other)
        defer { connection.close() }

        writeRaw(raw, bytes)
        Darwin.close(raw)

        await #expect(throws: TransportError.disconnected) {
            try await connection.receive(timeout: patience)
        }
    }

    @Test func closingWakesAPendingReceive() async throws {
        let (client, server) = try connectedPair()
        defer { client.close() }

        let waiting = Task { try await server.receive(timeout: patience) }
        try await Task.sleep(for: .milliseconds(50))
        server.close()
        server.close()  // idempotent
        await #expect(throws: TransportError.disconnected) {
            try await waiting.value
        }
        await #expect(throws: TransportError.disconnected) {
            try await server.send(payload("after close"))
        }
    }

    @Test(arguments: [[0xFF, 0xFF, 0xFF, 0xFF, 0x7B], [0, 0, 0, 0]] as [[UInt8]])
    func anInvalidLengthHeaderBreaksTheConnection(_ header: [UInt8]) async throws {
        let (raw, other) = try rawPair()
        defer { Darwin.close(raw) }
        let connection = FramedConnection(descriptor: other)
        defer { connection.close() }
        let length = header.prefix(4).reduce(0) { ($0 << 8) | Int($1) }

        writeRaw(raw, header)

        // Terminal: the next receive fails the same way rather than waiting.
        for _ in 0..<2 {
            await #expect(throws: TransportError.frame(.invalidLength(length))) {
                try await connection.receive(timeout: patience)
            }
        }
    }

    @Test func aCancelledReceiveThrowsCancellation() async throws {
        let (client, server) = try connectedPair()
        defer { client.close(); server.close() }

        let waiting = Task { try await server.receive(timeout: patience) }
        try await Task.sleep(for: .milliseconds(50))
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }

        // Cancelling one receive does not consume or break the stream.
        try await client.send(payload("still here"))
        #expect(try await server.receive(timeout: patience) == payload("still here"))
    }

    // MARK: A peer that stops reading

    /// Reads and discards until the other side has closed.
    private func drainsToEnd(_ descriptor: Int32) async throws -> Bool {
        try UnixSocket.setNonBlocking(descriptor)
        var buffer = [UInt8](repeating: 0, count: 65536)
        return try await eventually {
            while true {
                let count = read(descriptor, &buffer, buffer.count)
                if count == 0 { return true }
                if count < 0 { return false }
            }
        }
    }

    @Test func cancellingASendClosesTheConnection() async throws {
        let (raw, other) = try rawPair()
        defer { Darwin.close(raw) }
        let connection = FramedConnection(descriptor: other)
        defer { connection.close() }

        // Far more than the socket buffer, and nobody reads: the write waits.
        let sending = Task { try await connection.send(Data(count: Limits.maximumPayload), timeout: nil) }
        try await Task.sleep(for: .milliseconds(50))
        sending.cancel()

        await #expect(throws: CancellationError.self) { try await sending.value }
        // Half a frame is on the wire, so nothing more can follow it.
        await #expect(throws: TransportError.disconnected) { try await connection.send(payload("next")) }
        #expect(try await drainsToEnd(raw))
    }

    @Test func aSendThatTimesOutClosesTheConnection() async throws {
        let (raw, other) = try rawPair()
        defer { Darwin.close(raw) }
        let connection = FramedConnection(descriptor: other)
        defer { connection.close() }

        await #expect(throws: TransportError.timeout) {
            try await connection.send(Data(count: Limits.maximumPayload), timeout: .milliseconds(100))
        }
        await #expect(throws: TransportError.disconnected) { try await connection.send(payload("next")) }
        #expect(try await drainsToEnd(raw))
    }

    @Test func closingFromSeveralTasksResumesEveryWaiterOnce() async throws {
        let big = Data(count: Limits.maximumPayload)
        for _ in 0..<20 {
            let (raw, other) = try rawPair()
            defer { Darwin.close(raw) }
            let connection = FramedConnection(descriptor: other)

            // A continuation resumed twice traps; one never resumed hangs here.
            let failures = await withTaskGroup(of: (any Error)?.self) { group in
                for _ in 0..<4 {
                    group.addTask {
                        do { try await connection.send(big, timeout: patience); return nil } catch { return error }
                    }
                    group.addTask {
                        do { _ = try await connection.receive(timeout: patience); return nil } catch { return error }
                    }
                }
                for _ in 0..<4 {
                    group.addTask { connection.close(); return TransportError.disconnected }
                }
                return await group.reduce(into: []) { $0.append($1) }
            }

            #expect(failures.count == 12)
            #expect(failures.allSatisfy { $0 as? TransportError == .disconnected })
            #expect(try await eventually { connection.liveReceiveTimers == 0 })
        }
    }

    // MARK: A peer that does not wait for replies

    @Test func twoLargestFramesMayWait() async throws {
        let (client, server) = try connectedPair()
        defer { client.close(); server.close() }
        let big = Data(count: Limits.maximumPayload)

        try await client.send(big)
        try await client.send(big)
        for _ in 0..<2 {
            #expect(try await server.receive(timeout: patience) == big)
        }
        try await client.send(payload("next"))
        #expect(try await server.receive(timeout: patience) == payload("next"))
    }

    @Test func aFloodPastTheBufferLimitFailsAfterTheFramesThatFit() async throws {
        let (client, server) = try connectedPair()
        defer { client.close(); server.close() }
        let big = Data(count: Limits.maximumPayload)

        try await client.send(big)
        try await client.send(big)
        // The receiver may hang up before the last write is through.
        try? await client.send(big)
        // Wait until it did. Receiving earlier would make room for the third frame.
        await #expect(throws: TransportError.disconnected) { try await client.receive(timeout: patience) }

        for _ in 0..<2 {
            #expect(try await server.receive(timeout: patience) == big)
        }
        await #expect(throws: TransportError.system("receive buffer", ENOBUFS)) {
            try await server.receive(timeout: patience)
        }
    }

    /// Whether the connection hangs up on a peer that sends one-byte frames
    /// until it has put `bytes` on the wire without ever reading.
    private static func hangsUp(on raw: Int32, after bytes: Int) async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                let frames = [UInt8]((0..<(64 * 1024 / 5)).flatMap { _ in [0, 0, 0, 1, 0x31] as [UInt8] })
                var sent = 0
                while sent < bytes {
                    let count = frames.withUnsafeBytes { write(raw, $0.baseAddress, $0.count) }
                    if count < 0 { return continuation.resume(returning: true) }
                    sent += count
                }
                var event = pollfd(fd: raw, events: Int16(POLLIN), revents: 0)
                let ready = poll(&event, 1, Int32(patience.components.seconds) * 1000)
                var byte: UInt8 = 0
                continuation.resume(returning: ready > 0 && read(raw, &byte, 1) <= 0)
            }
        }
    }

    /// The limit counts headers: otherwise small frames, whose bytes are mostly
    /// header, queue several times over it.
    /// The reading end is slow, not the writing one at fault: the writer waits.
    @Test func aConnectionThatPausesTakesAnyNumberOfFramesInOrder() async throws {
        let (left, right) = try rawPair()
        let sender = FramedConnection(descriptor: left)
        let receiver = FramedConnection(descriptor: right, whenFull: .pause)
        defer { sender.close(); receiver.close() }

        let frames = (0..<6).map { Data(repeating: UInt8($0), count: Limits.maximumPayload) }
        let sent = Atomic<Int>(0)
        let sending = Task {
            for frame in frames {
                try await sender.send(frame, timeout: patience)
                sent.add(1, ordering: .relaxed)
            }
            sender.close()
        }
        // More than fits, and nobody has received anything yet.
        #expect(try await eventually { sent.load(ordering: .relaxed) >= 1 })
        try await Task.sleep(for: .milliseconds(100))
        #expect(sent.load(ordering: .relaxed) < frames.count)
        #expect(receiver.bufferedBytes <= Limits.maximumBufferedBytes)

        for frame in frames {
            #expect(try await receiver.receive(timeout: patience) == frame)
        }
        // The end of the stream comes after everything that was sent.
        await #expect(throws: TransportError.disconnected) { try await receiver.receive(timeout: patience) }
        try await sending.value
    }

    /// One frame that is larger than what is left must still be read to its end.
    @Test func aPausedConnectionNeverWaitsForAFrameItStoppedReading() async throws {
        let (left, right) = try rawPair()
        let sender = FramedConnection(descriptor: left)
        let receiver = FramedConnection(descriptor: right, whenFull: .pause)
        defer { sender.close(); receiver.close() }
        let frames = [Data(count: 1), Data(count: Limits.maximumPayload), Data(count: Limits.maximumPayload - 7), Data(count: 3)]
        let sending = Task { for frame in frames { try await sender.send(frame, timeout: patience) } }
        for frame in frames {
            #expect(try await receiver.receive(timeout: patience).count == frame.count)
        }
        try await sending.value
    }

    @Test func aFloodOfSmallFramesHitsTheSameLimit() async throws {
        let (raw, other) = try rawPair()
        defer { Darwin.close(raw) }
        let connection = FramedConnection(descriptor: other)
        defer { connection.close() }

        #expect(await Self.hangsUp(on: raw, after: Limits.maximumBufferedBytes + 64 * 1024))
    }
}
