import Darwin
import Foundation
import Testing
@testable import TrimlyCLIKit

@Suite("Launch ticket")
struct LaunchTicketTests {
    private let app = "/Applications/Notes.app"
    private let now = Date(timeIntervalSince1970: 2_000_000_000)
    private let nonce = UUID(uuidString: "0F0E0D0C-0B0A-0908-0706-050403020100")!

    private func ticket(appPath: String? = nil, age: TimeInterval = 0, major: Int = 1) -> LaunchTicket {
        LaunchTicket(appPath: appPath ?? app, protocolMajor: major, createdAt: now.addingTimeInterval(-age), nonce: nonce)
    }

    private func isAccepted(_ ticket: LaunchTicket, launchLockHeld: Bool = true) -> Bool {
        ticket.accepts(now: now, appPath: app, protocolMajor: 1, launchLockHeld: launchLockHeld)
    }

    @Test(arguments: [0, 2, 30])
    func aFreshTicketForThisAppAndAWaitingToolIsAccepted(age: TimeInterval) {
        #expect(isAccepted(ticket(age: age)))
    }

    @Test func aTicketIsRefusedWhenStaleFutureForeignOrAbandoned() {
        #expect(!isAccepted(ticket(age: 30.5)))
        #expect(!isAccepted(ticket(age: -1)))
        #expect(!isAccepted(ticket(appPath: "/tmp/Notes.app")))
        #expect(!isAccepted(ticket(major: 2)))
        #expect(!isAccepted(ticket(), launchLockHeld: false))
    }

    /// Another version of the same app reads and writes this file.
    @Test func theFileFormatIsFixed() throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("ticket.json")
        let text = #"{"appPath":"/Applications/Notes.app","createdAt":"2033-05-18T03:33:20Z","#
            + #""nonce":"0F0E0D0C-0B0A-0908-0706-050403020100","protocolMajor":1}"#
        try ticket().write(to: url)
        #expect(try String(contentsOf: url, encoding: .utf8) == text)
        #expect(LaunchTicket.read(from: url) == ticket())
    }

    /// The file has whole seconds. Rounded up, a new ticket would be from the future.
    @Test func aTicketThatWasWrittenAMomentAgoIsNotFromTheFuture() throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("ticket.json")
        try ticket(age: -0.999).write(to: url)
        let saved = try #require(LaunchTicket.read(from: url))
        #expect(saved.accepts(now: now.addingTimeInterval(0.999), appPath: app, protocolMajor: 1, launchLockHeld: true))
    }

    @Test func onlyASmallRegularFileIsRead() throws {
        let directory = try TemporaryDirectory()
        let real = directory.file("real.json")
        try ticket().write(to: real)

        #expect(LaunchTicket.read(from: directory.file("missing")) == nil)
        #expect(LaunchTicket.read(from: directory.url) == nil)

        let link = directory.file("link")
        #expect(symlink(real.path(percentEncoded: false), link.path(percentEncoded: false)) == 0)
        #expect(LaunchTicket.read(from: link) == nil)

        // Opening this for reading would wait for a writer.
        let pipe = directory.file("pipe")
        #expect(mkfifo(pipe.path(percentEncoded: false), 0o600) == 0)
        #expect(LaunchTicket.read(from: pipe) == nil)

        let padding = LaunchTicket.maximumFileBytes - (try Data(contentsOf: real)).count
        let largest = directory.file("largest")
        try (Data(contentsOf: real) + Data(repeating: UInt8(ascii: " "), count: padding)).write(to: largest)
        #expect(LaunchTicket.read(from: largest) == ticket())
        let tooLarge = directory.file("too-large")
        try (Data(contentsOf: real) + Data(repeating: UInt8(ascii: " "), count: padding + 1)).write(to: tooLarge)
        #expect(LaunchTicket.read(from: tooLarge) == nil)

        let damaged = directory.file("damaged")
        try Data(#"{"appPath":"/Appl"#.utf8).write(to: damaged)
        #expect(LaunchTicket.read(from: damaged) == nil)
    }

    @Test func aToolRemovesOnlyItsOwnTicket() throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("ticket.json")
        try ticket().write(to: url)
        LaunchTicket.remove(at: url, ifNonceIs: UUID())
        #expect(LaunchTicket.read(from: url) == ticket())
        LaunchTicket.remove(at: url, ifNonceIs: nonce)
        #expect(mode(of: url) == nil)
    }
}
