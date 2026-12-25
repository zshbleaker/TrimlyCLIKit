//
//  CancellationTests.swift
//  TrimlyCLIKitTests
//
//  Asking the app to stop, and giving up on it.
//

import Foundation
import Testing
@testable import TrimlyCLIKit

@Suite("Cancellation")
struct CancellationTests {
    private let rig: Rig

    init() throws { rig = try Rig() }

    private func serve(
        _ handler: @escaping @Sendable (CLIContext<Work>) async throws -> String
    ) async throws -> CLIServer {
        let server = rig.server()
        try server.handle(Work.self) { _, context in try await handler(context) }
        try await rig.start(server)
        return server
    }

    private func verdict(of call: CLICall<String>) async -> Verdict? {
        await verdict { () async throws(CLIError) in try await call.value() }
    }

    private func verdict(_ body: () async throws(CLIError) -> String) async -> Verdict? {
        await TrimlyCLIKitTests.verdict(body)
    }

    /// Before the request is out, or right after: it must not get lost.
    @Test func anEarlyRequestToStopReachesTheHandler() async throws {
        let server = try await serve { _ in
            await untilCancelled()
            throw CancellationError()
        }
        defer { server.stop() }
        let call = try await rig.client().start(Work.self, input: .init())
        call.requestCancellation()
        call.requestCancellation()
        #expect(await verdict(of: call) == Verdict(.cancelled, "cancelled", .ended))
        let cancels = rig.events.values.count {
            if case .service(.cancelRequested(_, .cancelHandler)) = $0 { true } else { false }
        }
        #expect(cancels == 1)
        #expect(rig.failures.isEmpty)
    }

    @Test func aHandlerCanSayHowItStopped() async throws {
        let begun = Gate()
        let server = try await serve { context in
            begun.open()
            await untilCancelled()
            #expect(context.isCancelled)
            throw CLICommandError(code: "half-done", message: "Two of three.")
        }
        defer { server.stop() }
        let call = try await rig.client().start(Work.self, input: .init())
        await begun.wait()
        call.requestCancellation()
        #expect(await verdict(of: call) == Verdict(.remote, "half-done", .ended))
    }

    /// What is done is done, and must not look as if it had been undone.
    @Test func aHandlerThatDoesNotStopStillReturnsItsOutput() async throws {
        let begun = Gate(), finish = Gate()
        let server = try await serve { _ in
            begun.open()
            await finish.wait()
            return "done anyway"
        }
        defer { server.stop() }
        let call = try await rig.client().start(Work.self, input: .init())
        await begun.wait()
        call.requestCancellation()
        #expect(try await eventually {
            rig.events.values.contains { if case .service(.cancelRequested) = $0 { true } else { false } }
        })
        finish.open()
        #expect(try await call.value() == "done anyway")
    }

    @Test func afterTheEndThereIsNothingToStop() async throws {
        let server = try await serve { _ in "done" }
        defer { server.stop() }
        let call = try await rig.client().start(Work.self, input: .init())
        #expect(try await call.value() == "done")
        call.requestCancellation()
        #expect(try await call.value() == "done")
    }

    // MARK: Giving up

    @Test func givingUpEndsTheWaitWithoutAnAnswer() async throws {
        let begun = Gate(), stopped = Gate()
        let server = try await serve { context in
            begun.open()
            await untilCancelled()
            #expect(context.isCancelled)
            stopped.open()
            return "nobody hears this"
        }
        defer { server.stop() }
        let call = try await rig.client().start(Work.self, input: .init())
        let waiting = Task { await verdict(of: call) }
        await begun.wait()
        waiting.cancel()
        let expected = Verdict(.cancelled, "cancelled", .unknown)
        #expect(await waiting.value == expected)
        #expect(await verdict(of: call) == expected)
        await stopped.wait()
        #expect(try await eventually { server.activity.openConnections == 0 })
    }

    /// The task is cancelled either way. What to do about it can depend on the reason.
    @Test func aHandlerCanTellARequestToStopFromAToolThatIsGone() async throws {
        let waiting = Recorder<Bool>()
        let begun = Recorder<Void>()
        let server = try await serve { context in
            #expect(context.isToolWaiting)
            begun.append(())
            await untilCancelled()
            waiting.append(context.isToolWaiting)
            return "stopped"
        }
        defer { server.stop() }
        let asked = try await rig.client().start(Work.self, input: .init())
        #expect(try await eventually { begun.count == 1 })
        asked.requestCancellation()
        #expect(try await asked.value() == "stopped")
        #expect(waiting.values == [true])

        let left = try await rig.client().start(Work.self, input: .init())
        #expect(try await eventually { begun.count == 2 })
        let task = Task { await verdict(of: left) }
        task.cancel()
        _ = await task.value
        #expect(try await eventually { waiting.count == 2 })
        #expect(waiting.values == [true, false])
    }

    @Test func givingUpWhileTheAppStartsRunsNothing() async throws {
        let opened = Gate()
        let client = rig.client(
            launching: LaunchPolicy(startupTimeout: patience), actions: FakeLaunchActions { _ in opened.open() }
        )
        let sending = Task {
            await verdict { () async throws(CLIError) in try await client.send(Work.self, input: .init()) }
        }
        await opened.wait()
        sending.cancel()
        #expect(await sending.value == Verdict(.cancelled, "cancelled", .notRun))
        #expect(rig.fixture.isLaunchLockFree)
        #expect(rig.fixture.ticket == nil)
    }
}
