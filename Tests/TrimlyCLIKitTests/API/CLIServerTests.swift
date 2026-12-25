//
//  CLIServerTests.swift
//  TrimlyCLIKitTests
//
//  Registering commands, and what the app makes of a request.
//

import Foundation
import Synchronization
import Testing
@testable import TrimlyCLIKit

@Suite("Server")
struct CLIServerTests {
    private let rig: Rig

    init() throws { rig = try Rig() }

    // MARK: Registering

    private struct Unnamed: CLICommand {
        /// Set per task, so that tests in parallel do not disturb each other.
        @TaskLocal static var name = ""
        typealias Input = String
        typealias Output = String
    }

    @Test(arguments: ["a", "notes.list", "notes.list-all_2", String(repeating: "x", count: 100)])
    func aNameCanBe(_ name: String) throws {
        try Unnamed.$name.withValue(name) { try rig.server().handle(Unnamed.self) { input, _ in input } }
    }

    @Test(arguments: [
        "", ".", "notes.", ".list", "notes..list", "notes list", "notes/list", "nötes", "a\0", String(repeating: "x", count: 101),
    ])
    func aNameCannotBe(_ name: String) async {
        #expect(throws: CLIServerError.invalidCommandName(name)) {
            try Unnamed.$name.withValue(name) { try rig.server().handle(Unnamed.self) { input, _ in input } }
        }
        let client = rig.client()
        let found = await Unnamed.$name.withValue(name) {
            await verdict { () async throws(CLIError) in try await client.send(Unnamed.self, input: "") }
        }
        #expect(found == Verdict(.configuration, "invalid-command-name", .notRun))
    }

    @Test func aCommandHasOneHandler() async throws {
        let server = rig.server()
        try server.handle(Echo.self) { input, _ in "first " + input }
        #expect(throws: CLIServerError.duplicateCommand("test.echo")) {
            try server.handle(Echo.self) { input, _ in "second " + input }
        }
        try await rig.start(server)
        defer { server.stop() }
        #expect(try await rig.client().send(Echo.self, input: "x") == "first x")
    }

    @Test func nothingIsAddedAfterTheStart() async throws {
        let server = rig.server()
        try await rig.start(server)
        defer { server.stop() }
        #expect(throws: CLIServerError.alreadyStarted) { try server.handle(Echo.self) { input, _ in input } }
        #expect(try await rig.client().appInfo().commands == [])
    }

    @Test func startingAndStoppingTwiceDoesNothing() async throws {
        let server = rig.server()
        try await rig.start(server)
        try server.start()
        server.stop()
        server.stop()
        try server.start()
        #expect(!rig.fixture.hasSocketFile)
        #expect(rig.fixture.isOwnerLockFree)
    }

    // MARK: Requests

    @Test func aCommandTheAppDoesNotKnowIsRefused() async throws {
        let server = rig.server()
        try await rig.start(server)
        defer { server.stop() }
        let client = rig.client()
        let found = await verdict { () async throws(CLIError) in try await client.send(Echo.self, input: "") }
        #expect(found == Verdict(.protocol, "unknown-command", .notRun))
    }

    /// Same name, another idea of the input.
    private struct OldEcho: CLICommand {
        static let name = Echo.name
        struct Input: Codable, Sendable { let words: [String] }
        typealias Output = String
    }

    private struct NewEcho: CLICommand {
        static let name = Echo.name
        typealias Input = String
        struct Output: Codable, Sendable { let words: [String] }
    }

    @Test func aCommandThatHasChangedFailsOnTheSideThatNotices() async throws {
        let server = rig.server()
        let ran = Recorder<String>()
        try server.handle(Echo.self) { input, _ in
            ran.append(input)
            return input
        }
        try await rig.start(server)
        defer { server.stop() }
        let client = rig.client()

        let input = await verdict { () async throws(CLIError) in
            try await client.send(OldEcho.self, input: .init(words: ["secret"]))
        }
        #expect(input == Verdict(.protocol, "invalid-input", .notRun))
        #expect(ran.count == 0)
        #expect(rig.failures.first?.error is DecodingError)

        let output = await verdict { () async throws(CLIError) in try await client.send(NewEcho.self, input: "x") }
        #expect(output == Verdict(.protocol, "unreadable-output", .ended))
        #expect(ran.values == ["x"])
    }

    @Test func anErrorThatIsNotMeantForTheToolStaysInTheApp() async throws {
        struct Secret: LocalizedError { var errorDescription: String? { "/Users/someone/private" } }
        let server = rig.server()
        try server.handle(Echo.self) { _, _ in throw Secret() }
        // Nobody asked it to stop, so this is a failure like any other.
        try server.handle(Work.self) { _, _ in throw CancellationError() }
        try await rig.start(server)
        defer { server.stop() }

        let client = rig.client()
        let error = await #expect(throws: CLIError.self) { try await client.send(Echo.self, input: "") }
        #expect(error.map(Verdict.init) == Verdict(.remote, "command-failed", .ended))
        #expect(error.map { "\($0)" }?.contains("someone") == false)
        #expect(rig.failures.map(\.name) == ["test.echo"])
        #expect(rig.failures.first?.error is Secret)

        let cancelled = await verdict { () async throws(CLIError) in try await client.send(Work.self, input: .init()) }
        #expect(cancelled == Verdict(.remote, "command-failed", .ended))
    }

    private struct Measure: CLICommand {
        static let name = "test.measure"
        typealias Input = String
        typealias Output = Double
    }

    private struct Nest: CLICommand {
        static let name = "test.nest"
        typealias Input = Nested
        typealias Output = Nested
    }

    @Test func anOutputThatCannotBeSentIsAnError() async throws {
        let server = rig.server()
        try server.handle(Measure.self) { _, _ in .nan }
        try server.handle(Nest.self) { _, _ in .of(depth: Limits.maximumDepth) }
        try server.handle(Echo.self) { _, _ in String(repeating: "x", count: Limits.maximumPayload) }
        try await rig.start(server)
        defer { server.stop() }
        let client = rig.client()

        let number = await verdict { () async throws(CLIError) in try await client.send(Measure.self, input: "") }
        #expect(number == Verdict(.protocol, "unsendable-output", .ended))
        let nested = await verdict { () async throws(CLIError) in
            try await client.send(Nest.self, input: .of(depth: 1))
        }
        #expect(nested == Verdict(.protocol, "unsendable-output", .ended))
        let large = await verdict { () async throws(CLIError) in try await client.send(Echo.self, input: "") }
        #expect(large == Verdict(.protocol, "output-too-large", .ended))
    }

    // MARK: Availability

    @Test func theSwitchCountsForTheNextCommand() async throws {
        let server = rig.server()
        let begun = Gate(), finish = Gate()
        try server.handle(Work.self) { _, _ in
            begun.open()
            await finish.wait()
            return "done"
        }
        try await rig.start(server)
        defer { server.stop() }
        let client = rig.client()
        #expect(server.isEnabled)
        #expect(try await client.appInfo().isEnabled)

        let call = try await client.start(Work.self, input: .init())
        await begun.wait()
        // Greeted while the switch was on, asks when it is off.
        let late = try rig.rawTool()
        try await late.send(message: ToolHandshake())
        #expect(try await late.message(AppHandshake.self).state == "ready")

        server.isEnabled = false
        let refused = await verdict { () async throws(CLIError) in try await client.send(Work.self, input: .init()) }
        #expect(refused == Verdict(.remote, "service-disabled", .notRun))
        let request = try CommandRequest(Work.self, input: .init())
        try await late.send(request.payload)
        let answer = try await late.message(ErrorMessage.self)
        #expect(answer.id == request.id)
        #expect(answer.error.code == "service-disabled")

        let info = try await client.appInfo()
        #expect(!info.isEnabled)
        #expect(info.commands == ["test.work"])
        finish.open()
        #expect(try await call.value() == "done")

        server.isEnabled = true
        #expect(try await client.send(Work.self, input: .init()) == "done")
    }

    /// Says how things stand, whatever they are.
    private struct Status: CLICommand {
        static let name = "test.status"
        static let isAnsweredWhileDisabled = true
        typealias Input = String
        typealias Output = String
    }

    /// The same command in a tool that does not know that it is an exception.
    private struct PlainStatus: CLICommand {
        static let name = Status.name
        typealias Input = String
        typealias Output = String
    }

    /// The other way round: only the tool takes it for one.
    private struct EagerEcho: CLICommand {
        static let name = Echo.name
        static let isAnsweredWhileDisabled = true
        typealias Input = String
        typealias Output = String
    }

    @Test func aCommandCanBeAnsweredWhileTheOthersAreNot() async throws {
        #expect(!Echo.isAnsweredWhileDisabled)
        let server = rig.server()
        try server.handle(Echo.self) { input, _ in input }
        try server.handle(Status.self) { [weak server] _, _ in server?.isEnabled == true ? "on" : "off" }
        try await rig.start(server)
        defer { server.stop() }
        let client = rig.client()
        #expect(try await client.send(Status.self, input: "") == "on")

        server.isEnabled = false
        #expect(try await client.send(Status.self, input: "") == "off")
        let expected = Verdict(.remote, "service-disabled", .notRun)
        // The tool refuses by itself, or the app does.
        let plain = await verdict { () async throws(CLIError) in try await client.send(Echo.self, input: "") }
        #expect(plain == expected)
        let eager = await verdict { () async throws(CLIError) in try await client.send(EagerEcho.self, input: "") }
        #expect(eager == expected)
        let unaware = await verdict { () async throws(CLIError) in try await client.send(PlainStatus.self, input: "") }
        #expect(unaware == expected)
    }

    // MARK: Preparing

    @Test func whatIsPreparedIsThereForTheFirstCommand() async throws {
        let server = rig.server()
        let steps = Recorder<String>()
        try server.handle(Echo.self) { input, _ in
            steps.append("command")
            return input
        }
        let begun = Gate(), finish = Gate()
        let fixture = rig.fixture
        try server.start {
            #expect(!fixture.isOwnerLockFree)
            begun.open()
            await finish.wait()
            steps.append("prepared")
        }
        defer { server.stop() }
        // Neither counts any more.
        try server.start { steps.append("second start") }
        try server.start()

        await begun.wait()
        let early = await verdict { () async throws(CLIError) in try await rig.client().send(Echo.self, input: "") }
        #expect(early == Verdict(.launch, "app-not-running", .notRun))
        finish.open()
        #expect(try await eventually { rig.isServing })
        _ = try await rig.client().send(Echo.self, input: "")
        #expect(steps.values == ["prepared", "command"])
    }

    /// It may be using what this one would take up.
    @Test func nothingIsPreparedWhileAnotherCopyServes() async throws {
        let first = rig.host()
        let prepared = Recorder<Void>()
        let second = rig.server(rig.host())
        try second.start { prepared.append(()) }
        defer { second.stop() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(prepared.count == 0)
        first.takeOwnerLock()?.release()
        #expect(try await eventually { prepared.count == 1 })
    }

    /// Reported as an event, with the endpoint given back. `EndpointOwnerTests` has the retries.
    @Test func aFailureToPrepareIsAFailureToServe() async throws {
        let server = rig.server()
        try server.start { throw Trouble(text: "not now") }
        defer { server.stop() }
        #expect(try await eventually { rig.events.count == 1 })
        guard case .service(.cannotServe(let error))? = rig.events.values.first else {
            Issue.record("\(rig.events.values)")
            return
        }
        #expect(error as? Trouble == Trouble(text: "not now"))
        #expect(!rig.fixture.hasSocketFile)
        #expect(rig.fixture.isOwnerLockFree)
    }

    // MARK: Activity

    @Test func theAppCanTellWhetherItIsNeeded() async throws {
        let server = rig.server()
        let finish = Gate()
        try server.handle(Work.self) { _, _ in
            await finish.wait()
            return ""
        }
        try await rig.start(server)
        defer { server.stop() }
        let before = server.activity.lastChange
        let call = try await rig.client().start(Work.self, input: .init())
        #expect(try await eventually { server.activity.openConnections == 1 })
        #expect(server.activity.lastChange > before)
        finish.open()
        _ = try await call.value()
        #expect(try await eventually { server.activity.openConnections == 0 })
    }

    /// The library runs what it is asked to. That it was asked before is for the handler to see.
    @Test func theToolCanChooseTheIdOfItsRequest() async throws {
        let server = rig.server()
        let seen = Recorder<UUID>()
        try server.handle(Work.self) { _, context in
            seen.append(context.requestID)
            context.report("half")
            return "done"
        }
        try await rig.start(server)
        defer { server.stop() }
        let client = rig.client()
        let id = UUID()
        #expect(try await client.send(Work.self, input: .init(), requestID: id) == "done")
        let reports = Recorder<String>()
        let call = try await client.start(Work.self, input: .init(), requestID: id) { reports.append($0) }
        #expect(try await call.value() == "done")
        #expect(reports.values == ["half"])
        #expect(seen.values == [id, id])
        // Otherwise every request has one of its own.
        _ = try await client.send(Work.self, input: .init())
        _ = try await client.send(Work.self, input: .init())
        #expect(Set(seen.values).count == 3)
    }

    /// The names in events are for a log, and so is the id: the handler sees the same one.
    @Test func theHandlerAndTheLogNameTheSameRequest() async throws {
        let server = rig.server()
        let seen = Recorder<UUID>()
        try server.handle(Echo.self) { input, context in
            seen.append(context.requestID)
            return input
        }
        try await rig.start(server)
        defer { server.stop() }
        _ = try await rig.client().send(Echo.self, input: "")
        #expect(try await eventually {
            rig.events.values.contains {
                if case .service(.replySent(let id, false)) = $0 { [id] == seen.values } else { false }
            }
        })
    }
}
