//
//  CLIClientTests.swift
//  TrimlyCLIKitTests
//
//  What a tool learns when its app is missing, is another one, or stops talking.
//

import Dispatch
import Foundation
import Testing
@testable import TrimlyCLIKit

@Suite("Client")
struct CLIClientTests {
    private let rig: Rig

    init() throws { rig = try Rig() }

    private func echo(_ client: CLIClient, _ input: String = "x") async -> Verdict? {
        await verdict { () async throws(CLIError) in try await client.send(Echo.self, input: input) }
    }

    private func echoServer(version: CLIVersion? = .test, ran: Recorder<String> = Recorder()) throws -> CLIServer {
        let server = rig.server(version: version)
        try server.handle(Echo.self) { input, _ in
            ran.append(input)
            return input
        }
        return server
    }

    // MARK: Launching

    @Test func anAppThatDoesNotRunIsOnlyStartedWhenAllowed() async throws {
        #expect(await echo(rig.client()) == Verdict(.launch, "app-not-running", .notRun))

        let server = try echoServer()
        defer { server.stop() }
        let actions = FakeLaunchActions { _ in try server.start() }
        let stages = Recorder<LaunchStage>()
        let client = rig.client(launching: LaunchPolicy(startupTimeout: patience), actions: actions) { stages.append($0) }
        #expect(try await client.send(Echo.self, input: "hello") == "hello")
        #expect(actions.opened.count == 1)
        #expect(stages.values == [.launching])
    }

    @Test func aStartIsGivenUpInTime() async throws {
        let client = rig.client(launching: LaunchPolicy(startupTimeout: .milliseconds(50)))
        #expect(await echo(client) == Verdict(.launch, "app-start-timeout", .notRun))
    }

    /// An input that cannot be sent is no reason to start an app.
    @Test func theInputIsCheckedFirst() async throws {
        let actions = FakeLaunchActions()
        let client = rig.client(launching: LaunchPolicy(startupTimeout: patience), actions: actions)
        let large = String(repeating: "x", count: Limits.maximumPayload)
        #expect(await echo(client, large) == Verdict(.protocol, "input-too-large", .notRun))

        struct Measure: CLICommand {
            static let name = "test.measure"
            typealias Input = Double
            typealias Output = String
        }
        let number = await verdict { () async throws(CLIError) in try await client.send(Measure.self, input: .nan) }
        #expect(number == Verdict(.protocol, "unsendable-input", .notRun))
        #expect(actions.opened.isEmpty)
    }

    // MARK: Which app

    @Test func onlyTheSameBuildIsAcceptedUnlessToldOtherwise() async throws {
        let ran = Recorder<String>()
        let server = try echoServer(version: CLIVersion(version: "1.2", build: "41"), ran: ran)
        try await rig.start(server)
        defer { server.stop() }

        let error = await #expect(throws: CLIError.self) { try await rig.client().send(Echo.self, input: "") }
        #expect(error.map(Verdict.init) == Verdict(.identity, "app-version-mismatch", .notRun))
        #expect(error?.message.contains("1.2 (41)") == true)
        #expect(error?.message.contains("1.2 (42)") == true)
        #expect(ran.count == 0)

        let tolerant = rig.client(.notes(acceptedApps: .anyBuild))
        #expect(try await tolerant.send(Echo.self, input: "x") == "x")
        #expect(try await rig.client(.notes(acceptedApps: .anyBuild), version: nil).send(Echo.self, input: "y") == "y")
        // Saying what is wrong must work when something is.
        #expect(try await rig.client().appInfo().version?.build == "41")
    }

    @Test func anUnknownVersionIsNotTheSame() async throws {
        #expect(await echo(rig.client(version: nil)) == Verdict(.configuration, "missing-tool-version", .notRun))
        let server = try echoServer(version: nil)
        try await rig.start(server)
        defer { server.stop() }
        #expect(await echo(rig.client()) == Verdict(.identity, "app-version-mismatch", .notRun))
    }

    @Test func theAppSaysWhatItIs() async throws {
        let server = try echoServer()
        try server.handle(Work.self) { _, _ in "" }
        try await rig.start(server)
        defer { server.stop() }
        let info = try await rig.client().appInfo()
        #expect(info.path == LaunchFixture.app)
        #expect(info.version == .test)
        #expect(info.commands == ["test.echo", "test.work"])
        #expect(info.isEnabled)
    }

    @Test(arguments: [
        (FakeApp.handshake(path: "/Elsewhere/Notes.app"), Verdict(.identity, "different-app-copy", .notRun)),
        (FakeApp.handshake(state: "starting"), Verdict(.launch, "app-still-starting", .notRun)),
        (FakeApp.handshake(state: "pondering"), Verdict(.protocol, "unknown-app-state", .notRun)),
    ])
    func aWelcomeThatIsNone(_ handshake: AppHandshake, _ expected: Verdict) async throws {
        let app = try FakeApp(at: rig.socketPath) { _ = try await $0.requestAfterHandshake(handshake) }
        #expect(await echo(rig.client()) == expected)
        #expect(app.connections.count == 1)
    }

    // MARK: Versions of the protocol

    @Test func anotherMajorVersionIsRefusedByBothSides() async throws {
        let server = try echoServer()
        try await rig.start(server)
        let tool = try rig.rawTool()
        try await tool.send(message: ToolHandshake(protocol: ProtocolVersion(major: 2, minor: 0)))
        #expect(try await tool.message(ErrorMessage.self).error.code == "protocol-version-mismatch")
        server.stop()

        var handshake = FakeApp.handshake()
        handshake.protocol.major = 2
        let app = try FakeApp(at: rig.socketPath) { [handshake] in _ = try await $0.requestAfterHandshake(handshake) }
        #expect(await echo(rig.client()) == Verdict(.protocol, "protocol-version-mismatch", .notRun))
        #expect(app.connections.count == 1)
    }

    @Test func aNewerMinorVersionIsAcceptedByBothSides() async throws {
        let server = try echoServer()
        try await rig.start(server)
        let tool = try rig.rawTool()
        try await tool.send(message: ToolHandshake(protocol: ProtocolVersion(major: 1, minor: 9)))
        #expect(try await tool.message(AppHandshake.self).state == "ready")
        server.stop()

        var handshake = FakeApp.handshake()
        handshake.protocol.minor = 9
        let app = try FakeApp(at: rig.socketPath) { [handshake] connection in
            let request = try await connection.requestAfterHandshake(handshake)
            try await connection.send(message: ResultMessage(id: request.id, output: "new"))
        }
        #expect(try await rig.client().send(Echo.self, input: "") == "new")
        #expect(app.connections.count == 1)
    }

    @Test func anotherServiceIsRefusedByBothSides() async throws {
        let server = try echoServer()
        try await rig.start(server)
        let tool = try rig.rawTool()
        try await tool.send(message: ToolHandshake(service: "Other"))
        #expect(try await tool.message(ErrorMessage.self).error.code == "unknown-service")
        server.stop()

        var handshake = FakeApp.handshake()
        handshake.service = "Other"
        let app = try FakeApp(at: rig.socketPath) { [handshake] in _ = try await $0.requestAfterHandshake(handshake) }
        #expect(await echo(rig.client()) == Verdict(.protocol, "unknown-service", .notRun))
        #expect(app.connections.count == 1)
    }

    // MARK: Answers

    /// The app may have done what it was asked, so it is not asked again.
    @Test func aConnectionThatEndsAfterTheRequestLeavesTheOutcomeOpen() async throws {
        let app = try FakeApp(at: rig.socketPath) { _ = try await $0.requestAfterHandshake() }
        let client = rig.client(launching: LaunchPolicy(startupTimeout: patience))
        #expect(await echo(client) == Verdict(.transport, "disconnected", .unknown))
        #expect(app.connections.count == 1)
    }

    @Test func aSilentAppIsGivenUp() async throws {
        let done = Gate()
        defer { done.open() }
        let app = try FakeApp(at: rig.socketPath) {
            _ = try await $0.requestAfterHandshake()
            await done.wait()
        }
        let client = rig.client()
        let found = await verdict { () async throws(CLIError) in
            try await client.send(Echo.self, input: "", replyTimeout: .milliseconds(50))
        }
        #expect(found == Verdict(.transport, "timeout", .unknown))
        #expect(app.connections.count == 1)
    }

    /// What a newer app may answer.
    @Test(arguments: [
        ("command", true, Verdict(.remote, "brand-new", .ended)),
        ("service", true, Verdict(.protocol, "brand-new", .unknown)),
        ("service", false, Verdict(.protocol, "brand-new", .notRun)),
        ("else", true, Verdict(.protocol, "brand-new", .unknown)),
    ])
    func aCodeNobodyKnowsIsPassedOn(source: String, namesRequest: Bool, expected: Verdict) async throws {
        var body = ErrorBody(CLICommandError(code: "brand-new", message: "News.", recovery: "Update."))
        body.source = source
        let app = try FakeApp(at: rig.socketPath) { [body] connection in
            let request = try await connection.requestAfterHandshake()
            try await connection.send(message: ErrorMessage(id: namesRequest ? request.id : nil, error: body))
        }
        let error = await #expect(throws: CLIError.self) { try await rig.client().send(Echo.self, input: "") }
        #expect(error.map(Verdict.init) == expected)
        #expect(error?.message == "News.")
        #expect(error?.recovery == "Update.")
        #expect(app.connections.count == 1)
    }

    @Test func anAnswerThatMakesNoSenseLeavesTheOutcomeOpen() async throws {
        let app = try FakeApp(at: rig.socketPath) { connection in
            _ = try await connection.requestAfterHandshake()
            try await connection.send(message: ResultMessage(id: UUID(), output: "for somebody else"))
        }
        #expect(await echo(rig.client()) == Verdict(.protocol, "unexpected-message", .unknown))
        #expect(app.connections.count == 1)
    }

    // MARK: Progress

    @Test func progressTheToolCannotReadIsLeftOut() async throws {
        let app = try FakeApp(at: rig.socketPath) { connection in
            let request = try await connection.requestAfterHandshake()
            try await connection.send(message: EventMessage(id: request.id, sequence: 1, progress: 1))
            try await connection.send(message: EventMessage(id: request.id, sequence: 2, progress: "two"))
            try await connection.send(message: ResultMessage(id: request.id, output: "done"))
        }
        let reports = Recorder<String>()
        let call = try await rig.client().start(Work.self, input: .init()) { reports.append($0) }
        #expect(try await call.value() == "done")
        #expect(reports.values == ["two"])
        #expect(app.connections.count == 1)
    }

    @Test func progressArrivesInOrderAndEndsWithTheLast() async throws {
        let server = rig.server()
        try server.handle(Work.self) { _, context in
            for number in 100...300 {
                context.report("\(number)")
                await Task.yield()
            }
            return "done"
        }
        try await rig.start(server)
        defer { server.stop() }
        let reports = Recorder<String>()
        let call = try await rig.client().start(Work.self, input: .init()) { reports.append($0) }
        #expect(try await call.value() == "done")
        #expect(reports.values == reports.values.sorted())
        #expect(reports.values.last == "300")
    }

    /// Such as one that writes to a terminal somebody has stopped with Ctrl-S. Reading from the
    /// app must go on meanwhile.
    @Test func aProgressFunctionThatStandsStillGetsTheNewestReportNext() async throws {
        let begun = Gate()
        let release = DispatchSemaphore(value: 0)
        let seen = Recorder<Int>()
        let reports = ProgressReports<Int> { number in
            seen.append(number)
            if seen.count == 1 {
                begun.open()
                release.wait()
            }
        }
        func receive(_ number: Int) throws {
            let event = EventMessage(id: UUID(), sequence: number, progress: number)
            reports.receive(.message(try MessageJSON.encode(event)))
        }
        try receive(1)
        await begun.wait()
        for number in 2...100 { try receive(number) }
        release.signal()
        await reports.finish()
        #expect(seen.values == [1, 100])
    }
}
