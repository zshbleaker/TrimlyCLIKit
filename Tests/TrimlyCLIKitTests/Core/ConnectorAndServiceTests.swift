//
//  ConnectorAndServiceTests.swift
//  TrimlyCLIKitTests
//
//  The joints between launching, ownership and the exchange. The peer check is the
//  real one here, so an unsigned test run is always turned away. That a signed app
//  and its tool get through is for the process tests.
//

import Darwin
import Foundation
import Testing
@testable import TrimlyCLIKit

@Suite("Connector and service")
struct ConnectorAndServiceTests {
    private let fixture: LaunchFixture

    init() throws {
        fixture = try LaunchFixture()
    }

    private func service(
        _ host: PreparedHost,
        events: Recorder<ServerEvent> = Recorder(),
        makeHandlers: @escaping @Sendable () async throws -> Void = {}
    ) -> Service<TestCodec> {
        Service(host: host, codec: TestCodec(), onEvent: { events.append($0) }) {
            try await makeHandlers()
            return ExchangeHandlers(welcome: { _ in .welcome }, handle: { request, _ in .answer(request) })
        }
    }

    private func connector(allowsLaunching: Bool = false, _ actions: FakeLaunchActions = FakeLaunchActions()) -> Connector<TestCodec> {
        Connector(
            endpoint: fixture.endpoint, codec: TestCodec(),
            launching: LaunchPolicy(allowsLaunching: allowsLaunching), actions: actions
        )
    }

    @Test func aServiceServesUntilItIsStoppedAndThenGivesTheEndpointBack() async throws {
        let events = Recorder<ServerEvent>()
        let service = service(fixture.prepareHost(), events: events)
        service.start()
        #expect(try await eventually { events.count == 1 })
        guard case .serving(tookOver: false)? = events.values.first else {
            Issue.record("\(events.values)")
            return
        }
        #expect(fixture.hasSocketFile)
        #expect(!fixture.isOwnerLockFree)

        service.stop()
        #expect(!fixture.hasSocketFile)
        #expect(fixture.isOwnerLockFree)
    }

    /// Another copy may be using what the handlers would take up.
    @Test func handlersAreOnlyMadeWithTheEndpointInHand() async throws {
        let first = fixture.prepareHost()
        let made = Recorder<Bool>()
        let fixture = fixture
        let second = service(fixture.prepareHost()) { made.append(fixture.isOwnerLockFree) }
        second.start()
        defer { second.stop() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(made.count == 0)

        first.takeOwnerLock()?.release()
        #expect(try await eventually { made.count == 1 })
        #expect(made.values == [false])
    }

    @Test func aFailureToServeIsReported() async throws {
        let events = Recorder<ServerEvent>()
        let service = service(fixture.prepareHost(), events: events) { throw Trouble(text: "not now") }
        service.start()
        defer { service.stop() }
        #expect(try await eventually { events.count == 1 })
        guard case .cannotServe(let error)? = events.values.first else {
            Issue.record("\(events.values)")
            return
        }
        #expect(error as? Trouble == Trouble(text: "not now"))
        #expect(fixture.isOwnerLockFree)
    }

    /// This test run is not signed by the app's team, which either side notices.
    @Test func aStrangerIsTurnedAwayByBothSides() async throws {
        let events = Recorder<ServerEvent>()
        let service = service(fixture.prepareHost(), events: events)
        service.start()
        defer { service.stop() }
        #expect(try await eventually { fixture.hasSocketFile })

        let connector = connector()
        let error = await #expect(throws: TransportError.self) { try await connector.connect(.hello) }
        guard case .peerRejected? = error else {
            Issue.record("\(String(describing: error))")
            return
        }

        let stranger = FramedConnection(descriptor: try UnixSocket.connect(path: fixture.endpoint.socketPath))
        #expect(try await stranger.notesUntilClosed() == [.trouble("stranger")])
        #expect(try await eventually { service.activity.openConnections == 0 })
    }

    @Test func aToolWithoutAnAppSaysSoOrStartsIt() async throws {
        let quiet = connector()
        await #expect(throws: LaunchError.notRunning) { try await quiet.connect(.hello) }

        // Opened, and what answers then is not the app.
        let host = Recorder<Service<TestCodec>>()
        let fixture = fixture
        let make = service
        let actions = FakeLaunchActions { _ in
            let service = make(fixture.prepareHost(), Recorder()) {}
            host.append(service)
            service.start()
        }
        let stages = Recorder<LaunchStage>()
        let starting = connector(allowsLaunching: true, actions)
        let error = await #expect(throws: TransportError.self) {
            try await starting.connect(.hello) { stages.append($0) }
        }
        host.values.forEach { $0.stop() }
        #expect(actions.opened.count == 1)
        #expect(stages.values == [.launching])
        guard case .peerRejected? = error else {
            Issue.record("\(String(describing: error))")
            return
        }
        #expect(fixture.ticket == nil)
    }
}
