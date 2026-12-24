//
//  FileLock.swift
//  TrimlyCLIKit
//
//  An exclusive `flock` on a file: who may bind the socket, and who may start
//  the app. The kernel drops it when the process dies, so a crash never
//  strands it.
//
//  Locks belong to open file descriptions, so two descriptors on the same
//  file conflict even inside one process.
//

import Darwin
import Foundation
import Synchronization

final class FileLock: Sendable {
    private let descriptor: Mutex<Int32?>

    private init(descriptor: Int32) {
        self.descriptor = Mutex(descriptor)
    }

    deinit {
        release()
    }

    /// The lock, or nil when someone else holds it. Never waits.
    static func tryAcquire(_ url: URL) throws -> FileLock? {
        let path = url.path(percentEncoded: false)
        let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw TransportError.system("open(lock)", errno) }
        while true {
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
                return FileLock(descriptor: descriptor)
            }
            let code = errno
            if code == EINTR { continue }
            Darwin.close(descriptor)
            if code == EWOULDBLOCK { return nil }
            throw TransportError.system("flock", code)
        }
    }

    /// Polls `tryAcquire` until it succeeds or `timeout` passes (`.timeout`).
    /// Sleeps between tries, so no thread is held while waiting; honours task
    /// cancellation.
    static func acquire(_ url: URL, timeout: Duration) async throws -> FileLock {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while true {
            if let lock = try tryAcquire(url) { return lock }
            let now = clock.now
            guard now < deadline else { throw TransportError.timeout }
            try await Task.sleep(for: min(Limits.lockPollInterval, now.duration(to: deadline)))
        }
    }

    /// Whether another open file description holds the lock right now. An
    /// error other than "busy" counts as not held: only a real holder is
    /// proof that someone is still at work.
    static func isHeldElsewhere(_ url: URL) -> Bool {
        do {
            guard let lock = try tryAcquire(url) else { return true }
            lock.release()
            return false
        } catch {
            return false
        }
    }

    /// Idempotent; also runs on deinit.
    func release() {
        let held = descriptor.withLock { value -> Int32? in
            defer { value = nil }
            return value
        }
        guard let held else { return }
        flock(held, LOCK_UN)
        Darwin.close(held)
    }
}
