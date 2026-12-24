//
//  NoteStore.swift
//  Notes
//
//  The app's data, in memory only: the example is about the connection to the
//  tool, not about storage.
//

import Foundation
import Observation

struct Note: Identifiable, Sendable {
    let id: UUID
    var title: String
}

@MainActor
@Observable
final class NoteStore {
    private(set) var notes = [
        Note(id: UUID(), title: "Water the plants"),
        Note(id: UUID(), title: "Return the library book"),
    ]

    @discardableResult
    func add(title: String) -> Note {
        let note = Note(id: UUID(), title: title)
        notes.append(note)
        return note
    }

    func remove(_ note: Note) {
        notes.removeAll { $0.id == note.id }
    }
}
