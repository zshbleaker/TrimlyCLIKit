//
//  CommandTestSupport.swift
//  TrimlyCLIKitTests
//
//  An app and its tool in one process: the real client and the real server over a
//  real socket in a directory of the test, and a peer check that knows this process.
//

import Foundation
import Testing
@testable import TrimlyCLIKit

extension CLIConfiguration {
    static func notes(acceptedApps: CLIVersionPolicy = .sameBuild) -> CLIConfiguration {
        CLIConfiguration(
            appIdentifier: "com.example.notes", cliIdentifier: "com.example.notes.cli",
            appGroup: .teamPrefixed("Notes"), acceptedApps: acceptedApps
        )
    }
}

extension CLIVersion {
    static let test = CLIVersion(version: "1.2", build: "42")
}

struct Rig {
    let fixture: LaunchFixture
    let events = Recorder<CLIServerEvent>()

    init() throws { fixture = try LaunchFixture() }

    var socketPath: String { fixture.endpoint.socketPath }

    func host() -> PreparedHost {
        PreparedHost.prepare(CLIConfiguration.notes().endpoint, system: fixture.system, now: Date())
    }

    func server(_ host: PreparedHost? = nil, version: CLIVersion? = .test) -> CLIServer {
        CLIServer(host ?? self.host(), version: version, check: .anyone) { [events] in events.append($0) }
    }

    /// Starts `server` and waits until it accepts connections.
    func start(_ server: CLIServer) async throws {
        try server.start()
        try #require(try await eventually { isServing })
    }

    private var isServing: Bool {
        events.values.contains { if case .service(.serving) = $0 { true } else { false } }
    }

    /// The names and errors of the commands that failed without saying why to the tool.
    var failures: [(name: String, error: any Error)] {
        events.values.compactMap { event in
            if case .commandFailed(let name, _, let error) = event { (name, error) } else { nil }
        }
    }

    /// It does not start an app unless told to.
    func client(
        _ configuration: CLIConfiguration = .notes(), version: CLIVersion? = .test,
        launching: LaunchPolicy = LaunchPolicy(allowsLaunching: false), actions: FakeLaunchActions = FakeLaunchActions(),
        onLaunchStage: @escaping @Sendable (LaunchStage) -> Void = { _ in }
    ) -> CLIClient {
        CLIClient(configuration, launching: launching, environment: ClientEnvironment(
            system: fixture.system, actions: actions, check: .anyone, version: { version }
        ), onLaunchStage: onLaunchStage)
    }

    /// A tool that writes its own messages.
    func rawTool() throws -> FramedConnection {
        FramedConnection(descriptor: try UnixSocket.connect(path: socketPath))
    }
}

/// An app that writes its own messages. Every connection has the same `conversation`,
/// after which it is closed.
final class FakeApp: Sendable {
    let connections = Recorder<Void>()
    private let listener: SocketListener

    init(at path: String, conversation: @escaping @Sendable (FramedConnection) async throws -> Void) throws {
        listener = SocketListener(descriptor: try UnixSocket.bindListener(path: path)) { [connections] descriptor in
            connections.append(())
            Task {
                let connection = FramedConnection(descriptor: descriptor)
                try? await conversation(connection)
                connection.close()
            }
        }
        listener.start()
    }

    deinit { listener.cancel() }

    static func handshake(state: String = AppHandshake.State.ready, path: String = LaunchFixture.app) -> AppHandshake {
        AppHandshake(instance: UUID(), state: state, commands: [], app: Program(.test, path: path))
    }
}

extension FramedConnection {
    func send(message: some Encodable) async throws { try await send(MessageJSON.encode(message)) }

    func message<Message: Decodable>(_ type: Message.Type = Message.self) async throws -> Message {
        try MessageJSON.decode(type, from: try await receive(timeout: patience))
    }

    /// Greets the tool and takes its request.
    func requestAfterHandshake(_ handshake: AppHandshake = FakeApp.handshake()) async throws -> CommandRequest {
        _ = try await message(ToolHandshake.self)
        try await send(message: handshake)
        return try CommandRequest(received: try await receive(timeout: patience))
    }
}

/// What a call threw, reduced to what can be compared.
struct Verdict: Equatable, CustomStringConvertible {
    var stage: CLIError.Stage
    var code: String
    var outcome: CLIError.Outcome

    init(_ stage: CLIError.Stage, _ code: String, _ outcome: CLIError.Outcome) {
        (self.stage, self.code, self.outcome) = (stage, code, outcome)
    }

    init(_ error: CLIError) { self.init(error.stage, error.code, error.outcome) }

    var description: String { "\(stage) \(code) \(outcome)" }
}

/// The error of `body`, or nil and an issue when it threw none.
func verdict<Output>(
    sourceLocation: SourceLocation = #_sourceLocation, _ body: () async throws(CLIError) -> Output
) async -> Verdict? {
    do throws(CLIError) {
        let output = try await body()
        Issue.record("returned \(output)", sourceLocation: sourceLocation)
        return nil
    } catch {
        return Verdict(error)
    }
}

// MARK: - Commands

struct Echo: CLICommand {
    static let name = "test.echo"
    typealias Input = String
    typealias Output = String
}

/// A command with everything, for handlers that take a while.
struct Work: CLICommand {
    static let name = "test.work"
    struct Input: Codable, Sendable {}
    typealias Output = String
    typealias Progress = String
}
