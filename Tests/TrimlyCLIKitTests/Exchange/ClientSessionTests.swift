//
//  ClientSessionTests.swift
//  TrimlyCLIKitTests
//
//  The tool's end against a scripted app.
//

import Darwin
import Foundation
import Testing
@testable import TrimlyCLIKit

private typealias Session = ClientSession<TestCodec>

/// Opens a session on `descriptor`, the tool's end of a socket.
private func open(
    _ codec: TestCodec = TestCodec(), on descriptor: Int32, welcomeTimeout: Duration = patience
) async throws -> SessionOpening<TestCodec> {
    try await Session.open(
        codec: codec, hello: .hello, appPath: Note.testApp, protocolMajor: Note.testMajor,
        welcomeTimeout: welcomeTimeout
    ) {
        VerifiedConnection(
            connection: FramedConnection(descriptor: descriptor),
            peer: try PeerCheck.anyone.verify(descriptor), check: .anyone
        )
    }
}

/// A ready session, and the app's end of it.
private func openSession() async throws -> (Session, app: FramedConnection) {
    let (tool, appEnd) = try rawPair()
    let app = FramedConnection(descriptor: appEnd)
    try await app.send(.welcome)
    guard case .ready(let session) = try await open(on: tool) else { throw Trouble(text: "not ready") }
    #expect(try await app.note() == .hello)
    return (session, app)
}

@Suite("Client session: opening")
struct SessionOpeningTests {
    /// What `open` makes of an app that answers with `message`, and what it sent.
    private func answer(_ message: Note, _ codec: TestCodec = TestCodec()) async throws
        -> (Result<SessionOpening<TestCodec>, any Error>, sent: [Note]) {
        let (tool, appEnd) = try rawPair()
        let app = FramedConnection(descriptor: appEnd)
        try await app.send(message)
        do {
            let opening = try await open(codec, on: tool)
            if case .ready(let session) = opening { session.close() }
            return (.success(opening), try await app.notesUntilClosed())
        } catch {
            return (.failure(error), try await app.notesUntilClosed())
        }
    }

    @Test func aSessionCarriesItsWelcome() async throws {
        let (session, app) = try await openSession()
        defer { app.close() }
        #expect(session.welcome == .welcome)
    }

    @Test func anAppThatIsStartingIsNoErrorAndNoSession() async throws {
        var welcome = Note.welcome
        welcome.count = 0
        let (opening, sent) = try await answer(welcome)
        guard case .starting(welcome) = try opening.get() else {
            Issue.record("expected an app that is starting")
            return
        }
        #expect(sent == [.hello])
    }

    @Test func theCodecsObjectionReachesTheCallerUnchanged() async throws {
        var welcome = Note.welcome
        welcome.text = "/Apps/Other.app"
        let (opening, sent) = try await answer(welcome)
        #expect(throws: Trouble(text: "wrong app")) { _ = try opening.get() }
        #expect(sent == [.hello])
    }

    @Test func aWrongMajorIsRefusedEvenWhenTheCodecDoesNotObject() async throws {
        var welcome = Note.welcome
        welcome.level = 4
        let objected = try await answer(welcome).0
        #expect(throws: Trouble(text: "level 4")) { _ = try objected.get() }
        let ignored = try await answer(welcome, TestCodec(ignoresMajor: true)).0
        #expect(throws: ExchangeError.protocolMismatch(peerMajor: 4, expected: 3)) { _ = try ignored.get() }
    }

    @Test func aRefusalIsThrownAsTheProductsFailure() async throws {
        let opening = try await answer(.trouble("full")).0
        #expect(throws: Trouble(text: "full")) { _ = try opening.get() }
    }

    @Test func aMessageThatHasNoPlaceInTheHandshakeIsAnError() async throws {
        for kind in ["surprise", TestCodec.Kind.answer] {
            let opening = try await answer(Note(kind: kind)).0
            #expect(throws: ExchangeError.unexpectedMessage(type: kind, phase: .handshake)) { _ = try opening.get() }
        }
    }

    @Test func aSilentAppIsATransportTimeout() async throws {
        let (tool, app) = try rawPair()
        defer { Darwin.close(app) }
        await #expect(throws: TransportError.timeout) {
            _ = try await open(on: tool, welcomeTimeout: .milliseconds(50))
        }
    }

    @Test func aPayloadThatNestsTooDeepNeverReachesTheCodec() async throws {
        let codec = TestCodec()
        let (tool, app) = try rawPair()
        defer { Darwin.close(app) }
        let depth = Limits.maximumDepth + 1
        let deep = Data((String(repeating: "[", count: depth) + String(repeating: "]", count: depth)).utf8)
        writeRaw(try Frame.encode(deep), to: app)
        await #expect(throws: ExchangeError.nestedTooDeep(limit: Limits.maximumDepth)) { _ = try await open(codec, on: tool) }
        #expect(codec.decoded.count == 0)
    }

    // MARK: Peers

    /// The verified app has the socket, but a child of its own answers.
    @Test func aWelcomeFromAnotherProcessIsNotDecodedAndGetsNoRequest() async throws {
        let codec = TestCodec()
        let (tool, app) = try rawPair()
        let opening = Task { try await open(codec, on: tool) }
        #expect(try await eventually { FirstFrame.hasMore(on: app) })
        let other = try writeFromAnotherProcess(.welcome, to: app)
        defer { other.finish() }
        await #expect(throws: TransportError.peerRejected("peerChanged")) { _ = try await opening.value }
        #expect(codec.decoded.count == 0)
        #expect(try await FramedConnection(descriptor: app).notesUntilClosed() == [.hello])
    }

    @Test func anAppThatHungUpCanStillRefuseButNotWelcome() async throws {
        let (first, firstApp) = try rawPair()
        try writeFrame(.trouble("full"), to: firstApp)
        // Verified while it is there, gone when it is to be confirmed.
        let gone = PeerCheck(verify: PeerCheck.anyone.verify) { _, _ in throw TransportError.disconnected }
        func openGone(_ descriptor: Int32) async throws {
            _ = try await Session.open(
                codec: TestCodec(), hello: .hello, appPath: Note.testApp, protocolMajor: Note.testMajor
            ) {
                VerifiedConnection(
                    connection: FramedConnection(descriptor: descriptor),
                    peer: try gone.verify(descriptor), check: gone
                )
            }
        }
        await #expect(throws: Trouble(text: "full")) { try await openGone(first) }

        let (second, secondApp) = try rawPair()
        try writeFrame(.welcome, to: secondApp)
        await #expect(throws: TransportError.disconnected) { try await openGone(second) }
        Darwin.close(firstApp)
        Darwin.close(secondApp)
    }
}

@Suite("Client session: the request")
struct ClientSessionTests {
    @Test func aRequestGetsItsProgressInOrderAndThenItsReply() async throws {
        let (session, app) = try await openSession()
        let request = Note.ask()
        let progress = Recorder<String>()
        let before = Date()
        async let reply = session.perform(request, replyTimeout: patience) { progress.append($0) }

        let received = try await app.note()
        #expect(received.ref == request.ref)
        #expect(try #require(received.at) >= before, "stamped when it was sent")
        for text in ["one", "two", "three"] { try await app.send(.news(request, text)) }
        try await app.send(.answer(request))

        #expect(try await reply == .answer(request))
        #expect(progress.values == ["one", "two", "three"])
        #expect(try await app.notesUntilClosed() == [], "the session is over")
    }

    /// A terminal that stands still holds up `onProgress`, and with it the reading.
    @Test func progressThatPilesUpDoesNotCostTheRequest() async throws {
        let path = try temporarySocketPath()
        defer { unlink(path) }
        let (accepted, sink) = AsyncStream.makeStream(of: Int32.self)
        let listener = SocketListener(descriptor: try UnixSocket.bindListener(path: path)) { sink.yield($0) }
        defer { listener.cancel() }
        listener.start()

        async let opening = ClientSession.open(
            codec: TestCodec(), hello: .hello, appPath: Note.testApp, protocolMajor: Note.testMajor,
            welcomeTimeout: patience
        ) {
            try await VerifiedConnection.connect(toSocketAt: path, check: .anyone)
        }
        var descriptors = accepted.makeAsyncIterator()
        let app = FramedConnection(descriptor: try #require(await descriptors.next()))
        defer { app.close() }
        #expect(try await app.note() == .hello)
        try await app.send(.welcome)
        guard case .ready(let session) = try await opening else {
            Issue.record("not ready")
            return
        }

        let request = Note.ask()
        let big = String(repeating: "x", count: 900_000)
        let received = Recorder<Int>()
        async let reply = session.perform(request, replyTimeout: patience) { text in
            if received.count == 0 { Thread.sleep(forTimeInterval: 0.3) }
            received.append(text.utf8.count)
        }
        _ = try await app.note()
        for _ in 0..<5 { try await app.send(.news(request, big)) }
        try await app.send(.answer(request))
        #expect(try await reply == .answer(request))
        #expect(received.values == Array(repeating: big.utf8.count, count: 5))
    }

    @Test func aSecondRequestIsRefusedAndLeavesTheFirstAlone() async throws {
        let (session, app) = try await openSession()
        let request = Note.ask()
        async let reply = session.perform(request, replyTimeout: patience)
        _ = try await app.note()
        await #expect(throws: ExchangeError.alreadyPerformed) { try await session.perform(.ask()) }
        try await app.send(.answer(request))
        #expect(try await reply == .answer(request))
        await #expect(throws: ExchangeError.alreadyPerformed) { try await session.perform(.ask()) }
        #expect(try await app.notesUntilClosed() == [])
    }

    @Test func messagesForAnotherRequestAreErrors() async throws {
        let other = Note.ask()
        let cases: [(Note, ExchangeError)] = [
            (.news(other, "x"), .progressForAnotherRequest),
            (.answer(other), .replyToAnotherRequest),
            (.trouble("x", other), .replyToAnotherRequest),
            (Note(kind: TestCodec.Kind.answer), .replyWithoutRequestID),
            (Note(kind: "surprise"), .unexpectedMessage(type: "surprise", phase: .request)),
            (.welcome, .unexpectedMessage(type: TestCodec.Kind.welcome, phase: .request)),
        ]
        for (message, error) in cases {
            let (session, app) = try await openSession()
            let reply = Task { try await session.perform(.ask(), replyTimeout: patience) }
            _ = try await app.note()
            try await app.send(message)
            await #expect(throws: error) { try await reply.value }
            #expect(try await app.notesUntilClosed() == [])
        }
    }

    @Test func aFailureIsThrownWithOrWithoutTheRequestsID() async throws {
        for hasID in [true, false] {
            let (session, app) = try await openSession()
            let request = Note.ask()
            let reply = Task { try await session.perform(request, replyTimeout: patience) }
            _ = try await app.note()
            try await app.send(.trouble("no such thing", hasID ? request : nil))
            await #expect(throws: Trouble(text: "no such thing")) { try await reply.value }
        }
    }

    @Test func aRequestOverTheLimitIsRefusedBeforeAnythingIsSent() async throws {
        let (session, app) = try await openSession()
        let request = Note.ask(String(repeating: "x", count: Limits.maximumPayload))
        do {
            _ = try await session.perform(request)
            Issue.record("the request does not fit")
        } catch ExchangeError.requestTooLarge(let bytes, let limit) {
            #expect(bytes > Limits.maximumPayload)
            #expect(limit == Limits.maximumPayload)
        }
        #expect(try await app.notesUntilClosed() == [])
    }

    // MARK: Failing connections

    @Test func aConnectionLostAfterSendingLeavesTheOutcomeOpenAndIsNotRetried() async throws {
        let path = try temporarySocketPath()
        let accepted = Recorder<FramedConnection>()
        let listener = SocketListener(descriptor: try UnixSocket.bindListener(path: path)) {
            accepted.append(FramedConnection(descriptor: $0))
        }
        listener.start()
        defer { listener.cancel(); unlink(path) }

        let task = Task {
            let opening = try await Session.open(
                codec: TestCodec(), hello: .hello, appPath: Note.testApp, protocolMajor: Note.testMajor,
                welcomeTimeout: patience
            ) {
                try await VerifiedConnection.connect(toSocketAt: path, check: .anyone)
            }
            guard case .ready(let session) = opening else { throw Trouble(text: "not ready") }
            return try await session.perform(.ask(), replyTimeout: patience)
        }
        #expect(try await eventually { accepted.count == 1 })
        let app = try #require(accepted.values.first)
        #expect(try await app.note() == .hello)
        try await app.send(.welcome)
        #expect(try await app.note().kind == TestCodec.Kind.ask)
        app.close()
        await #expect(throws: ExchangeError.outcomeUnknown(.disconnected)) { try await task.value }
        try await Task.sleep(for: .milliseconds(100))
        #expect(accepted.count == 1)
    }

    @Test func aConnectionLostBeforeSendingIsAPlainDisconnect() async throws {
        let (session, app) = try await openSession()
        try await app.closeCompletely()
        await #expect(throws: TransportError.disconnected) { try await session.perform(.ask()) }

        let (closed, otherApp) = try await openSession()
        defer { otherApp.close() }
        closed.close()
        closed.close()
        await #expect(throws: TransportError.disconnected) { try await closed.perform(.ask()) }
    }

    @Test func aRefusalWrittenBeforeTheAppHungUpIsReportedAfterAFailedWrite() async throws {
        let (session, app) = try await openSession()
        try await app.send(.trouble("closing"))
        try await app.closeCompletely()
        await #expect(throws: Trouble(text: "closing")) { try await session.perform(.ask()) }
    }

    @Test func anAppThatStaysSilentLeavesTheOutcomeOpen() async throws {
        let (session, app) = try await openSession()
        await #expect(throws: ExchangeError.outcomeUnknown(.timeout)) {
            try await session.perform(.ask(), replyTimeout: .milliseconds(50))
        }
        #expect(try await app.notesUntilClosed().map(\.kind) == [TestCodec.Kind.ask])
    }

    @Test func cancellingTheTaskClosesTheConnection() async throws {
        let (session, app) = try await openSession()
        let task = Task { try await session.perform(.ask(), replyTimeout: patience) }
        _ = try await app.note()
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try await app.notesUntilClosed() == [])
    }

    // MARK: Cancel

    @Test func askingToCancelManyTimesSendsOneMessage() async throws {
        let (session, app) = try await openSession()
        let request = Note.ask()
        let reply = Task { try await session.perform(request, replyTimeout: patience) }
        _ = try await app.note()
        for _ in 0..<5 { session.cancel() }
        #expect(try await app.note() == .stop(request))
        for _ in 0..<5 { session.cancel() }
        try await Task.sleep(for: .milliseconds(50))
        try await app.send(.trouble("stopped", request))
        await #expect(throws: Trouble(text: "stopped")) { try await reply.value }
        #expect(try await app.notesUntilClosed() == [])
    }

    @Test func aCancelBeforeTheRequestFollowsIt() async throws {
        let (session, app) = try await openSession()
        let request = Note.ask()
        session.cancel()
        async let reply = session.perform(request, replyTimeout: patience)
        #expect(try await app.note().ref == request.ref)
        #expect(try await app.note() == .stop(request))
        try await app.send(.answer(request, "too late"))
        #expect(try await reply == .answer(request, "too late"))
    }

    @Test func aCancelWhileTheRequestIsBeingWrittenFollowsIt() async throws {
        // The app's end is a bare descriptor: nobody reads, so the write stalls.
        let (toolEnd, appEnd) = try rawPair()
        try writeFrame(.welcome, to: appEnd)
        guard case .ready(let session) = try await open(on: toolEnd) else { throw Trouble(text: "not ready") }
        #expect(try await readNote(from: appEnd) == .hello)
        let request = Note.ask(String(repeating: "x", count: 900_000))
        async let reply = session.perform(request, replyTimeout: patience)
        #expect(try await eventually { FirstFrame.hasMore(on: appEnd) })
        session.cancel()
        try await Task.sleep(for: .milliseconds(50))

        let app = FramedConnection(descriptor: appEnd)
        #expect(try await app.note().ref == request.ref)
        #expect(try await app.note() == .stop(request))
        try await app.send(.answer(request))
        #expect(try await reply == .answer(request))
    }

    @Test func aCancelThatRacesTheReplyDoesNotLoseIt() async throws {
        for _ in 0..<100 {
            let (session, app) = try await openSession()
            let request = Note.ask()
            async let reply = session.perform(request, replyTimeout: patience)
            _ = try await app.note()
            async let cancelled: Void = session.cancel()
            try await app.send(.answer(request))
            app.close()
            await cancelled
            #expect(try await reply == .answer(request))
        }
    }

    // MARK: Resources

    @Test func aSessionLeavesNothingBehind() async throws {
        let (toolEnd, appEnd) = try rawPair()
        let sockets: Set<UInt64> = [try #require(kernelSocket(behind: toolEnd))]
        weak var weakConnection: FramedConnection?
        weak var weakSession: Session?
        do {
            let connection = FramedConnection(descriptor: toolEnd)
            weakConnection = connection
            let app = FramedConnection(descriptor: appEnd)
            try await app.send(.welcome)
            let opening = try await Session.open(
                codec: TestCodec(), hello: .hello, appPath: Note.testApp, protocolMajor: Note.testMajor,
                welcomeTimeout: patience
            ) {
                VerifiedConnection(
                    connection: connection, peer: try PeerCheck.anyone.verify(toolEnd), check: .anyone
                )
            }
            guard case .ready(let session) = opening else { throw Trouble(text: "not ready") }
            weakSession = session
            let request = Note.ask()
            async let reply = session.perform(request, replyTimeout: .seconds(7 * 24 * 3600))
            _ = try await app.note()
            _ = try await app.note()
            try await app.send(.answer(request))
            _ = try await reply
            #expect(try await eventually { connection.liveReceiveTimers == 0 })
        }
        #expect(try await eventually { stillOpen(sockets) == 0 })
        #expect(try await eventually { weakSession == nil && weakConnection == nil })
    }
}
