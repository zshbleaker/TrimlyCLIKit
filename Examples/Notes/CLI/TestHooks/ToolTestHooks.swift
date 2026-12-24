//
//  ToolTestHooks.swift
//  notes
//
//  Only in the build of Integration/process-test.py: `notes test …`. The test
//  runs without the App Group entitlement, and the system would ask the person
//  at this Mac before it let such a process into the group's container. So the
//  tool, which has the entitlement, looks and writes there for it.
//
//  The other half stands in for an attacker: it gets hold of a socket, or makes
//  one, and hands it to another process. See RawSocket.swift.
//

#if NOTES_PROCESS_TEST
import Foundation
import TrimlyCLIKit

enum ToolTestHooks {
    /// The test cannot wait 30 seconds for a start that is meant to fail.
    static var startupTimeout: Duration? {
        ProcessInfo.processInfo.environment["NOTES_TEST_STARTUP_TIMEOUT"].flatMap(Double.init).map(Duration.seconds)
    }

    static func run(_ arguments: [String]) -> Never {
        do {
            try perform(arguments.first ?? "", Array(arguments.dropFirst()))
        } catch {
            Terminal.note("test: \(error)")
            exit(EXIT_FAILURE)
        }
        exit(EXIT_SUCCESS)
    }

    private static func perform(_ command: String, _ arguments: [String]) throws {
        let first = arguments.first ?? ""
        switch command {
        // These need no container, and the ad hoc copy of the tool has none.
        case "write-fd":
            try RawSocket.write(Data(hex: first), to: 3)
            return waitForEndOfInput("written")
        case "sleep": return waitForEndOfInput("ready")
        default: break
        }

        let files = try EndpointFiles()
        switch command {
        case "endpoint": Terminal.print(files.state())
        case "events": Terminal.print(files.read("events.log"))
        case "config": try files.write("launch-config", arguments.joined(separator: "\n"))
        case "control": try files.write("control", arguments.joined(separator: " "))
        case "reset": files.reset()
        case "ticket": try files.writeTicket(first)
        case "hold":
            try files.holdLaunchLock()
            waitForEndOfInput("held")
        case "give-connection": try RawSocket.send(RawSocket.connect(to: files.socketPath), over: 3)
        case "give-listener": try RawSocket.send(RawSocket.listen(at: files.socketPath), over: 3)
        case "serve-impostor":
            let listener = try RawSocket.listen(at: files.socketPath)
            // Accepted connections stay open, and nothing is ever said on them.
            Thread.detachNewThread { while accept(listener, nil, nil) >= 0 {} }
            waitForEndOfInput("listening")
        case "forked-child": try RawSocket.letAChildWriteTheRequest(socketPath: files.socketPath, title: first)
        default: throw TestHookError("unknown test command \(command)")
        }
    }

    /// Says `word`, then stays until the test closes our standard input.
    private static func waitForEndOfInput(_ word: String) {
        Terminal.print(word)
        while readLine() != nil {}
    }
}

struct TestHookError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

extension Data {
    init(hex: String) {
        self.init()
        var rest = hex[...]
        while rest.count >= 2, let byte = UInt8(rest.prefix(2), radix: 16) {
            append(byte)
            rest = rest.dropFirst(2)
        }
    }
}
#endif
