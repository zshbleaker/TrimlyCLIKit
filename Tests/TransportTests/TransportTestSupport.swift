//
//  TransportTestSupport.swift
//  TransportTests
//
//  Real descriptors for the transport tests, and the waits around them.
//

import Darwin
import Foundation
import Testing
@testable import TrimlyCLIKit

/// How long a wait that should succeed may take before it counts as hung.
/// A hang detector, not a speed check: a full test run can starve the GCD and
/// cooperative pools for a long time.
let patience: Duration = .seconds(60)

func rawPair() throws -> (Int32, Int32) {
    var descriptors: [Int32] = [-1, -1]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0 else {
        throw TransportError.system("socketpair", errno)
    }
    try UnixSocket.configure(descriptors[0])
    try UnixSocket.configure(descriptors[1])
    return (descriptors[0], descriptors[1])
}

/// Two connected ends, configured like the real ones.
func connectedPair() throws -> (FramedConnection, FramedConnection) {
    let (left, right) = try rawPair()
    return (FramedConnection(descriptor: left), FramedConnection(descriptor: right))
}

/// Writes raw bytes, for what no well-behaved connection would send.
func writeRaw(_ descriptor: Int32, _ bytes: [UInt8]) {
    #expect(bytes.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) } == bytes.count)
}

/// A short socket path in the temporary directory.
func temporarySocketPath() throws -> String {
    let path = FileManager.default.temporaryDirectory
        .appending(path: "s\(UInt32.random(in: 0..<UInt32.max)).sock", directoryHint: .notDirectory)
        .path(percentEncoded: false)
    try #require(path.utf8.count <= Limits.maximumSocketPathBytes, "TMPDIR is too long for a socket path")
    return path
}

/// Checks `condition` until it holds; false after `patience`.
func eventually(_ condition: () -> Bool) async throws -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: patience)
    while true {
        if condition() { return true }
        guard clock.now < deadline else { return false }
        try await Task.sleep(for: .milliseconds(5))
    }
}

func first(of stream: AsyncStream<Int32>, within timeout: Duration = patience) async -> Int32? {
    await withTaskGroup(of: Int32?.self) { group in
        group.addTask {
            for await value in stream { return value }
            return nil
        }
        group.addTask {
            try? await Task.sleep(for: timeout)
            return nil
        }
        let value = await group.next() ?? nil
        group.cancelAll()
        return value
    }
}
