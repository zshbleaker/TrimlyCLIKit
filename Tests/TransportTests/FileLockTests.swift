//
//  FileLockTests.swift
//  TransportTests
//
//  Exclusion and release of the file locks.
//

import Foundation
import Testing
@testable import TrimlyCLIKit

@Suite("File lock")
struct FileLockTests {
    private func lockURL() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "lock-\(UUID().uuidString).lock")
    }

    @Test func aHeldLockIsNotAcquiredTwice() throws {
        let url = lockURL()
        defer { try? FileManager.default.removeItem(at: url) }

        let first = try #require(try FileLock.tryAcquire(url))
        #expect(try FileLock.tryAcquire(url) == nil)
        #expect(FileLock.isHeldElsewhere(url))

        first.release()
        first.release()  // idempotent
        #expect(!FileLock.isHeldElsewhere(url))
        let second = try #require(try FileLock.tryAcquire(url))
        second.release()
    }

    @Test func checkingWhetherALockIsHeldDoesNotKeepIt() throws {
        let url = lockURL()
        defer { try? FileManager.default.removeItem(at: url) }

        #expect(!FileLock.isHeldElsewhere(url))
        let lock = try #require(try FileLock.tryAcquire(url))
        lock.release()
    }

    @Test func aLockNobodyKeepsIsReleased() throws {
        let url = lockURL()
        defer { try? FileManager.default.removeItem(at: url) }

        _ = try FileLock.tryAcquire(url)
        #expect(!FileLock.isHeldElsewhere(url))
    }
}
