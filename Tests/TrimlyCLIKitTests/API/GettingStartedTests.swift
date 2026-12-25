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

struct AddNote: CLICommand {
    static let name = "notes.add"
    struct Input: Codable, Sendable { let title: String }
    typealias Output = ListNotes.Note
}

/// Goes with the code `title-taken`.
struct TakenTitle: Codable, Sendable { let noteID: String }

struct ShowStatus: CLICommand {
    static let name = "notes.status"
    static let isAnsweredWhileDisabled = true
    struct Input: Codable, Sendable {}
    struct Output: Codable, Sendable { let isOn: Bool, noteCount: Int }
}

// MARK: - In the app

actor NoteLibrary {
    private var titles = ["Water the plants", "Return the library book", "Call home"]
    private var added: [UUID: ListNotes.Note] = [:]
    var count: Int { titles.count }

    func add(title: String, requestID: UUID) throws -> ListNotes.Note {
        // Asked again, because the tool did not hear the answer.
        if let note = added[requestID] { return note }
        if let index = titles.firstIndex(of: title) {
            throw CLICommandError(
                code: "title-taken", message: "There is a note with this title.",
                details: TakenTitle(noteID: "\(index + 1)")
            )
        }
        titles.append(title)
        let note = ListNotes.Note(id: "\(titles.count)", title: title)
        added[requestID] = note
        return note
    }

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

/// Exports that go on without a tool. One that was interrupted by a crash is marked as such.
actor ExportJournal {
    private(set) var isReady = false
    func closeUnfinishedEntries() { isReady = true }
}

private func startPrepared(_ server: CLIServer, journal: ExportJournal) throws {
    try server.start(preparing: {
        // Until now another copy of the app may have been writing to it.
        await journal.closeUnfinishedEntries()
    })
}

/// The export belongs to the app. It ends when somebody asks it to, not when a tool goes away.
private func follow(
    _ export: Task<ExportNotes.Output, Never>, context: CLIContext<ExportNotes>
) async -> ExportNotes.Output {
    await withTaskCancellationHandler {
        // Waits for the end also when this task is cancelled.
        await export.value
    } onCancel: {
        if context.isToolWaiting { export.cancel() }
    }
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

private func add(_ client: CLIClient, title: String) async throws(CLIError) -> ListNotes.Note {
    let requestID = UUID()
    do {
        return try await client.send(AddNote.self, input: .init(title: title), requestID: requestID)
    } catch where error.outcome == .unknown {
        // The app knows this id if it did the work.
        return try await client.send(AddNote.self, input: .init(title: title), requestID: requestID)
    }
}

/// The tool's own words.
private func explanation(of error: CLIError) -> String {
    switch error.code {
    case "title-taken":
        if let taken = error.details(as: TakenTitle.self) { return "Note \(taken.noteID) has this title." }
    case "app-version-mismatch":
        let tool = CLIVersion.ofRunningTool()?.description ?? "unknown"
        let app = error.app?.version?.description ?? "unknown"
        return "This tool is \(tool), the running app is \(app). Quit the app and try again."
    case "different-app-copy":
        if case .differentAppInstance(let path)? = error.underlyingError as? TransportError {
            return "Quit the copy of the app at \(path) and try again."
        }
    default: break
    }
    return error.message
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

    @Test func whatWasAddedIsNotAddedTwice() async throws {
        let rig = try Rig()
        let server = rig.server()
        let notes = NoteLibrary()
        try server.handle(AddNote.self) { input, context in
            try await notes.add(title: input.title, requestID: context.requestID)
        }
        try await rig.start(server)
        defer { server.stop() }
        let client = rig.client()
        #expect(try await add(client, title: "Buy milk").id == "4")
        let id = UUID()
        for _ in 1...2 {
            #expect(try await client.send(AddNote.self, input: .init(title: "Buy bread"), requestID: id).id == "5")
        }
        #expect(await notes.count == 5)

        let error = await #expect(throws: CLIError.self) { try await add(client, title: "Buy milk") }
        #expect(error.map(explanation) == "Note 4 has this title.")
    }

    @Test func theToolFindsItsOwnWords() async throws {
        let rig = try Rig()
        let server = rig.server(version: CLIVersion(version: "1.2", build: "41"))
        try await rig.start(server)
        let old = await #expect(throws: CLIError.self) { try await list(rig.client()) }
        #expect(old.map(explanation)?.contains("the running app is 1.2 (41)") == true)
        server.stop()

        let copy = CLIError(TransportError.differentAppInstance("/Elsewhere/Notes.app"), isRequestSent: false)
        #expect(explanation(of: copy).contains("/Elsewhere/Notes.app"))
    }

    @Test func theStatusIsThereWhenTheServiceIsOff() async throws {
        let rig = try Rig()
        let server = rig.server()
        let notes = NoteLibrary()
        try server.handle(ShowStatus.self) { [weak server] _, _ in
            await ShowStatus.Output(isOn: server?.isEnabled ?? false, noteCount: notes.count)
        }
        let journal = ExportJournal()
        try startPrepared(server, journal: journal)
        defer { server.stop() }
        #expect(try await eventually { rig.isServing })
        #expect(await journal.isReady)
        server.isEnabled = false
        let status = try await rig.client().send(ShowStatus.self, input: .init())
        #expect(!status.isOn)
        #expect(status.noteCount == 3)
    }

    @Test func anExportOfTheAppOutlivesItsTool() async throws {
        let rig = try Rig()
        let server = rig.server()
        let exports = Recorder<Task<ExportNotes.Output, Never>>()
        try server.handle(ExportNotes.self) { _, context in
            let export = Task {
                await untilCancelled()
                return ExportNotes.Output(exported: 1, isComplete: false)
            }
            exports.append(export)
            return await follow(export, context: context)
        }
        try await rig.start(server)
        defer { server.stop() }

        let left = try await rig.client().start(ExportNotes.self, input: .init(folder: "/tmp"))
        #expect(try await eventually { exports.count == 1 })
        let waiting = Task { try? await left.value() }
        waiting.cancel()
        _ = await waiting.value
        #expect(try await eventually {
            rig.events.values.contains { if case .service(.connectionEnded(.handler, _)) = $0 { true } else { false } }
        })
        // It still runs, and the app counts as needed.
        #expect(exports.values.first?.isCancelled == false)
        #expect(server.activity.openConnections == 1)
        exports.values.first?.cancel()

        let asked = try await rig.client().start(ExportNotes.self, input: .init(folder: "/tmp"))
        #expect(try await eventually { exports.count == 2 })
        asked.requestCancellation()
        #expect(try await asked.value().exported == 1)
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
