//
//  NotesView.swift
//  Notes
//

import SwiftUI

struct NotesView: View {
    let store: NoteStore
    @State private var newTitle = ""

    var body: some View {
        List(store.notes) { note in
            Text(note.title)
                .contextMenu {
                    Button("Delete", role: .destructive) { store.remove(note) }
                }
        }
        .safeAreaInset(edge: .bottom) {
            TextField("New note", text: $newTitle)
                .textFieldStyle(.roundedBorder)
                .onSubmit(add)
                .padding()
        }
        #if NOTES_PROCESS_TEST
        .background(InvisibleWindow())
        #endif
    }

    private func add() {
        let title = newTitle.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return }
        store.add(title: title)
        newTitle = ""
    }
}
