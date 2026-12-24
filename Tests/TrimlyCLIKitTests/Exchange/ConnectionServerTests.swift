//
//  ConnectionServerTests.swift
//  TrimlyCLIKitTests
//
//  The app's end from accept to close, over socketpairs and a real socket.
//

import Darwin
import Foundation
import Testing
@testable import TrimlyCLIKit

@Suite("Connection server")
struct ConnectionServerTests {
    private typealias Server = ConnectionServer<TestCodec>

    private func server(
        _ codec: TestCodec = TestCodec(),
        quickWelcome: @escaping @Sendable (Note) -> Note? = { _ in .welcome },
        welcome: @escaping @Sendable (Note) async -> Note = { _ in .welcome },
        timeouts: ServerTimeouts = ServerTimeouts(hello: patience, request: patience, stalledWrite: patience),
        check: PeerCheck = .anyone,
        events: Recorder<ServerEvent> = Recorder(),
        handle: @escaping @Sendable (Note, RequestContext<String>) async -> Note = { request, _ in .answer(request) }
    ) -> Server {
        Server(
            codec: codec, protocolMajor: Note.testMajor,
            handlers: ExchangeHandlers(quickWelcome: quickWelcome, welcome: welcome, handle: handle),
            timeouts: timeouts, check: check, onEvent: { events.append($0) }
        )
    }

    /// A tool's end of a connection that `server` has just accepted.
    private func connect(to server: Server) throws -> FramedConnection {
        let (app, tool) = try rawPair()
        server.accept(app)
        return FramedConnection(descriptor: tool)
    }

    /// Through the handshake, as a tool does it.
    private func greet(_ server: Server) async throws -> FramedConnection {
        let tool = try connect(to: server)
        try await tool.send(.hello)
        #expect(try await tool.note() == .welcome)
        return tool
    }

    private func open(_ path: String) async throws -> ClientSession<TestCodec> {
        let opening = try await ClientSession.open(
            codec: TestCodec(), hello: .hello, appPath: Note.testApp, protocolMajor: Note.testMajor,
            welcomeTimeout: patience
        ) {
            try await VerifiedConnection.connect(toSocketAt: path, check: .anyone)
        }
        guard case .ready(let session) = opening else { throw Trouble(text: "not ready") }
        return session
    }

    // MARK: Whole exchanges

    @Test func aToolAndAnAppExchangeOneRequest() async throws {
        let path = try temporarySocketPath()
        let server = server(events: Recorder()) { request, context in
            context.report("half")
            try? await Task.sleep(for: .milliseconds(50))
            return .answer(request, "all of it")
        }
        try server.start(socketPath: path)
        defer { server.stop() }

        let request = Note.ask()
        let progress = Recorder<String>()
        let reply = try await open(path).perform(request, replyTimeout: patience) { progress.append($0) }
        #expect(reply == .answer(request, "all of it"))
        #expect(progress.values == ["half"])
        #expect(try await eventually { server.activity.openConnections == 0 })
    }

    @Test func stoppingRemovesTheSocketAndLetsRunningRequestsFinish() async throws {
        let path = try temporarySocketPath()
        let isRunning = Gate()
        let finish = Gate()
        let server = server(events: Recorder()) { request, _ in
            isRunning.open()
            await finish.wait()
            return .answer(request)
        }
        try server.start(socketPath: path)
        let session = try await open(path)
        async let reply = session.perform(.ask(), replyTimeout: patience)
        await isRunning.wait()

        server.stop()
        server.stop()
        #expect(access(path, F_OK) != 0)
        await #expect(throws: TransportError.endpointMissing) { _ = try await open(path) }
        #expect(throws: CancellationError.self) { try server.start(socketPath: path) }
        #expect(access(path, F_OK) != 0)

        finish.open()
        #expect(try await reply.text == "done")
    }

    @Test func anAppThatIsNotVerifiedGetsNothing() async throws {
        let path = try temporarySocketPath()
        let codec = TestCodec()
        let server = server(codec)
        try server.start(socketPath: path)
        defer { server.stop() }
        await #expect(throws: TransportError.peerRejected("test")) {
            _ = try await VerifiedConnection.connect(toSocketAt: path, check: .nobody)
        }
        // The next one is served, and its hello is the first thing that arrives.
        try await open(path).close()
        #expect(codec.decoded.count == 1)
    }

    // MARK: Peers

    /// Expects that the peer was turned away and that no request of it was read.
    private func expectTurnedAway(
        _ codec: TestCodec, _ events: Recorder<ServerEvent>, _ handled: Recorder<Note>, server: Server,
        decoded: [Note]
    ) async throws {
        #expect(try await eventually { server.activity.openConnections == 0 })
        #expect(try codec.decoded.values.map { try JSONDecoder().decode(Note.self, from: $0) } == decoded)
        #expect(handled.count == 0)
        guard events.count == 1, case .peerRejected? = events.values.first else {
            Issue.record("unexpected events: \(events.values)")
            return
        }
    }

    @Test func anUnverifiedPeerNeverReachesTheCodec() async throws {
        let (codec, events, handled) = (TestCodec(), Recorder<ServerEvent>(), Recorder<Note>())
        let server = server(codec, check: .nobody, events: events) { request, _ in
            handled.append(request)
            return .answer(request)
        }
        let (app, toolEnd) = try rawPair()
        let tool = FramedConnection(descriptor: toolEnd)
        // Everything is there before the check begins.
        try await tool.send(.hello)
        try await tool.send(.ask())
        server.accept(app)
        #expect(try await tool.notesUntilClosed() == [.trouble("stranger")])
        try await expectTurnedAway(codec, events, handled, server: server, decoded: [])
    }

    /// The tool waits for the welcome, so this one was written by somebody else.
    @Test func aRequestThatCameBeforeTheWelcomeIsRefused() async throws {
        // Padded, the hello alone fills more than one read.
        var padded = Note.hello
        padded.text = String(repeating: "x", count: 100_000)
        for hello in [Note.hello, padded] {
            let (codec, events, handled) = (TestCodec(), Recorder<ServerEvent>(), Recorder<Note>())
            let hasSent = Gate()
            let server = server(
                codec, quickWelcome: { _ in nil },
                welcome: { _ in await hasSent.wait(); return .welcome }, events: events
            ) { request, _ in
                handled.append(request)
                return .answer(request)
            }
            let tool = try connect(to: server)
            try await tool.send(hello)
            try await tool.send(.ask())
            hasSent.open()
            #expect(try await tool.notesUntilClosed() == [.trouble("stranger")])
            try await expectTurnedAway(codec, events, handled, server: server, decoded: [hello])
        }
    }

    @Test func aRequestFromAnotherProcessIsRefusedUnread() async throws {
        let (codec, events, handled) = (TestCodec(), Recorder<ServerEvent>(), Recorder<Note>())
        let server = server(codec, events: events) { request, _ in
            handled.append(request)
            return .answer(request)
        }
        let (app, toolEnd) = try rawPair()
        server.accept(app)
        try writeFrame(.hello, to: toolEnd)
        #expect(try await readNote(from: toolEnd) == .welcome)
        let other = try writeFromAnotherProcess(.ask(), to: toolEnd)
        defer { other.finish() }
        // Not before the server has looked: reading makes us the last user again.
        try await expectTurnedAway(codec, events, handled, server: server, decoded: [.hello])
        #expect(try await FramedConnection(descriptor: toolEnd).notesUntilClosed() == [.trouble("stranger")])
    }

    /// The checks an app and a tool get by default ask for a signature, which this
    /// process does not have.
    @Test func bothEndsAskForASignatureByDefault() async throws {
        let path = try temporarySocketPath()
        let endpoint = ResolvedEndpoint(
            appURL: URL(filePath: Note.testApp), appPath: Note.testApp, configuration: .notes(),
            team: "ABCDE12345", groupIdentifier: "ABCDE12345.Notes",
            directory: URL(filePath: "/Nowhere"), socketPath: path
        )
        let codec = TestCodec()
        let server = Server(
            codec: codec,
            handlers: ExchangeHandlers(welcome: { _ in .welcome }, handle: { request, _ in .answer(request) }),
            endpoint: endpoint
        )
        try server.start(socketPath: endpoint.socketPath)
        defer { server.stop() }

        let error = await #expect(throws: TransportError.self) {
            _ = try await ClientSession.open(codec: TestCodec(), hello: .hello, endpoint: endpoint)
        }
        guard case .peerRejected? = error else {
            Issue.record("unexpected error: \(String(describing: error))")
            return
        }

        let tool = FramedConnection(descriptor: try UnixSocket.connect(path: path))
        #expect(try await tool.notesUntilClosed() == [.trouble("stranger")])
        #expect(codec.decoded.count == 0)
    }

    // MARK: Handshake

    @Test func aBlockedMainThreadDoesNotDelayAQuickWelcome() async throws {
        let isBlocked = Recorder<Void>()
        let release = DispatchSemaphore(value: 0)
        let wasReleased = Recorder<Bool>()
        DispatchQueue.main.async {
            isBlocked.append(())
            wasReleased.append(release.wait(timeout: .now() + 60) == .success)
        }
        #expect(try await eventually { isBlocked.count == 1 })
        let server = server(welcome: { @MainActor _ in .trouble("asked the main actor") })
        let tool = try await greet(server)
        #expect(wasReleased.count == 0, "the main thread was blocked all the time")
        release.signal()
        tool.close()
    }

    @Test func withoutAQuickWelcomeTheAppIsAsked() async throws {
        let server = server(quickWelcome: { _ in nil }, welcome: { @MainActor _ in .welcome })
        try await greet(server).close()
    }

    @Test func messagesThatCannotBeReadAreRefusedWithoutARequestID() async throws {
        let deep = Data((String(repeating: "[", count: 40) + String(repeating: "]", count: 40)).utf8)
        let utf16 = try #require("{}".data(using: .utf16))
        var foreign = Note.hello
        foreign.level = 9
        let hellos: [(Data, String)] = [
            (try JSONEncoder().encode(Note(kind: "what")), "hello: Trouble(text: \"not hi\")"),
            (deep, "hello: nestedTooDeep(limit: 32)"),
            (utf16, "hello: unreadableMessage"),
            (try JSONEncoder().encode(foreign), "you speak 9"),
        ]
        for (payload, text) in hellos {
            let tool = try connect(to: server())
            try await tool.send(payload)
            #expect(try await tool.notesUntilClosed() == [.trouble(text)])
        }

        let requests: [(Data, String)] = [
            (try JSONEncoder().encode(Note.hello), "request: Trouble(text: \"not ask\")"),
            (deep, "request: nestedTooDeep(limit: 32)"),
            (utf16, "request: unreadableMessage"),
        ]
        for (payload, text) in requests {
            let tool = try await greet(server())
            try await tool.send(payload)
            #expect(try await tool.notesUntilClosed() == [.trouble(text)])
        }
    }

    @Test func aSilentToolIsDroppedAtEachStep() async throws {
        let noHello = ServerTimeouts(hello: .milliseconds(50), request: patience, stalledWrite: patience)
        #expect(try await connect(to: server(timeouts: noHello)).notesUntilClosed() == [])
        let noRequest = ServerTimeouts(hello: patience, request: .milliseconds(50), stalledWrite: patience)
        #expect(try await greet(server(timeouts: noRequest)).notesUntilClosed() == [])
    }

    // MARK: Admission

    @Test func oneConnectionTooManyIsRefusedAndFreed() async throws {
        let finish = Gate()
        let running = Recorder<Void>()
        let server = server(events: Recorder()) { request, _ in
            running.append(())
            await finish.wait()
            return .answer(request)
        }
        var tools: [FramedConnection] = []
        for _ in 0..<Limits.maximumConnections {
            let tool = try await greet(server)
            try await tool.send(.ask())
            tools.append(tool)
        }
        #expect(try await eventually { running.count == Limits.maximumConnections })
        #expect(server.activity.openConnections == Limits.maximumConnections)

        // Many of them, and most do not even listen.
        var sockets: Set<UInt64> = []
        for index in 0..<100 {
            let (app, toolEnd) = try rawPair()
            sockets.insert(try #require(kernelSocket(behind: app)))
            server.accept(app)
            let tool = FramedConnection(descriptor: toolEnd)
            if index.isMultiple(of: 10) {
                #expect(try await tool.notesUntilClosed() == [.trouble("full")])
            }
            tool.close()
        }
        #expect(try await eventually { stillOpen(sockets) == 0 })
        #expect(server.activity.openConnections == Limits.maximumConnections)

        finish.open()
        for tool in tools { #expect(try await tool.notesUntilClosed().map(\.text) == ["done"]) }
        #expect(try await eventually { server.activity.openConnections == 0 })
        try await greet(server).close()
    }

    @Test func aConnectionCountsUntilItsHandlerHasReturned() async throws {
        let finish = Gate()
        let wasCancelled = Gate()
        let server = server(events: Recorder()) { request, _ in
            await untilCancelled()
            wasCancelled.open()
            await finish.wait()
            return .answer(request)
        }
        let before = server.activity.lastChange
        let tool = try await greet(server)
        let request = Note.ask()
        try await tool.send(request)
        #expect(try await eventually { server.activity.openConnections == 1 })
        // Away only once the request was taken: before, it would not be handled.
        try await tool.send(.stop(.ask()))
        await wasCancelled.wait()
        #expect(server.activity.openConnections == 1)
        let whileOpen = server.activity.lastChange
        #expect(whileOpen >= before)
        finish.open()
        #expect(try await eventually { server.activity.openConnections == 0 })
        #expect(server.activity.lastChange > whileOpen)
    }

    // MARK: Resources

    @Test func connectionsLeaveNoDescriptorBehindHoweverTheyEnd() async throws {
        weak var weakServer: Server?
        var sockets: Set<UInt64> = []
        do {
            let server = server()
            weakServer = server
            for index in 0..<120 {
                let (app, toolEnd) = try rawPair()
                sockets.insert(try #require(kernelSocket(behind: app)))
                server.accept(app)
                let tool = FramedConnection(descriptor: toolEnd)
                switch index % 4 {
                case 0: break
                case 1: try? await tool.send(.hello)
                case 2: try? await tool.send(Data("nonsense".utf8))
                default:
                    try await tool.send(.hello)
                    _ = try await tool.note()
                    try await tool.send(.ask())
                    _ = try await tool.notesUntilClosed()
                }
                tool.close()
            }
            #expect(try await eventually { server.activity.openConnections == 0 })
        }
        #expect(try await eventually { stillOpen(sockets) == 0 })
        #expect(try await eventually { weakServer == nil })
    }

    @Test func aServerThatIsLetGoStopsListening() async throws {
        let path = try temporarySocketPath()
        defer { unlink(path) }
        do {
            let server = server()
            try server.start(socketPath: path)
            _ = try await open(path)
        }
        #expect(try await eventually {
            do {
                Darwin.close(try UnixSocket.connect(path: path))
                return false
            } catch {
                return error as? TransportError == .endpointMissing
            }
        })
    }
}
