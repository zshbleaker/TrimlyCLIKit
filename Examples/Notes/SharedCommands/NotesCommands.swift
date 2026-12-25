//
//  NotesCommands.swift
//  Notes, compiled into the app and into the tool
//
//  Everything the tool can ask of the app, declared once. These types are the
//  contract between the two, so they are kept apart from the app's own model:
//  the app can change `Note` without changing what travels.
//

import Foundation
import TrimlyCLIKit

struct NoteSummary: Codable, Sendable {
    let id: UUID
    let title: String
}

/// How things stand, for a person who wonders why the tool does not do what it is asked.
/// So it is also answered when the tool is switched off.
struct ShowStatus: CLICommand {
    static let name = "notes.status"
    static let isAnsweredWhileDisabled = true
    struct Input: Codable, Sendable {}
    struct Output: Codable, Sendable {
        var isToolEnabled: Bool
        var allowsAdding: Bool
    }
}

/// Reads only, so anybody who may run the tool may use it.
struct ListNotes: CLICommand {
    static let name = "notes.list"
    struct Input: Codable, Sendable {
        /// Nil for all of them.
        var limit: Int?
    }
    typealias Output = [NoteSummary]
}

/// Writes. The app refuses it until a person allows that in its settings.
struct AddNote: CLICommand {
    static let name = "notes.add"
    struct Input: Codable, Sendable {
        var title: String
    }
    typealias Output = NoteSummary
}

/// Takes a while: it reports progress and can be cancelled.
struct ExportNotes: CLICommand {
    static let name = "notes.export"
    struct Input: Codable, Sendable {
        /// How many pages to write. Each one takes a moment.
        var count: Int
    }
    struct Progress: Codable, Sendable {
        var done: Int
        var total: Int
    }
    struct Output: Codable, Sendable {
        /// Less than `total` when the command was cancelled on its way.
        var exported: Int
        var total: Int
        /// Inside the app's sandbox container.
        var folder: String
    }
}
