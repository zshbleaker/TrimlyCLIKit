//
//  NotesApp.swift
//  Notes
//
//  The scenes. The store and the command-line service belong to the app
//  delegate, not to a window, so that they work when there is none.
//

import SwiftUI

struct NotesApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        // A suppressed scene is not reopened by the system, and in the background
        // there is no view to ask for it. The app's own `body` runs all the same,
        // so the delegate gets the way to open the window from here.
        let _ = delegate.openMainWindow = { [openWindow] in openWindow(id: "notes") }

        Window("Notes", id: "notes") {
            NotesView(store: delegate.store)
        }
        .defaultSize(width: 420, height: 480)
        .defaultLaunchBehavior(showsNoWindow ? .suppressed : .automatic)
        // Otherwise the window of the last run comes back with the next one,
        // also when the tool started it.
        .restorationBehavior(.disabled)

        Settings {
            SettingsView(settings: delegate.settings)
        }
    }

    private var showsNoWindow: Bool {
        #if NOTES_PROCESS_TEST
        if ProcessTestHooks.options.isSilent { return true }
        #endif
        return NotesMain.startedByTool
    }
}
