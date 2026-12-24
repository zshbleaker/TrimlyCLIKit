//
//  RequestStreamTests.swift
//  TrimlyCLIKitTests
//
//  One running request over a socketpair: a tool that reads slowly must not lose
//  the work it started, and there is at most one reply, which is the last message.
//

import Darwin
import Foundation
import Testing
@testable import TrimlyCLIKit

@Suite("Request stream")
struct RequestStreamTests {
    private func stream(
        on connection: FramedConnection,
        stalledWriteLimit: Duration = patience,
        events: Recorder<ServerEvent> = Recorder(),
        cancel: @escaping @Sendable (Note) async -> CancelDisposition = { _ in .cancelHandler },
        handle: @escaping @Sendable (Note, RequestContext<String>) async -> Note
    ) -> RequestStream<TestCodec> {
        RequestStream(
            codec: TestCodec(), connection: connection,
            handlers: ExchangeHandlers(welcome: { _ in .welcome }, handle: handle, cancel: cancel),
            stalledWriteLimit: stalledWriteLimit, onEvent: { events.append($0) }
        )
    }

    /// Serves `request` and closes, as the server does.
    private func serve(_ request: Note, with stream: RequestStream<TestCodec>) -> Task<Void, Never> {
        Task {
            await stream.serve(request)
            stream.connection.close()
        }
    }

    // MARK: Progress

    @Test func aToolThatStopsReadingDoesNotLoseTheWorkItStarted() async throws {
        // A bare descriptor is a stopped process (Ctrl-Z), whose kernel buffer fills.
        let (appEnd, toolEnd) = try rawPair()
        let request = Note.ask()
        let hasFilledBuffer = Gate()
        let finish = Gate()
        let wasCancelled = Recorder<Bool>()
        let serving = serve(request, with: stream(on: FramedConnection(descriptor: appEnd)) { request, context in
            for index in 0..<12 {
                context.report("\(index) " + String(repeating: "x", count: 300_000))
                try? await Task.sleep(for: .milliseconds(5))
            }
            hasFilledBuffer.open()
            await finish.wait()
            wasCancelled.append(Task.isCancelled || context.isCancelled)
            return .answer(request)
        })
        await hasFilledBuffer.wait()
        try await Task.sleep(for: .milliseconds(200))

        // It reads again, as `ClientSession` does.
        let tool = FramedConnection(descriptor: toolEnd)
        async let notes = tool.notesUntilClosed()
        finish.open()
        await serving.value
        #expect(wasCancelled.values == [false])
        let received = try await notes
        #expect(received.last == .answer(request))
        let news = received.dropLast()
        #expect(news.last?.text?.hasPrefix("11 ") == true, "the newest snapshot is never dropped")
        #expect(news.count < 12, "older ones are, while the tool does not read")
        #expect(news.compactMap(\.count) == news.compactMap(\.count).sorted())
    }

    @Test func aToolThatNeverReadsDoesNotHoldTheReplyForever() async throws {
        let (appEnd, toolEnd) = try rawPair()
        let events = Recorder<ServerEvent>()
        let stream = stream(
            on: FramedConnection(descriptor: appEnd), stalledWriteLimit: .milliseconds(100), events: events
        ) { request, context in
            for _ in 0..<4 {
                context.report(String(repeating: "x", count: 300_000))
                try? await Task.sleep(for: .milliseconds(5))
            }
            return .answer(request)
        }
        await serve(.ask(), with: stream).value
        guard events.count == 1, case .replyNotSent? = events.values.last else {
            Issue.record("the connection was not dropped: \(events.values)")
            return
        }
        let notes = try await FramedConnection(descriptor: toolEnd).notesUntilClosed()
        #expect(!notes.contains { $0.kind == TestCodec.Kind.answer })
    }

    @Test func progressOverTheLimitIsSkipped() async throws {
        let (app, tool) = try connectedPair()
        let hasSentFirst = Gate()
        let serving = serve(.ask(), with: stream(on: app) { request, context in
            context.report("first")
            await hasSentFirst.wait()
            context.report(String(repeating: "x", count: Limits.maximumPayload))
            try? await Task.sleep(for: .milliseconds(100))
            context.report("last")
            return .answer(request)
        })
        #expect(try await tool.note().text == "first")
        hasSentFirst.open()
        #expect(try await tool.notesUntilClosed().map(\.text) == ["last", "done"])
        await serving.value
    }

    @Test func progressReportedAfterTheHandlerReturnedIsNotSent() async throws {
        let (app, tool) = try connectedPair()
        let contexts = Recorder<RequestContext<String>>()
        let serving = serve(.ask(), with: stream(on: app) { request, context in
            contexts.append(context)
            return .answer(request)
        })
        #expect(try await tool.note().kind == TestCodec.Kind.answer)
        contexts.values.first?.report("late")
        #expect(try await tool.notesUntilClosed() == [])
        await serving.value
    }

    // MARK: Reply

    @Test func aReplyOverTheLimitIsReplaced() async throws {
        let (app, tool) = try connectedPair()
        let events = Recorder<ServerEvent>()
        let request = Note.ask()
        await serve(request, with: stream(on: app, events: events) { request, _ in
            .answer(request, String(repeating: "x", count: Limits.maximumPayload))
        }).value
        let notes = try await tool.notesUntilClosed()
        #expect(notes.map(\.text) == ["too large"])
        #expect(notes.first?.ref == request.ref)
        #expect(try #require(notes.first?.count) > Limits.maximumPayload)
        guard case .replySent(request: request.ref, replaced: true)? = events.values.last else {
            Issue.record("unexpected events: \(events.values)")
            return
        }
    }

    // MARK: Cancel

    @Test func aCancelledHandlerStillAnswers() async throws {
        let (app, tool) = try connectedPair()
        let request = Note.ask()
        let serving = serve(request, with: stream(on: app) { request, context in
            await untilCancelled()
            return .trouble(context.isCancelled ? "stopped" : "context not cancelled", request)
        })
        try await tool.send(.stop(request))
        #expect(try await tool.notesUntilClosed() == [.trouble("stopped", request)])
        await serving.value
    }

    @Test func aCancelTheAppHandlesLeavesTheHandlerRunning() async throws {
        let (app, tool) = try connectedPair()
        let request = Note.ask()
        let finish = Gate()
        let asked = Recorder<Note>()
        let serving = serve(request, with: stream(
            on: app,
            cancel: { request in
                asked.append(request)
                if asked.count == 2 { finish.open() }
                return .handled
            }
        ) { request, context in
            await finish.wait()
            return .answer(request, Task.isCancelled || context.isCancelled ? "cancelled" : "receipt")
        })
        try await tool.send(.stop(request))
        try await tool.send(.stop(request))
        #expect(try await tool.notesUntilClosed() == [.answer(request, "receipt")])
        #expect(asked.values == [request, request])
        await serving.value
    }

    @Test func anAbandonedRequestGetsNothingMore() async throws {
        let (app, tool) = try connectedPair()
        let request = Note.ask()
        let finish = Gate()
        let serving = serve(request, with: stream(on: app, cancel: { _ in .abandon }) { request, context in
            await untilCancelled()
            context.report("nobody is there")
            await finish.wait()
            return .answer(request)
        })
        try await tool.send(.stop(request))
        #expect(try await tool.notesUntilClosed() == [], "closed without waiting for the handler")
        finish.open()
        await serving.value
    }

    enum GoingAway: CaseIterable {
        case hangsUp, cancelsAnotherRequest, sendsSomethingElse, nestsTooDeep
    }

    @Test(arguments: GoingAway.allCases)
    func aToolThatGoesAwayEndsItsRequest(_ way: GoingAway) async throws {
        let (app, tool) = try connectedPair()
        let request = Note.ask()
        let events = Recorder<ServerEvent>()
        let asked = Recorder<Void>()
        let isRunning = Gate()
        let serving = serve(request, with: stream(
            on: app, events: events, cancel: { _ in asked.append(()); return .handled }
        ) { request, _ in
            isRunning.open()
            await untilCancelled()
            return .answer(request)
        })
        await isRunning.wait()
        switch way {
        case .hangsUp: tool.close()
        case .cancelsAnotherRequest: try await tool.send(.stop(.ask()))
        case .sendsSomethingElse: try await tool.send(request)
        case .nestsTooDeep:
            let deep = String(repeating: "[", count: 40) + String(repeating: "]", count: 40)
            let ref = try #require(request.ref)
            try await tool.send(Data(#"{"kind":"stop","ref":"\#(ref)","more":\#(deep)}"#.utf8))
        }
        await serving.value
        #expect(try await tool.notesUntilClosed() == [])
        #expect(asked.count == 0)
        guard events.count == 1, case .connectionEnded(.handler, _)? = events.values.first else {
            Issue.record("unexpected events: \(events.values)")
            return
        }
    }

    @Test func aCancelTheAppIsStillDecidingAboutDoesNotHoldTheReply() async throws {
        let (app, tool) = try connectedPair()
        let request = Note.ask()
        let finish = Gate()
        let decide = Gate()
        let serving = serve(request, with: stream(
            on: app,
            cancel: { _ in
                finish.open()
                await decide.wait()
                return .abandon
            }
        ) { request, _ in
            await finish.wait()
            return .answer(request)
        })
        try await tool.send(.stop(request))
        #expect(try await tool.note() == .answer(request), "it was finished before it was abandoned")
        decide.open()
        #expect(try await tool.notesUntilClosed() == [])
        await serving.value
    }

    @Test func aCancelDecidedAfterTheHandlerReturnedDoesNotCostTheReply() async throws {
        let (appEnd, toolEnd) = try rawPair()
        let request = Note.ask()
        let isAsked = Gate()
        let decide = Gate()
        let events = Recorder<ServerEvent>()
        let serving = serve(request, with: stream(
            on: FramedConnection(descriptor: appEnd), events: events,
            cancel: { _ in
                isAsked.open()
                await decide.wait()
                return .abandon
            }
        ) { request, context in
            // Nobody reads yet, so the reply has to wait behind this.
            context.report(String(repeating: "x", count: 300_000))
            await isAsked.wait()
            return .answer(request)
        })
        try writeFrame(.stop(request), to: toolEnd)
        await isAsked.wait()
        try await Task.sleep(for: .milliseconds(100))
        decide.open()
        #expect(try await eventually { events.count == 1 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(try await FramedConnection(descriptor: toolEnd).notesUntilClosed().last == .answer(request))
        await serving.value
    }

    // MARK: Coinciding ends

    @Test func thereIsAtMostOneReplyWhenEverythingHappensAtOnce() async throws {
        for round in 0..<200 {
            let (app, tool) = try connectedPair()
            let request = Note.ask()
            let events = Recorder<ServerEvent>()
            let start = Gate()
            let hangsUp = round.isMultiple(of: 2)
            let disposition: CancelDisposition = [.handled, .cancelHandler, .abandon][round % 3]
            let serving = serve(request, with: stream(on: app, events: events, cancel: { _ in disposition }) { request, context in
                await start.wait()
                context.report("almost")
                return .answer(request)
            })
            let completes = Task { start.open() }
            let cancels = Task { try? await tool.send(.stop(request)) }
            let ends = Task { if hangsUp { tool.close() } }
            let notes = (try? await tool.notesUntilClosed()) ?? []
            await completes.value
            await cancels.value
            await ends.value
            await serving.value

            let answers = notes.filter { $0.kind == TestCodec.Kind.answer }
            #expect(answers.count <= 1)
            if let answer = answers.first { #expect(notes.last == answer) }
            if !hangsUp, disposition != .abandon { #expect(answers.count == 1) }
            let replies = events.values.count { if case .replySent = $0 { true } else { false } }
            #expect(replies <= 1)
            #expect(answers.count <= replies)
        }
    }

    // MARK: Resources

    private final class Token: Sendable {}

    @Test func aFinishedRequestLeavesNothingBehind() async throws {
        weak var token: Token?
        weak var connection: FramedConnection?
        let (appEnd, toolEnd) = try rawPair()
        let sockets: Set<UInt64> = [try #require(kernelSocket(behind: appEnd))]
        let tool = FramedConnection(descriptor: toolEnd)
        do {
            let held = Token()
            let app = FramedConnection(descriptor: appEnd)
            (token, connection) = (held, app)
            // The real limit: a deadline that lived on would hold the connection for
            // 30 seconds, and the watch for a week.
            let stream = stream(on: app, stalledWriteLimit: Limits.stalledWriteLimit) { request, context in
                context.report("\(ObjectIdentifier(held))")
                return .answer(request)
            }
            await stream.serve(.ask())
            #expect(try await eventually { app.liveReceiveTimers == 0 })
            app.close()
        }
        #expect(try await tool.notesUntilClosed().last?.kind == TestCodec.Kind.answer)
        #expect(try await eventually { token == nil && connection == nil })
        #expect(try await eventually { stillOpen(sockets) == 0 })
    }
}
