//
//  GettingStartedTests.swift
//  TrimlyCLIKitTests
//
//  The first steps as the documentation shows them. Quote from here, so that what it
//  says compiles and works. Everything a reader has to write uses public API only.
//

import Foundation
import Testing
@testable import TrimlyCLIKit

// MARK: - In a file that the app and the tool both compile

let config = CLIConfiguration(
    appIdentifier: "com.example.Notes",
    cliIdentifier: "com.example.Notes.CLI",
    appGroup: .teamPrefixed("Notes")
)

struct ListNotes: CLICommand {
    static let name = "notes.list"
    struct Input: Codable, Sendable { let limit: Int }
    struct Note: Codable, Sendable { let id: String, title: String }
    typealias Output = [Note]
}

struct ExportNotes: CLICommand {
    static let name = "notes.export"
    struct Input: Codable, Sendable { let folder: String }
    struct Progress: Codable, Sendable { let done: Int, total: Int }
    struct Output: Codable, Sendable { let exported: Int, isComplete: Bool }
}

// MARK: - In the app

actor NoteLibrary {
    private let titles = ["Water the plants", "Return the library book", "Call home"]

    func list(limit: Int) throws -> [ListNotes.Note] {
        guard limit > 0 else {
            throw CLICommandError(
                code: "invalid-limit", message: "The limit must be at least 1.", recovery: "Leave it out to see all notes."
            )
        }
        return titles.prefix(limit).enumerated().map { ListNotes.Note(id: "\($0.offset + 1)", title: $0.element) }
    }
}

@MainActor
final class NoteExporter {
    private(set) var exported = 0
    let total = 3

    /// Stops between two notes, and says how far it came.
    func export(to folder: String, context: CLIContext<ExportNotes>) async -> ExportNotes.Output {
        while exported < total, !context.isCancelled {
            exported += 1
            context.report(.init(done: exported, total: total))
            await pause()
        }
        return .init(exported: exported, isComplete: exported == total)
    }

    var pause: () async -> Void = {}
}

private func register(on server: CLIServer, notes: NoteLibrary, exporter: NoteExporter) throws {
    // A service on the main actor.
    try server.handle(ExportNotes.self) { @MainActor input, context in
        await exporter.export(to: input.folder, context: context)
    }
    // An actor.
    try server.handle(ListNotes.self) { input, context in
        try await notes.list(limit: input.limit)
    }
    try server.start()
}

// MARK: - In the tool

private func listFromTheTool() async throws -> [ListNotes.Note] {
    let client = CLIClient(config)
    let notes = try await client.send(ListNotes.self, input: .init(limit: 20))
    return notes
}

private func list(_ client: CLIClient) async throws -> [String] {
    let notes = try await client.send(ListNotes.self, input: .init(limit: 2))
    return notes.map(\.title)
}

private func export(
    _ client: CLIClient, terminal: Recorder<String>, interrupts: Interrupts
) async throws -> ExportNotes.Output {
    let call = try await client.start(ExportNotes.self, input: .init(folder: "/tmp")) { progress in
        terminal.append("\(progress.done) of \(progress.total)")
    }
    // The first Ctrl-C asks the app to stop. Its answer is still worth waiting for.
    interrupts.onFirstInterrupt { call.requestCancellation() }
    return try await call.value()
}

/// Stands for the tool's own signal handling.
private final class Interrupts: Sendable {
    private let actions = Recorder<@Sendable () -> Void>()
    var isWatched: Bool { actions.count > 0 }
    func onFirstInterrupt(_ action: @escaping @Sendable () -> Void) { actions.append(action) }
    func interrupt() { actions.values.first?() }
}

// MARK: - With a protocol of your own

private func makeService<Codec: ExchangeCodec>(
    _ configuration: EndpointConfiguration, codec: Codec,
    welcome: Codec.Welcome, answer: @escaping @Sendable (Codec.Request) async -> Codec.Reply
) -> Service<Codec> {
    // First thing in `main`.
    let host = PreparedHost.prepare(configuration)
    // When the app can answer.
    let service = Service(host: host, codec: codec) {
        ExchangeHandlers<Codec>(welcome: { _ in welcome }, handle: { request, context in await answer(request) })
    }
    service.start()
    return service
}

private func call<Codec: ExchangeCodec>(
    _ configuration: EndpointConfiguration, codec: Codec, hello: Codec.Hello, request: Codec.Request
) async throws -> Codec.Reply {
    let connector = try Connector(configuration, codec: codec)
    let session = try await connector.connect(hello)
    return try await session.perform(request)
}

// MARK: - It works

@Suite("Getting started")
struct GettingStartedTests {
    private func start(_ rig: Rig, exporter: NoteExporter) async throws -> CLIServer {
        let server = rig.server()
        try register(on: server, notes: NoteLibrary(), exporter: exporter)
        try await rig.start(server)
        return server
    }

    @Test func aToolReadsFromItsApp() async throws {
        let rig = try Rig()
        let server = try await start(rig, exporter: await NoteExporter())
        defer { server.stop() }
        #expect(try await list(rig.client()) == ["Water the plants", "Return the library book"])
    }

    @Test func anErrorArrivesAsTheAppPutIt() async throws {
        let rig = try Rig()
        let server = try await start(rig, exporter: await NoteExporter())
        defer { server.stop() }
        let error = await #expect(throws: CLIError.self) {
            try await rig.client().send(ListNotes.self, input: .init(limit: 0))
        }
        #expect(error.map(Verdict.init) == Verdict(.remote, "invalid-limit", .ended))
        #expect(error?.message == "The limit must be at least 1.")
        #expect(error?.recovery == "Leave it out to see all notes.")
        // Also for code that only knows it as some error.
        let plain = error.map { $0 as NSError }
        #expect(plain?.localizedDescription == error?.message)
        #expect(plain?.localizedRecoverySuggestion == error?.recovery)
    }

    @Test func aLongCommandReportsAndFinishes() async throws {
        let rig = try Rig()
        let server = try await start(rig, exporter: await NoteExporter())
        defer { server.stop() }
        let terminal = Recorder<String>()
        let output = try await export(rig.client(), terminal: terminal, interrupts: Interrupts())
        #expect(output.isComplete)
        #expect(terminal.values.last == "3 of 3")
    }

    @Test func anInterruptedCommandSaysHowFarItCame() async throws {
        let rig = try Rig()
        let interrupts = Interrupts()
        let exporter = await NoteExporter()
        await MainActor.run {
            exporter.pause = {
                _ = try? await eventually { interrupts.isWatched }
                interrupts.interrupt()
                await untilCancelled()
            }
        }
        let server = try await start(rig, exporter: exporter)
        defer { server.stop() }
        let output = try await export(rig.client(), terminal: Recorder(), interrupts: interrupts)
        #expect(output.exported == 1)
        #expect(!output.isComplete)
    }

    @Test func aProtocolOfItsOwnNeedsTheSameSignature() async {
        let configuration = EndpointConfiguration(
            appIdentifier: "com.example.Notes", cliIdentifier: "com.example.Notes.CLI",
            groupSuffix: "Notes", directoryName: "CLI", protocolMajor: Note.testMajor
        )
        let service = makeService(configuration, codec: TestCodec(), welcome: .welcome) { .answer($0) }
        defer { service.stop() }
        await #expect(throws: EndpointError.toolNotInsideApp) {
            try await call(configuration, codec: TestCodec(), hello: .hello, request: .ask())
        }
    }

    /// A test run is neither the app nor inside of it. Nothing on the disk is touched.
    @Test func withoutASignatureBothSidesSayWhatIsMissing() async throws {
        let prepared = CLILaunch.prepare(config)
        let server = CLIServer(prepared)
        #expect(prepared.mode == .interactive)
        #expect(prepared.unavailabilityReason != nil)
        await #expect(throws: EndpointError.self) {
            try register(on: server, notes: NoteLibrary(), exporter: await NoteExporter())
        }
        await #expect(throws: CLIError.self) { try await listFromTheTool() }

        let client = CLIClient(config, launching: LaunchPolicy(allowsLaunching: false))
        let error = await #expect(throws: CLIError.self) { try await client.appInfo() }
        #expect(error.map(Verdict.init) == Verdict(.configuration, "tool-not-in-app", .notRun))
    }
}
