//
//  AddCommand.swift
//  notes
//
//  A command that writes. Whether it may is decided in the app, not here.
//

import TrimlyCLIKit

enum AddCommand {
    static func run(_ client: CLIClient, title: String) async throws(CLIError) -> ExitStatus {
        let note = try await client.send(AddNote.self, input: .init(title: title))
        Terminal.print("Added “\(note.title)”.")
        return .ok
    }
}
