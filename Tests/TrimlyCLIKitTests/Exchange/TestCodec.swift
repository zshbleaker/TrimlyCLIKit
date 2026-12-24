//
//  TestCodec.swift
//  TrimlyCLIKitTests
//
//  A small protocol of the tests' own, unlike any real one in its field names.
//

import Foundation
@testable import TrimlyCLIKit

/// Every message of the test protocol is one of these.
struct Note: Codable, Sendable, Equatable {
    var kind: String
    var level: Int?
    var ref: UUID?
    var text: String?
    var count: Int?
    var at: Date?
}

struct Trouble: Error, Equatable {
    var text: String
}

struct TestCodec: ExchangeCodec {
    typealias Hello = Note
    typealias Welcome = Note
    typealias Request = Note
    typealias Progress = String
    typealias Reply = Note
    typealias Failure = Trouble

    enum Kind {
        static let hello = "hi"
        static let welcome = "hi-back"
        static let ask = "ask"
        static let stop = "stop"
        static let news = "news"
        static let answer = "answer"
        static let trouble = "trouble"
    }

    /// Whether `validate` leaves a wrong major to the library.
    var ignoresMajor = false
    /// Payloads this codec was asked to decode.
    let decoded = Recorder<Data>()

    func requestID(of request: Note) -> UUID { request.ref! }

    /// Of a welcome and of a hello.
    func protocolMajor(of note: Note) -> Int { note.level ?? 0 }

    // Tool side

    func encode(hello: Note) throws -> Data { try JSONEncoder().encode(hello) }
    func encode(request: Note) throws -> Data { try JSONEncoder().encode(request) }
    func encode(cancel requestID: UUID) throws -> Data {
        try JSONEncoder().encode(Note(kind: Kind.stop, ref: requestID))
    }

    func decodeServerMessage(_ payload: Data, in phase: ExchangePhase) throws -> ServerMessage<TestCodec> {
        let note = try decode(payload)
        switch (note.kind, phase) {
        case (Kind.welcome, .handshake): return .welcome(note)
        case (Kind.news, .request): return .progress(note.ref!, note.text ?? "")
        case (Kind.answer, .request): return .reply(note.ref, note)
        case (Kind.trouble, _): return .failure(note.ref, Trouble(text: note.text ?? "no reason"))
        default: return .other(type: note.kind)
        }
    }

    /// `text` holds the path of the app.
    func validate(_ welcome: Note, appPath: String) throws {
        if !ignoresMajor, welcome.level != Note.testMajor { throw Trouble(text: "level \(welcome.level ?? 0)") }
        if welcome.text != appPath { throw Trouble(text: "wrong app") }
    }

    func isStarting(_ welcome: Note) -> Bool { welcome.count == 0 }

    func prepared(_ request: Note, at date: Date) -> Note {
        var request = request
        request.at = date
        return request
    }

    // App side

    func decodeHello(_ payload: Data) throws -> Note { try decode(payload, as: Kind.hello) }
    func decodeRequest(_ payload: Data) throws -> Note { try decode(payload, as: Kind.ask) }
    func decodeCancel(_ payload: Data) throws -> UUID {
        guard let ref = try decode(payload, as: Kind.stop).ref else { throw Trouble(text: "no ref") }
        return ref
    }

    func encode(welcome: Note) throws -> Data { try JSONEncoder().encode(welcome) }
    func encode(progress: String, for requestID: UUID, sequence: Int) throws -> Data {
        try JSONEncoder().encode(Note(kind: Kind.news, ref: requestID, text: progress, count: sequence))
    }
    func encode(reply: Note) throws -> Data { try JSONEncoder().encode(reply) }

    func refusal(for reason: RefusalReason) -> Note {
        let text = switch reason {
        case .peerRejected: "stranger"
        case .tooManyConnections: "full"
        case .protocolMismatch(let major): "you speak \(major)"
        case .unreadableHello(let error): "hello: \(error)"
        case .unreadableRequest(let error): "request: \(error)"
        }
        return .trouble(text)
    }

    func oversizedReply(for requestID: UUID, bytes: Int, limit: Int) -> Note {
        Note(kind: Kind.trouble, ref: requestID, text: "too large", count: bytes)
    }

    private func decode(_ payload: Data, as kind: String? = nil) throws -> Note {
        decoded.append(payload)
        let note = try JSONDecoder().decode(Note.self, from: payload)
        if let kind, note.kind != kind { throw Trouble(text: "not \(kind)") }
        return note
    }
}

extension Note {
    static let testMajor = 3
    static let testApp = "/Apps/Test.app"

    static let hello = Note(kind: TestCodec.Kind.hello, level: testMajor)
    static let welcome = Note(kind: TestCodec.Kind.welcome, level: testMajor, text: testApp)

    static func ask(_ text: String = "work") -> Note {
        Note(kind: TestCodec.Kind.ask, ref: UUID(), text: text)
    }
    static func answer(_ request: Note, _ text: String = "done") -> Note {
        Note(kind: TestCodec.Kind.answer, ref: request.ref, text: text)
    }
    static func news(_ request: Note, _ text: String) -> Note {
        Note(kind: TestCodec.Kind.news, ref: request.ref, text: text)
    }
    static func stop(_ request: Note) -> Note {
        Note(kind: TestCodec.Kind.stop, ref: request.ref)
    }
    static func trouble(_ text: String, _ request: Note? = nil) -> Note {
        Note(kind: TestCodec.Kind.trouble, ref: request?.ref, text: text)
    }
}
