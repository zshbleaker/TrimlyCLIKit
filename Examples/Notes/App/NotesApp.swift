//
//  NotesApp.swift
//  Notes
//
//  One window over one store. The store belongs to the app, not to the window,
//  so that it can also answer the command-line tool.
//

import SwiftUI

struct NotesApp: App {
    @State private var store = NoteStore()

    var body: some Scene {
        Window("Notes", id: "notes") {
            NotesView(store: store)
        }
        .defaultSize(width: 420, height: 480)
    }
}
