//
//  InteroperationTests.swift
//  TrimlyCLIKitTests
//
//  Version 1.1 of the protocol against version 1.0, in both directions. The other
//  side is the recorded bytes of 1.0, and what 1.0 read of a message, frozen here.
//

import Foundation
import Testing
@testable import TrimlyCLIKit

/// What a peer of version 1.0 reads. It must stay as it is.
private enum First {
    struct Version: Decodable, Equatable { let major, minor: Int }

    struct Handshake: Decodable {
        struct App: Decodable, Equatable { let version, build, path: String? }
        let type, service: String
        let `protocol`: Version
        let instance: UUID
        let state: String
        let commands: [String]
        let app: App
    }

    struct Failure: Decodable {
        struct Body: Decodable, Equatable { let source, code, message: String, recovery: String? }
        let type: String
        let id: UUID?
        let error: Body
    }
}

private let requestID = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!

/// The recorded welcome, from the app the test tool is inside of.
private func recordedWelcome(state: String = "ready") throws -> Data {
    let text = String(decoding: try sample("app-handshake-ready"), as: UTF8.self)
    return Data(text
        .replacingOccurrences(of: "/Applications/Notes.app", with: LaunchFixture.app)
        .replacingOccurrences(of: #""state":"ready""#, with: #""state":"\#(state)""#).utf8)
}

@Suite("Protocol 1.0 and 1.1")
struct InteroperationTests {
    private let rig: Rig

    init() throws { rig = try Rig() }

    // MARK: A tool of 1.0, this app

    private func greetedTool(expecting state: String = "ready") async throws -> FramedConnection {
        let tool = try rig.rawTool()
        try await tool.send(sample("tool-handshake"))
        let payload = try await tool.receive(timeout: patience)
        let welcome = try JSONDecoder().decode(First.Handshake.self, from: payload)
        #expect(welcome.type == "handshake")
        #expect(welcome.service == "TrimlyCLIKit")
        #expect(welcome.protocol == First.Version(major: 1, minor: 1))
        #expect(welcome.state == state)
        #expect(welcome.commands == ["notes.list"])
        #expect(welcome.app == First.Handshake.App(version: "1.2", build: "42", path: LaunchFixture.app))
        return tool
    }

    private func serve(
        _ handler: @escaping @Sendable (ListNotes.Input, CLIContext<ListNotes>) async throws -> [ListNotes.Note]
    ) async throws -> CLIServer {
        let server = rig.server()
        try server.handle(ListNotes.self, handler: handler)
        try await rig.start(server)
        return server
    }

    @Test func anOlderToolGetsTheSameAnswer() async throws {
        let server = try await serve { input, context in
            #expect(input.limit == 20)
            #expect(context.requestID == requestID)
            return [.init(id: "n1", title: "Käse/Brot")]
        }
        defer { server.stop() }
        let tool = try await greetedTool()
        try await tool.send(sample("request"))
        #expect(try await tool.receive(timeout: patience) == sample("result"))
    }

    @Test func anOlderToolReadsAnErrorWithDetails() async throws {
        let server = try await serve { _, _ in
            throw CLICommandError(
                code: "ambiguous-title", message: "Two notes have this title.", recovery: "Name one by its id.",
                details: ["candidates": ["n1", "n7"]]
            )
        }
        defer { server.stop() }
        let tool = try await greetedTool()
        try await tool.send(sample("request"))
        let payload = try await tool.receive(timeout: patience)
        #expect(payload == (try sample("error-with-details")))
        let failure = try JSONDecoder().decode(First.Failure.self, from: payload)
        #expect(failure.type == "error")
        #expect(failure.id == requestID)
        #expect(failure.error == First.Failure.Body(
            source: "command", code: "ambiguous-title", message: "Two notes have this title.",
            recovery: "Name one by its id."
        ))
    }

    @Test func anOlderToolCanCancel() async throws {
        let server = try await serve { _, context in
            await untilCancelled()
            #expect(context.isToolWaiting)
            throw CancellationError()
        }
        defer { server.stop() }
        let tool = try await greetedTool()
        try await tool.send(sample("request"))
        try await tool.send(sample("cancel"))
        let failure = try JSONDecoder().decode(First.Failure.self, from: try await tool.receive(timeout: patience))
        #expect(failure.error.code == "cancelled")
    }

    @Test func anOlderToolLearnsThatTheServiceIsOff() async throws {
        let server = try await serve { _, _ in [] }
        defer { server.stop() }
        server.isEnabled = false
        let tool = try await greetedTool(expecting: "disabled")
        try await tool.send(sample("request"))
        let failure = try JSONDecoder().decode(First.Failure.self, from: try await tool.receive(timeout: patience))
        #expect(failure.id == requestID)
        #expect(failure.error.source == "service")
        #expect(failure.error.code == "service-disabled")
    }

    // MARK: This tool, an app of 1.0

    /// It answers the recorded request with `replies`.
    private func olderApp(state: String = "ready", replies: [Data]) throws -> FakeApp {
        let welcome = try recordedWelcome(state: state)
        let request = try sample("request")
        return try FakeApp(at: rig.socketPath) { connection in
            _ = try await connection.message(ToolHandshake.self)
            try await connection.send(welcome)
            let received = try await connection.receive(timeout: patience)
            #expect(received == request)
            for reply in replies { try await connection.send(reply) }
        }
    }

    private func list<Command: CLICommand>(
        _ command: Command.Type = ListNotes.self
    ) async throws(CLIError) -> Command.Output where Command.Input == ListNotes.Input {
        try await rig.client().send(command, input: .init(limit: 20), requestID: requestID)
    }

    @Test func anOlderAppIsUnderstood() async throws {
        let app = try olderApp(replies: [sample("result")])
        #expect(try await list().map(\.title) == ["Käse/Brot"])
        #expect(app.connections.count == 1)
    }

    @Test func anErrorOfAnOlderAppHasNoDetails() async throws {
        let app = try olderApp(replies: [sample("error-of-command")])
        let error = await #expect(throws: CLIError.self) { try await list() }
        #expect(error.map(Verdict.init) == Verdict(.remote, "note-not-found", .ended))
        #expect(error?.recovery == "Run “notes list”.")
        #expect(error?.details(as: [String: String].self) == nil)
        #expect(error?.app?.version == .test)
        #expect(app.connections.count == 1)
    }

    /// The same command, declared to work also then.
    private struct AlwaysListNotes: CLICommand {
        static let name = ListNotes.name
        static let isAnsweredWhileDisabled = true
        typealias Input = ListNotes.Input
        typealias Output = ListNotes.Output
    }

    /// It knows no exceptions. Asking it does no harm: it says so itself.
    @Test func anOlderAppRefusesEverythingWhileItIsOff() async throws {
        let refusal = Data("""
            {"error":{"code":"service-disabled","message":"Off.","source":"service"},\
            "id":"\(requestID.uuidString)","type":"error"}
            """.utf8)
        let app = try olderApp(state: "disabled", replies: [refusal])
        let expected = Verdict(.remote, "service-disabled", .notRun)
        let asked = await verdict { () async throws(CLIError) in try await list(AlwaysListNotes.self) }
        #expect(asked == expected)
        let refused = await verdict { () async throws(CLIError) in try await list() }
        #expect(refused == expected)
        #expect(app.connections.count == 2)
    }
}
