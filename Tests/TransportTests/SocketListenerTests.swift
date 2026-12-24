//
//  SocketListenerTests.swift
//  TransportTests
//
//  Accepting over a real socket: frames, bursts, back-off and release.
//

import Darwin
import Foundation
import Synchronization
import Testing
@testable import TrimlyCLIKit

@Suite("Socket listener")
struct SocketListenerTests {
    @Test func aListenerAcceptsAndTheConnectionCarriesFrames() async throws {
        let path = try temporarySocketPath()
        defer { unlink(path) }

        let (accepted, sink) = AsyncStream.makeStream(of: Int32.self)
        let listener = SocketListener(descriptor: try UnixSocket.bindListener(path: path)) { sink.yield($0) }
        defer { listener.cancel() }
        listener.start()

        var mode = stat()
        #expect(stat(path, &mode) == 0)
        #expect(mode.st_mode & 0o777 == 0o600)

        let client = FramedConnection(descriptor: try UnixSocket.connect(path: path))
        defer { client.close() }
        let descriptor = try #require(await first(of: accepted))
        #expect(fcntl(descriptor, F_GETFD) & FD_CLOEXEC != 0)
        let server = FramedConnection(descriptor: descriptor)
        defer { server.close() }

        try await client.send(Data("ping".utf8))
        #expect(try await server.receive(timeout: patience) == Data("ping".utf8))
        try await server.send(Data("pong".utf8))
        #expect(try await client.receive(timeout: patience) == Data("pong".utf8))
    }

    @Test func aBurstOfConnectionsIsAllServed() async throws {
        let path = try temporarySocketPath()
        defer { unlink(path) }

        let listener = SocketListener(descriptor: try UnixSocket.bindListener(path: path)) { descriptor in
            let server = FramedConnection(descriptor: descriptor)
            _ = Task {
                try await server.send(try await server.receive(timeout: patience))
                // Held until the client hangs up, so the echo is not cut off.
                _ = try? await server.receive(timeout: patience)
            }
        }
        defer { listener.cancel() }
        listener.start()

        try await withThrowingTaskGroup { group in
            for index in 0..<200 {
                group.addTask {
                    // A full accept queue refuses like a missing endpoint does.
                    let deadline = ContinuousClock.now.advanced(by: patience)
                    var descriptor: Int32 = -1
                    while descriptor < 0 {
                        do {
                            descriptor = try UnixSocket.connect(path: path)
                        } catch TransportError.endpointMissing where ContinuousClock.now < deadline {
                            try await Task.sleep(for: .milliseconds(1))
                        }
                    }
                    let client = FramedConnection(descriptor: descriptor)
                    defer { client.close() }
                    let frame = Data("client \(index)".utf8)
                    try await client.send(frame)
                    #expect(try await client.receive(timeout: patience) == frame)
                }
            }
            try await group.waitForAll()
        }
    }

    @Test func cancellingBeforeStartClosesTheListeningDescriptor() async throws {
        let path = try temporarySocketPath()
        defer { unlink(path) }

        let listener = SocketListener(descriptor: try UnixSocket.bindListener(path: path)) { _ in }
        listener.cancel()
        listener.cancel()  // idempotent

        #expect(try await refuses(path))
    }

    /// Nothing listens once the descriptor is closed.
    private func refuses(_ path: String) async throws -> Bool {
        try await eventually {
            guard let descriptor = try? UnixSocket.connect(path: path) else { return true }
            Darwin.close(descriptor)
            return false
        }
    }

    // MARK: Accept back-off

    @Test func onlyAnEmptyQueueAndAGoneClientAreNotBackedOff() {
        #expect(AcceptFailure.after(errno: EAGAIN) == .drained)
        #expect(AcceptFailure.after(errno: EWOULDBLOCK) == .drained)
        #expect(AcceptFailure.after(errno: EINTR) == .tryNext)
        #expect(AcceptFailure.after(errno: ECONNABORTED) == .tryNext)
        #expect(AcceptFailure.after(errno: EMFILE) == .backOff)
        #expect(AcceptFailure.after(errno: ENFILE) == .backOff)
        #expect(AcceptFailure.after(errno: ENOBUFS) == .backOff)
        #expect(AcceptFailure.after(errno: ENOMEM) == .backOff)
    }

    @Test func aListenerOutOfDescriptorsBacksOffInsteadOfSpinning() async throws {
        let path = try temporarySocketPath()
        defer { unlink(path) }

        let failing = Atomic<Bool>(true)
        let calls = Atomic<Int>(0)
        let (accepted, sink) = AsyncStream.makeStream(of: Int32.self)
        let listener = SocketListener(
            descriptor: try UnixSocket.bindListener(path: path),
            accept: { descriptor in
                calls.add(1, ordering: .relaxed)
                if failing.load(ordering: .relaxed) {
                    errno = EMFILE
                    return -1
                }
                return Darwin.accept(descriptor, nil, nil)
            },
            backOff: .milliseconds(100)
        ) { sink.yield($0) }
        defer { listener.cancel() }
        listener.start()

        // A queued client keeps the level-triggered source readable.
        let client = try UnixSocket.connect(path: path)
        defer { Darwin.close(client) }
        let started = ContinuousClock.now
        try await Task.sleep(for: .milliseconds(450))
        let elapsed = ContinuousClock.now - started
        // At most one try per back-off interval (the wait may overrun under a
        // loaded test run, so the bound follows the measured time). Spinning is
        // hundreds of thousands of calls.
        let allowed = Int(elapsed / .milliseconds(100)) + 5
        #expect(calls.load(ordering: .relaxed) <= allowed)

        // And it listens again once the failure clears.
        failing.store(false, ordering: .relaxed)
        Darwin.close(try #require(await first(of: accepted)))
    }

    /// The owner may let go while the accept handler is still running, and the
    /// handler then backs off. The source has to outlive its listener for that.
    @Test func aListenerReleasedWhileAcceptingCanStillBackOff() async throws {
        let path = try temporarySocketPath()
        defer { unlink(path) }

        let owner = Mutex<SocketListener?>(nil)
        let calls = Atomic<Int>(0)
        let listening = try UnixSocket.bindListener(path: path)
        owner.withLock {
            $0 = SocketListener(
                descriptor: listening,
                accept: { descriptor in
                    if calls.add(1, ordering: .relaxed).oldValue == 0 {
                        return Darwin.accept(descriptor, nil, nil)
                    }
                    errno = EMFILE
                    return -1
                },
                backOff: .milliseconds(20)
            ) { descriptor in
                Darwin.close(descriptor)
                owner.withLock { $0 = nil }
            }
            $0?.start()
        }

        let client = try UnixSocket.connect(path: path)
        defer { Darwin.close(client) }

        #expect(try await eventually { calls.load(ordering: .relaxed) >= 2 })
        #expect(try await refuses(path))
    }
}
