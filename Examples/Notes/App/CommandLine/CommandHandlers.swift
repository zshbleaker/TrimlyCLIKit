//
//  CommandHandlers.swift
//  Notes
//
//  What each command does. A handler checks what it is asked every time it runs:
//  the list of commands a tool can see says what is wired up, not what is
//  allowed right now.
//
//  Handlers run off the main actor. Those that touch the store say `@MainActor`.
//

import Foundation
import TrimlyCLIKit

@MainActor
func registerCommands(on server: CLIServer, store: NoteStore, settings: CommandLineSettings) throws {
    // Tells nothing about the notes: it is answered even when the tool is switched off.
    try server.handle(ShowStatus.self) { @MainActor _, _ in
        .init(isToolEnabled: settings.isToolEnabled, allowsAdding: settings.allowsAdding)
    }

    try server.handle(ListNotes.self) { @MainActor input, _ in
        if let limit = input.limit, limit < 1 {
            throw CLICommandError(code: "invalid-limit", message: "The limit must be at least 1.")
        }
        return store.notes.prefix(input.limit ?? store.notes.count).map {
            NoteSummary(id: $0.id, title: $0.title)
        }
    }

    try server.handle(AddNote.self) { @MainActor input, _ in
        guard settings.allowsAdding else {
            throw CLICommandError(
                code: "writing-not-allowed",
                message: "Notes does not let the command-line tool add notes.",
                recovery: "Turn on “Allow the tool to add notes” in the settings of Notes."
            )
        }
        guard !input.title.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw CLICommandError(code: "invalid-title", message: "A note needs a title.")
        }
        let note = store.add(title: input.title)
        return NoteSummary(id: note.id, title: note.title)
    }

    try server.handle(ExportNotes.self) { input, context in
        guard (1...10_000).contains(input.count) else {
            throw CLICommandError(code: "invalid-count", message: "The count must be from 1 to 10000.")
        }
        let titles = await store.notes.map(\.title)
        return try await export(input.count, of: titles, context: context)
    }
}

/// Stands for any long work: one page at a time, a report after each, and a look
/// at whether it should stop before the next.
private func export(
    _ count: Int, of titles: [String], context: CLIContext<ExportNotes>
) async throws -> ExportNotes.Output {
    let folder = FileManager.default.temporaryDirectory.appending(path: "Export-\(context.requestID)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var exported = 0
    while exported < count, !Task.isCancelled {
        let title = titles.isEmpty ? "" : titles[exported % titles.count]
        try Data(title.utf8).write(to: folder.appending(path: "page-\(exported + 1).txt"))
        // A cancellation ends the pause at once. The page is written all the same.
        try? await Task.sleep(for: .milliseconds(100))
        exported += 1
        context.report(.init(done: exported, total: count))
    }
    // The tool that asked to stop learns how far the export came.
    return .init(exported: exported, total: count, folder: folder.path)
}
