//
//  ExchangeTestSupport.swift
//  TrimlyCLIKitTests
//
//  Real sockets to run an exchange over, a check that knows this process, and
//  ways to wait.
//

import Darwin
import Foundation
import Synchronization
import Testing
@testable import TrimlyCLIKit

/// How long a wait that should succeed may take before it counts as hung. Not a
/// speed check: a full test run can starve the pools for a long time.
let patience: Duration = .seconds(60)

// MARK: - Peers

extension PeerCheck {
    /// Accepts whoever used the other end last, instead of asking for a signature,
    /// which needs signed processes. Confirming is the real thing.
    static let anyone = PeerCheck { descriptor in
        VerifiedPeer(auditToken: try PeerVerifier.auditToken(ofPeerOn: descriptor), path: nil)
    }

    static let nobody = PeerCheck { _ in throw TransportError.peerRejected("test") }
}

/// Writes `note` to `descriptor` from another process, which becomes the one that
/// used the socket last. It lives until `finish`: the kernel does not name a process
/// that has ended.
func writeFromAnotherProcess(_ note: Note, to descriptor: Int32) throws -> OtherProcess {
    let input = Pipe()
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/cat")
    process.standardInput = input
    process.standardOutput = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
    try process.run()
    try input.fileHandleForWriting.write(contentsOf: Frame.encode(JSONEncoder().encode(note)))
    return OtherProcess(process: process, input: input)
}

struct OtherProcess {
    let process: Process
    let input: Pipe

    func finish() {
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
    }
}

// MARK: - Sockets

func rawPair() throws -> (Int32, Int32) {
    var descriptors: [Int32] = [-1, -1]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0 else {
        throw TransportError.system("socketpair", errno)
    }
    try UnixSocket.configure(descriptors[0])
    try UnixSocket.configure(descriptors[1])
    return (descriptors[0], descriptors[1])
}

func connectedPair() throws -> (FramedConnection, FramedConnection) {
    let (left, right) = try rawPair()
    return (FramedConnection(descriptor: left), FramedConnection(descriptor: right))
}

func temporarySocketPath() throws -> String {
    let path = FileManager.default.temporaryDirectory
        .appending(path: "x\(UInt32.random(in: 0..<UInt32.max)).sock", directoryHint: .notDirectory)
        .path(percentEncoded: false)
    try #require(path.utf8.count <= Limits.maximumSocketPathBytes, "TMPDIR is too long for a socket path")
    return path
}

func writeRaw(_ bytes: Data, to descriptor: Int32) {
    #expect(bytes.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) } == bytes.count)
}

func writeFrame(_ note: Note, to descriptor: Int32) throws {
    writeRaw(try Frame.encode(JSONEncoder().encode(note)), to: descriptor)
}

/// Reads one message and nothing after it.
func readNote(from descriptor: Int32) async throws -> Note {
    try JSONDecoder().decode(Note.self, from: try await FirstFrame.receive(on: descriptor, timeout: patience))
}

extension FramedConnection {
    func send(_ note: Note) async throws { try await send(JSONEncoder().encode(note)) }

    func note() async throws -> Note {
        try JSONDecoder().decode(Note.self, from: try await receive(timeout: patience))
    }

    /// Every message until the other end closes.
    func notesUntilClosed() async throws -> [Note] {
        var notes: [Note] = []
        while true {
            do {
                notes.append(try await note())
            } catch TransportError.disconnected {
                return notes
            }
        }
    }
}

extension FramedConnection {
    /// Closes, and waits until the descriptor is closed too, which a queue does later.
    func closeCompletely() async throws {
        let socket = try #require(kernelSocket(behind: descriptor))
        close()
        #expect(try await eventually { stillOpen([socket]) == 0 })
    }
}

/// The kernel's name for the socket behind `descriptor`. Numbers are reused at
/// once and other tests open sockets too, so counting numbers would say nothing.
func kernelSocket(behind descriptor: Int32) -> UInt64? {
    var info = socket_fdinfo()
    let size = Int32(MemoryLayout<socket_fdinfo>.size)
    guard proc_pidfdinfo(getpid(), descriptor, PROC_PIDFDSOCKETINFO, &info, size) == size else { return nil }
    return info.psi.soi_so
}

func stillOpen(_ sockets: Set<UInt64>) -> Int {
    (0..<getdtablesize()).count { kernelSocket(behind: $0).map(sockets.contains) ?? false }
}

// MARK: - Waiting

final class Recorder<Value: Sendable>: Sendable {
    private let storage = Mutex<[Value]>([])
    var values: [Value] { storage.withLock { $0 } }
    var count: Int { values.count }
    func append(_ value: Value) { storage.withLock { $0.append(value) } }
}

/// Lets go of everyone who waits, once opened. Not cancellable on purpose: a
/// handler that waits here ignores its cancellation.
final class Gate: Sendable {
    private struct State {
        var isOpen = false
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    func open() {
        let waiting = state.withLock { state in
            defer { state = State(isOpen: true) }
            return state.waiting
        }
        waiting.forEach { $0.resume() }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let isOpen = state.withLock { state in
                if !state.isOpen { state.waiting.append(continuation) }
                return state.isOpen
            }
            if isOpen { continuation.resume() }
        }
    }
}

/// Checks `condition` until it holds; false after `patience`.
func eventually(_ condition: () -> Bool) async throws -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: patience)
    while true {
        if condition() { return true }
        guard clock.now < deadline else { return false }
        try await Task.sleep(for: .milliseconds(2))
    }
}

func untilCancelled() async {
    while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
}
