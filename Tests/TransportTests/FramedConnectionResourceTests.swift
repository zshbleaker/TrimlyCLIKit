//
//  FramedConnectionResourceTests.swift
//  TransportTests
//
//  What a connection must not leave behind: a receive timer that outlives its
//  receive, or a descriptor that outlives its connection.
//

import Darwin
import Foundation
import Testing
@testable import TrimlyCLIKit

@Suite("Framed connection resources")
struct FramedConnectionResourceTests {
    /// The disconnect watcher's shape: a receive with a week-long limit.
    private static let watchLimit: Duration = .seconds(7 * 24 * 3600)

    @Test func aWaitingReceiveHoldsOneTimerAndAFinishedOneNone() async throws {
        let (client, server) = try connectedPair()
        defer { client.close(); server.close() }
        #expect(server.liveReceiveTimers == 0)

        let waiting = Task { try await server.receive(timeout: Self.watchLimit) }
        #expect(try await eventually { server.liveReceiveTimers == 1 })
        try await client.send(Data("frame".utf8))
        #expect(try await waiting.value == Data("frame".utf8))

        #expect(try await eventually { server.liveReceiveTimers == 0 })
    }

    @Test func aTimedOutCancelledOrClosedReceiveLeavesNoTimer() async throws {
        let (client, server) = try connectedPair()
        defer { client.close(); server.close() }

        await #expect(throws: TransportError.timeout) {
            try await server.receive(timeout: .milliseconds(100))
        }
        #expect(try await eventually { server.liveReceiveTimers == 0 })

        let cancelled = Task { try await server.receive(timeout: Self.watchLimit) }
        #expect(try await eventually { server.liveReceiveTimers == 1 })
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try await eventually { server.liveReceiveTimers == 0 })

        let closed = Task { try await server.receive(timeout: Self.watchLimit) }
        #expect(try await eventually { server.liveReceiveTimers == 1 })
        server.close()
        await #expect(throws: TransportError.disconnected) { try await closed.value }
        #expect(try await eventually { server.liveReceiveTimers == 0 })
    }

    // MARK: Descriptors

    /// The kernel's name for the socket behind `descriptor`. Descriptor numbers
    /// are reused at once, and other tests open sockets at the same time, so
    /// counting numbers would say nothing.
    private static func socket(behind descriptor: Int32) -> UInt64? {
        var info = socket_fdinfo()
        let size = Int32(MemoryLayout<socket_fdinfo>.size)
        guard proc_pidfdinfo(getpid(), descriptor, PROC_PIDFDSOCKETINFO, &info, size) == size else { return nil }
        return info.psi.soi_so
    }

    private static func stillOpen(_ sockets: Set<UInt64>) -> Int {
        (0..<getdtablesize()).count { socket(behind: $0).map(sockets.contains) ?? false }
    }

    @Test func manyConnectionsLeaveNoDescriptorOrTimerBehind() async throws {
        let path = try temporarySocketPath()
        defer { unlink(path) }
        let (accepted, sink) = AsyncStream.makeStream(of: Int32.self)
        let listening = try UnixSocket.bindListener(path: path)
        var sockets: Set<UInt64> = [try #require(Self.socket(behind: listening))]
        let listener = SocketListener(descriptor: listening) { sink.yield($0) }
        listener.start()
        var arrivals = accepted.makeAsyncIterator()

        for index in 0..<200 {
            let outgoing = try UnixSocket.connect(path: path)
            let incoming = try #require(await arrivals.next())
            sockets.insert(try #require(Self.socket(behind: outgoing)))
            sockets.insert(try #require(Self.socket(behind: incoming)))

            let client = FramedConnection(descriptor: outgoing)
            let server = FramedConnection(descriptor: incoming)
            try await client.send(Data("ping".utf8))
            _ = try await server.receive(timeout: patience)
            #expect(try await eventually { server.liveReceiveTimers == 0 })
            // Every other pair is only let go of: that closes them too.
            if index.isMultiple(of: 2) {
                client.close()
                server.close()
            }
        }
        listener.cancel()

        #expect(try await eventually { Self.stillOpen(sockets) == 0 })
    }
}
