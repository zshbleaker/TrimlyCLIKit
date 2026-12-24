//
//  AppDelegate.swift
//  Notes
//
//  The app's life, as far as the command-line tool is concerned: how it comes up
//  when the tool started it, how it turns into an ordinary app when a person
//  opens it, and when it leaves again.
//

import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = NoteStore()
    let settings = CommandLineSettings()
    /// Set by ``NotesApp``.
    var openMainWindow: (() -> Void)?
    private var commandLine: CommandLineService?
    private var idleExit: IdleExit?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Before the Dock icon would appear.
        if NotesMain.startedByTool { NSApp.setActivationPolicy(.accessory) }
        #if NOTES_PROCESS_TEST
        ProcessTestHooks.install(settings: settings)
        #endif
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let host = NotesMain.host else { return }
        let service = CommandLineService(host: host, store: store, settings: settings)
        commandLine = service
        #if NOTES_PROCESS_TEST
        Task {
            await ProcessTestHooks.delayServing()
            service.start()
        }
        #else
        service.start()
        #endif
        if NotesMain.startedByTool {
            var limit = IdleExit.defaultLimit
            #if NOTES_PROCESS_TEST
            limit = ProcessTestHooks.options.idleLimit ?? limit
            #endif
            let idleExit = IdleExit(activity: service.activity, after: limit)
            idleExit.start()
            self.idleExit = idleExit
        }
    }

    /// A person opened the app that is running already: from the Finder, the Dock or
    /// Launchpad. The tool never sends this, since it does not open an app that runs.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if NSApp.activationPolicy() != .regular {
            // From now on an ordinary app, which its person quits.
            NSApp.setActivationPolicy(.regular)
            #if !NOTES_PROCESS_TEST
            // The test opens the app without taking over the person's screen.
            NSApp.activate()
            #endif
        }
        guard !hasVisibleWindows else { return true }
        openMainWindow?()
        return false
    }

    /// The app goes on to answer its tool without a window.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        // So that the tool learns at once that nobody answers.
        commandLine?.stop()
        #if NOTES_PROCESS_TEST
        ProcessTestHooks.record("quit")
        #endif
    }
}
