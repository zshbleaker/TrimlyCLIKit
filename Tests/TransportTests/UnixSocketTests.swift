//
//  UnixSocketTests.swift
//  TransportTests
//
//  Which socket paths connect and bind, and which are refused.
//

import Darwin
import Foundation
import Testing
@testable import TrimlyCLIKit

@Suite("Unix socket")
struct UnixSocketTests {
    @Test func aMissingOrDeadEndpointIsTheLaunchCondition() throws {
        let path = try temporarySocketPath()
        defer { unlink(path) }

        #expect(throws: TransportError.endpointMissing) { _ = try UnixSocket.connect(path: path) }

        // A socket file left behind by an owner that is gone: refused, which
        // is also "missing".
        Darwin.close(try UnixSocket.bindListener(path: path))
        #expect(throws: TransportError.endpointMissing) { _ = try UnixSocket.connect(path: path) }
    }

    /// A socket path of exactly `count` bytes in the temporary directory.
    private func socketPath(bytes count: Int) throws -> String {
        let directory = FileManager.default.temporaryDirectory.path(percentEncoded: false)
        let prefix = directory.hasSuffix("/") ? directory : directory + "/"
        let tag = String(UInt32.random(in: 0..<UInt32.max))
        let padding = count - prefix.utf8.count - tag.utf8.count
        try #require(padding >= 0, "TMPDIR is too long for a socket path")
        return prefix + tag + String(repeating: "x", count: padding)
    }

    @Test func theLongestPathThatFitsWorks() throws {
        let path = try socketPath(bytes: Limits.maximumSocketPathBytes)
        defer { unlink(path) }

        let listener = try UnixSocket.bindListener(path: path)
        defer { Darwin.close(listener) }
        Darwin.close(try UnixSocket.connect(path: path))
        #expect(FileManager.default.fileExists(atPath: path))
    }

    @Test func aTooLongPathIsRefusedNotTruncated() throws {
        let path = try socketPath(bytes: Limits.maximumSocketPathBytes + 1)
        // What a truncating bind would name, and unlink first.
        let truncated = String(path.dropLast())
        #expect(FileManager.default.createFile(atPath: truncated, contents: nil))
        defer { unlink(truncated) }

        let refusal = TransportError.system("sockaddr_un", ENAMETOOLONG)
        #expect(throws: refusal) { _ = try UnixSocket.connect(path: path) }
        #expect(throws: refusal) { _ = try UnixSocket.bindListener(path: path) }
        #expect(FileManager.default.fileExists(atPath: truncated))
    }

    @Test func aPathWithANULIsRefused() {
        let refusal = TransportError.system("sockaddr_un", EINVAL)
        #expect(throws: refusal) { _ = try UnixSocket.connect(path: "/tmp/a\0b") }
        #expect(throws: refusal) { _ = try UnixSocket.bindListener(path: "/tmp/a\0b") }
    }
}
