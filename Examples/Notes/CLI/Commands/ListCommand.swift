//
//  ListCommand.swift
//  notes
//
//  The simplest kind of command: ask, wait, print.
//

import Foundation
import TrimlyCLIKit

enum ListCommand {
    static func run(_ client: CLIClient, limit: Int?, json: Bool) async throws(CLIError) -> ExitStatus {
        let notes = try await client.send(ListNotes.self, input: .init(limit: limit))
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            guard let data = try? encoder.encode(notes) else { return .unexpected }
            Terminal.print(String(decoding: data, as: UTF8.self))
        } else {
            for note in notes { Terminal.print(note.title) }
        }
        return .ok
    }
}
