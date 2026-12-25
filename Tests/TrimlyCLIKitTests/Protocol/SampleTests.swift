//
//  SampleTests.swift
//  TrimlyCLIKitTests
//
//  The protocol, byte for byte, against files that were written by hand. An app and
//  a tool of different builds can meet, so a change that breaks one of these needs a
//  new version of the protocol and not a new file.
//

import Foundation
import Testing
@testable import TrimlyCLIKit

private let requestID = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!
private let instance = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
private let version = CLIVersion(version: "1.2", build: "42")

/// The bytes of a message as it was recorded.
func sample(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Samples"))
    var data = try Data(contentsOf: url)
    #expect(data.popLast() == UInt8(ascii: "\n"))
    return data
}

@Suite("Protocol samples")
struct SampleTests {

    /// `message` is written as the sample, and the sample is read as something that is
    /// written like `message`.
    private func check(_ message: some Codable, _ name: String) throws {
        func text(_ message: some Codable) throws -> String {
            String(decoding: try MessageJSON.encode(message), as: UTF8.self)
        }
        func read<Message: Codable>(like _: Message) throws -> Message {
            try MessageJSON.decode(Message.self, from: sample(name))
        }
        let expected = String(decoding: try sample(name), as: UTF8.self)
        #expect(try text(message) == expected)
        #expect(try text(read(like: message)) == expected)
    }

    @Test func handshakes() throws {
        let path = "/Applications/Notes.app"
        try check(ToolHandshake(client: Program(version)), "tool-handshake-1-1")
        try check(AppHandshake(
            instance: instance, state: AppHandshake.State.ready, commands: ["notes.export", "notes.list"],
            app: Program(version, path: path)
        ), "app-handshake-1-1")
    }

    @Test func handshakesOfTheFirstVersion() throws {
        let first = ProtocolVersion(major: 1, minor: 0)
        try check(ToolHandshake(protocol: first, client: Program(version)), "tool-handshake")
        let path = "/Applications/Notes.app"
        try check(AppHandshake(
            protocol: first, instance: instance, state: AppHandshake.State.ready,
            commands: ["notes.export", "notes.list"], app: Program(version, path: path)
        ), "app-handshake-ready")
        try check(AppHandshake(
            protocol: first, instance: instance, state: AppHandshake.State.disabled, commands: [],
            app: Program(nil, path: path)
        ), "app-handshake-disabled")
    }

    struct Limit: Codable { var limit: Int }
    struct Step: Codable { var done, total: Int }
    struct Item: Codable { var id, title: String }

    @Test func aRequestAndWhatFollows() throws {
        try check(RequestMessage(id: requestID, operation: "notes.list", input: Limit(limit: 20)), "request")
        try check(EventMessage(id: requestID, sequence: 2, progress: Step(done: 3, total: 10)), "event")
        try check(CancelMessage(id: requestID), "cancel")
        try check(ResultMessage(id: requestID, output: [Item(id: "n1", title: "Käse/Brot")]), "result")
    }

    @Test func errors() throws {
        let error = CLICommandError(
            code: "note-not-found", message: "There is no such note.", recovery: "Run “notes list”."
        )
        try check(ErrorMessage(id: requestID, error: ErrorBody(error)), "error-of-command")
        guard case .failure(nil, let body) = CommandCodec().refusal(for: .tooManyConnections) else {
            Issue.record("a refusal is an error without an id")
            return
        }
        try check(ErrorMessage(id: nil, error: body), "error-of-service")
    }

    /// Only written here: what the details are is known to the command and not to the message.
    @Test func errorsWithDetails() throws {
        let error = CLICommandError(
            code: "ambiguous-title", message: "Two notes have this title.", recovery: "Name one by its id.",
            details: ["candidates": ["n1", "n7"]]
        )
        #expect(try MessageJSON.encode(ErrorMessage(id: requestID, error: ErrorBody(error))) == sample("error-with-details"))
        let reply = CommandCodec().oversizedReply(for: requestID, bytes: 2_097_152, limit: 1_048_576)
        #expect(try CommandCodec().encode(reply: reply) == sample("error-output-too-large"))
    }

    struct Values: Codable {
        var date: Date
        var bytes: Data
        var link: URL
        var text: String
        var beyondDouble: Int
        var smallest: Int64
        var largest: UInt64
        var fraction: Double
        var missing: String?
        var list: [Int?]
    }

    @Test func values() throws {
        try check(ResultMessage(id: requestID, output: Values(
            date: Date(timeIntervalSince1970: 1_798_106_400.123), bytes: Data([0, 255, 254, 47]),
            link: URL(string: "https://example.com/a?b=c")!, text: "\"\\/ \n é 名",
            beyondDouble: 9_007_199_254_740_993, smallest: .min, largest: .max, fraction: 0.1, missing: nil, list: [1, nil]
        )), "values")
    }

    // MARK: Other versions

    @Test func aNewerMinorVersionIsReadWithoutWhatItAdds() throws {
        let codec = CommandCodec()
        let hello = try codec.decodeHello(sample("newer-tool-handshake"))
        #expect(codec.protocolMajor(of: hello) == 1)
        #expect(hello.client?.fullVersion == CLIVersion(version: "3.0", build: "99"))
        guard case .welcome(let welcome) = try codec.decodeServerMessage(sample("newer-app-handshake"), in: .handshake) else {
            Issue.record("not a welcome")
            return
        }
        #expect(welcome.commands == ["notes.list"])
        #expect(welcome.app.path == "/Applications/Notes.app")
    }

    /// Whatever else it says, it must still be understood that it is another version.
    @Test func anotherMajorVersionIsRecognized() throws {
        let codec = CommandCodec()
        #expect(codec.protocolMajor(of: try codec.decodeHello(sample("other-major-tool-handshake"))) == 2)
        let error = #expect(throws: CLIError.self) {
            try codec.decodeServerMessage(sample("other-major-app-handshake"), in: .handshake)
        }
        #expect(error?.code == "protocol-version-mismatch")
    }
}
