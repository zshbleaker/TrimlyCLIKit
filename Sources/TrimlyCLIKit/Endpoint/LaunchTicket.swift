//
//  LaunchTicket.swift
//  TrimlyCLIKit
//
//  "Please start in the background." A tool writes the ticket while it holds
//  the launch lock, just before it asks the system to open the app. The app
//  reads and deletes it before it builds its first window. A ticket carries no
//  command and no secret, and it grants nothing: it only decides whether the
//  first window is shown, and one that is late or damaged means an ordinary
//  start.
//
//  The keys and the date format are a file format. An update of the app can
//  leave a ticket of the version before it, or start with one.
//

import Darwin
import Foundation

struct LaunchTicket: Codable, Equatable, Sendable {
    var nonce: UUID
    var createdAt: Date
    var protocolMajor: Int
    /// The app the tool meant to start, as `CodeIdentity.canonicalPath` spells it.
    var appPath: String

    init(appPath: String, protocolMajor: Int, createdAt: Date = Date(), nonce: UUID = UUID()) {
        self.nonce = nonce
        self.createdAt = createdAt
        self.protocolMajor = protocolMajor
        self.appPath = appPath
    }

    static let maximumAge: TimeInterval = 30

    /// Whether this start is the one the ticket asked for: fresh, this protocol, this
    /// copy of the app, and a tool still holding the launch lock (so the ticket is not
    /// left over from one that gave up).
    func accepts(now: Date, appPath expected: String, protocolMajor major: Int, launchLockHeld: Bool) -> Bool {
        (0...Self.maximumAge).contains(now.timeIntervalSince(createdAt))
            && protocolMajor == major
            && appPath == expected
            && launchLockHeld
    }

    // MARK: File

    /// Far above what a path of the longest possible length needs.
    static let maximumFileBytes = 16 * 1024

    /// Replaces what is at `url` in one step, so the app never reads half a ticket.
    func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    /// The ticket at `url`, or nil when there is none that can be read. The app reads
    /// it on its main thread before it has a window, so nothing at that path may make
    /// it wait or read much: only a small regular file counts, and no link is followed.
    static func read(from url: URL) -> LaunchTicket? {
        let descriptor = open(url.path(percentEncoded: false), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG else { return nil }

        // One byte more than allowed, to see that there is more.
        var bytes = [UInt8](repeating: 0, count: maximumFileBytes + 1)
        var count = 0
        while count < bytes.count {
            let read = bytes.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress! + count, $0.count - count) }
            if read < 0, errno == EINTR { continue }
            guard read >= 0 else { return nil }
            if read == 0 { break }
            count += read
        }
        guard count <= maximumFileBytes else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(LaunchTicket.self, from: Data(bytes[..<count]))
    }

    /// Removes the ticket at `url` if it is still the one with this nonce. For the
    /// tool that wrote it, under the launch lock: the app may have taken it, and after
    /// that another tool may have written its own.
    static func remove(at url: URL, ifNonceIs nonce: UUID) {
        guard read(from: url)?.nonce == nonce else { return }
        unlink(url.path(percentEncoded: false))
    }
}
