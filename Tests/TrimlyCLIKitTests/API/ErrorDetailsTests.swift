//
//  ErrorDetailsTests.swift
//  TrimlyCLIKitTests
//
//  What an error carries besides its texts: the app's details, and which app it was.
//

import Foundation
import Testing
@testable import TrimlyCLIKit

@Suite("Error details")
struct ErrorDetailsTests {
    private let rig: Rig

    init() throws { rig = try Rig() }

    private struct Conflict: Codable, Equatable {
        var note: String
        var changed: Date
        var others: [String]?
        var preview: Data
        var revision: UInt64
    }

    private static let conflict = Conflict(
        note: "n1", changed: Date(timeIntervalSince1970: 1_798_106_400.5), others: nil, preview: Data([0, 255]),
        revision: .max
    )

    /// What the tool gets when the app throws `error`.
    private func received(_ error: CLICommandError) async throws -> CLIError {
        let server = rig.server()
        try server.handle(Echo.self) { _, _ in throw error }
        try await rig.start(server)
        defer { server.stop() }
        let received = await #expect(throws: CLIError.self) { try await rig.client().send(Echo.self, input: "") }
        return try #require(received)
    }

    @Test func detailsArriveAsTheyWereThrown() async throws {
        let error = try await received(CLICommandError(
            code: "conflict", message: "It has changed.", recovery: "Read it again.", details: Self.conflict
        ))
        #expect(Verdict(error) == Verdict(.remote, "conflict", .ended))
        #expect(error.message == "It has changed.")
        #expect(error.recovery == "Read it again.")
        #expect(error.details(as: Conflict.self) == Self.conflict)
        // A type that reads only some of it, and one that fits nothing.
        #expect(error.details(as: [String: String].self) == nil)
        struct Part: Decodable { let note: String }
        #expect(error.details(as: Part.self)?.note == "n1")
        #expect(rig.failures.isEmpty)
    }

    /// Values that have a form of their own in a message have it here too.
    @Test func detailsCanBeASingleValue() async throws {
        let date = Self.conflict.changed
        let error = try await received(CLICommandError(code: "x", message: "", details: date))
        #expect(error.details(as: Date.self) == date)
        #expect(error.details(as: String.self) == "2026-12-24T10:00:00.500Z")
    }

    @Test func anErrorWithoutDetailsHasNone() async throws {
        let error = try await received(CLICommandError(code: "x", message: ""))
        #expect(error.details(as: Conflict.self) == nil)
        #expect(CLIError(TransportError.timeout, isRequestSent: true).details(as: Conflict.self) == nil)
    }

    static let unsendable: [CLICommandError] = [
        CLICommandError(code: "x", message: "m", recovery: "r", details: String(repeating: "x", count: Limits.maximumPayload)),
        CLICommandError(code: "x", message: "m", recovery: "r", details: Nested.of(depth: Limits.maximumDepth)),
        CLICommandError(code: "x", message: "m", recovery: "r", details: Double.nan),
    ]

    /// The error is worth more than what it carries.
    /// Pass only the index so Swift Testing does not print a megabyte of details per case.
    @Test(arguments: unsendable.indices) func detailsThatCannotBeSentAreLeftOut(_ index: Int) async throws {
        let error = try await received(Self.unsendable[index])
        #expect(Verdict(error) == Verdict(.remote, "x", .ended))
        #expect(error.message == "m")
        #expect(error.recovery == "r")
        #expect(error.details(as: String.self) == nil)
        // The app's log says that something is missing.
        #expect(rig.failures.map(\.name) == ["test.echo"])
    }

    @Test func detailsCountWhenErrorsAreCompared() {
        func error(_ details: [String]) -> CLICommandError { CLICommandError(code: "x", message: "", details: details) }
        #expect(error(["a"]) == error(["a"]))
        #expect(error(["a"]) != error(["b"]))
        #expect(error(["a"]) != CLICommandError(code: "x", message: ""))
        #expect(CLICommandError(code: "x", message: "") == CLICommandError(code: "x", message: ""))
    }

    /// The library's own, for a message in the tool's words.
    @Test func anOutputThatIsTooLargeSaysHowLarge() async throws {
        let server = rig.server()
        try server.handle(Echo.self) { _, _ in String(repeating: "x", count: Limits.maximumPayload) }
        try await rig.start(server)
        defer { server.stop() }
        let error = await #expect(throws: CLIError.self) { try await rig.client().send(Echo.self, input: "") }
        struct Size: Decodable { let bytes, limit: Int }
        let size = try #require(error?.details(as: Size.self))
        #expect(size.bytes > size.limit)
        #expect(size.limit == Limits.maximumPayload)
    }

    // MARK: Which app

    @Test func anErrorNamesTheAppThatAnswered() async throws {
        let server = rig.server(version: CLIVersion(version: "1.2", build: "41"))
        try server.handle(Echo.self) { _, _ in throw CLICommandError(code: "no", message: "") }
        try await rig.start(server)
        defer { server.stop() }

        let mismatch = await #expect(throws: CLIError.self) { try await rig.client().send(Echo.self, input: "") }
        #expect(mismatch?.code == "app-version-mismatch")
        let app = try #require(mismatch?.app)
        #expect(app.version == CLIVersion(version: "1.2", build: "41"))
        #expect(app.path == LaunchFixture.app)
        #expect(app.commands == ["test.echo"])
        #expect(app.isEnabled)

        // Also the errors that come after it was accepted.
        let client = rig.client(.notes(acceptedApps: .anyBuild))
        let refused = await #expect(throws: CLIError.self) { try await client.send(Echo.self, input: "") }
        #expect(refused?.code == "no")
        #expect(refused?.app == app)

        server.isEnabled = false
        let off = await #expect(throws: CLIError.self) { try await client.send(Echo.self, input: "") }
        #expect(off?.code == "service-disabled")
        #expect(off?.app?.isEnabled == false)
    }

    @Test func nobodyAnsweredSoThereIsNoApp() async throws {
        let error = await #expect(throws: CLIError.self) { try await rig.client().send(Echo.self, input: "") }
        #expect(error?.code == "app-not-running")
        #expect(error?.app == nil)
    }

    /// Mostly its signature shows it, before it has said a word. The path is at the same place.
    @Test func anotherCopySaysWhereItIs() async throws {
        let path = "/Elsewhere/Notes.app"
        let app = try FakeApp(at: rig.socketPath) { _ = try await $0.requestAfterHandshake(FakeApp.handshake(path: path)) }
        let error = await #expect(throws: CLIError.self) { try await rig.client().send(Echo.self, input: "") }
        #expect(error?.code == "different-app-copy")
        #expect(error?.app?.path == path)
        #expect(error?.underlyingError as? TransportError == .differentAppInstance(path))
        #expect(app.connections.count == 1)
    }

    @Test func anotherMajorVersionIsNamed() async throws {
        var handshake = FakeApp.handshake()
        handshake.protocol = ProtocolVersion(major: 2, minor: 3)
        let app = try FakeApp(at: rig.socketPath) { [handshake] in _ = try await $0.requestAfterHandshake(handshake) }
        let error = await #expect(throws: CLIError.self) { try await rig.client().send(Echo.self, input: "") }
        #expect(error?.code == "protocol-version-mismatch")
        #expect(error?.underlyingError as? ExchangeError == .protocolMismatch(peerMajor: 2, expected: 1))
        #expect(error?.app?.version == .test)
        #expect(app.connections.count == 1)

        // One whose handshake has another form is still told apart.
        let codec = CommandCodec()
        let strange = #expect(throws: CLIError.self) {
            try codec.decodeServerMessage(sample("other-major-app-handshake"), in: .handshake)
        }
        #expect(strange?.underlyingError as? ExchangeError == .protocolMismatch(peerMajor: 2, expected: 1))
        #expect(strange?.app == nil)
    }
}
