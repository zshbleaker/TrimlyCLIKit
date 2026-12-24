//
//  EndpointFiles.swift
//  notes
//
//  Only in the build of Integration/process-test.py: the files through which the
//  app and the tool meet, as the library lays them out in the group container,
//  and the test's own files beside them.
//

#if NOTES_PROCESS_TEST
import Foundation
import TrimlyCLIKit

struct EndpointFiles {
    private let endpoint: URL
    private let test: URL

    var socketPath: String { endpoint.appending(path: "v1.sock").path }

    init() throws {
        guard let container = ProcessTestIdentity.container else { throw TestHookError("no App Group container") }
        endpoint = container.appending(path: "CLI")
        test = container.appending(path: "test")
        for folder in [endpoint, test] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        chmod(endpoint.path, 0o700)
    }

    func state() -> String {
        let ticket = endpoint.appending(path: "launch-ticket.json").path
        return """
            {"socket": \(FileManager.default.fileExists(atPath: socketPath)), \
            "ownerLockHeld": \(isHeld("owner.lock")), \
            "launchLockHeld": \(isHeld("launch.lock")), \
            "ticket": \(FileManager.default.fileExists(atPath: ticket))}
            """
    }

    func read(_ name: String) -> String {
        (try? String(contentsOf: test.appending(path: name), encoding: .utf8)) ?? ""
    }

    func write(_ name: String, _ text: String) throws {
        try Data(text.utf8).write(to: test.appending(path: name), options: .atomic)
    }

    /// Everything a run before may have left behind.
    func reset() {
        for name in ["events.log", "launch-config", "control"] {
            try? FileManager.default.removeItem(at: test.appending(path: name))
        }
        try? FileManager.default.removeItem(at: endpoint.appending(path: "launch-ticket.json"))
    }

    /// A ticket as a tool writes it, or one that must not count.
    func writeTicket(_ kind: String) throws {
        var executable = [UInt8](repeating: 0, count: Int(4 * MAXPATHLEN))
        let length = proc_pidpath(getpid(), &executable, UInt32(executable.count))
        let tool = URL(fileURLWithPath: String(decoding: executable.prefix(Int(max(length, 0))), as: UTF8.self))
        let app = tool.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

        let age: TimeInterval = kind == "expired" ? 60 : 0
        let path = kind == "foreign" ? "/Applications/Another.app" : CodeIdentity.canonicalPath(app.path)
        let ticket: [String: Any] = [
            "nonce": UUID().uuidString,
            "createdAt": ISO8601DateFormatter().string(from: Date(timeIntervalSinceNow: -age)),
            "protocolMajor": 1,
            "appPath": path,
        ]
        var data = try JSONSerialization.data(withJSONObject: ticket)
        if kind == "corrupt" { data = data.prefix(data.count / 2) }
        try data.write(to: endpoint.appending(path: "launch-ticket.json"), options: .atomic)
    }

    /// Kept until this process ends.
    func holdLaunchLock() throws {
        let descriptor = open(endpoint.appending(path: "launch.lock").path, O_RDWR | O_CREAT, 0o600)
        guard descriptor >= 0, flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            throw TestHookError("the launch lock is taken")
        }
    }

    private func isHeld(_ name: String) -> Bool {
        let descriptor = open(endpoint.appending(path: name).path, O_RDWR)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return false }
        return errno == EWOULDBLOCK
    }
}
#endif
