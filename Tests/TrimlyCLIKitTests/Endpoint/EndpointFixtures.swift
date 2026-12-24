//
//  EndpointFixtures.swift
//  TrimlyCLIKitTests
//
//  A configuration that is right, a system that answers without a signature or
//  a group container, and a directory that is removed again.
//

import Darwin
import Foundation
@testable import TrimlyCLIKit

extension EndpointConfiguration {
    static func notes(
        appIdentifier: String = "com.example.notes",
        cliIdentifier: String = "com.example.notes.cli",
        groupSuffix: String = "Notes",
        directoryName: String = "CLI",
        socketName: String = "v1.sock",
        ownerLockName: String = "owner.lock",
        launchLockName: String = "launch.lock",
        launchTicketName: String = "launch-ticket.json",
        protocolMajor: Int = 1
    ) -> EndpointConfiguration {
        EndpointConfiguration(
            appIdentifier: appIdentifier,
            cliIdentifier: cliIdentifier,
            groupSuffix: groupSuffix,
            directoryName: directoryName,
            socketName: socketName,
            ownerLockName: ownerLockName,
            launchLockName: launchLockName,
            launchTicketName: launchTicketName,
            protocolMajor: protocolMajor
        )
    }
}

/// Its path is short: a socket path has to fit behind it.
final class TemporaryDirectory: Sendable {
    let url = FileManager.default.temporaryDirectory
        .appending(path: "ck-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)

    init() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    func file(_ name: String) -> URL {
        url.appending(path: name, directoryHint: .notDirectory)
    }
}

/// The permission bits of what is at `url` itself, not behind a link.
func mode(of url: URL) -> mode_t? {
    var path = url.path(percentEncoded: false)
    while path.count > 1, path.hasSuffix("/") { path.removeLast() }
    var status = stat()
    guard lstat(path, &status) == 0 else { return nil }
    return status.st_mode & 0o7777
}
