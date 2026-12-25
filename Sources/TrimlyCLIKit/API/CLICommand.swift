//
//  CLICommand.swift
//  TrimlyCLIKit
//
//  One operation of an app, declared once for the app that carries it out and the
//  tool that asks for it.
//

/// Something the app does for its command-line tool.
///
/// Declare it in a file that both targets compile, and keep the app's own types out of
/// it:
///
/// ```swift
/// struct ListNotes: CLICommand {
///     static let name = "notes.list"
///     struct Input: Codable, Sendable { let limit: Int }
///     struct Note: Codable, Sendable { let id: String, title: String }
///     typealias Output = [Note]
/// }
/// ```
///
/// Values travel as JSON. Dates keep their milliseconds, integers all their digits, and
/// `Data` is Base64. Not a number and infinity cannot be sent. A message holds at most
/// 1 MiB and nests at most 32 levels deep, a few of which it needs itself. Send a file by
/// its path, and remember that a sandboxed app may not be allowed to open it.
public protocol CLICommand: SendableMetatype {
    /// What the app needs to know. A command that needs nothing has an empty struct here: then
    /// something can be added later.
    associatedtype Input: Codable & Sendable
    /// What the tool gets back.
    associatedtype Output: Codable & Sendable
    /// What a long command reports on its way. `Never`, unless declared: such a command
    /// has nothing to report.
    associatedtype Progress: Codable & Sendable = Never

    /// Names the command between the app and the tool. It must stay the same as long as
    /// builds that know it can meet, whatever becomes of the Swift type.
    ///
    /// One or more parts with a dot between them, each of ASCII letters, digits, hyphens
    /// and underscores, 100 bytes in all.
    static var name: String { get }

    /// Whether the app answers this command also while ``CLIServer/isEnabled`` is false. No,
    /// unless declared.
    ///
    /// For a command that says how things stand, so that a tool can explain why the others do
    /// not work. Give it nothing that the switch is meant to keep from a tool.
    static var isAnsweredWhileDisabled: Bool { get }
}

extension CLICommand {
    /// False.
    public static var isAnsweredWhileDisabled: Bool { false }
}
