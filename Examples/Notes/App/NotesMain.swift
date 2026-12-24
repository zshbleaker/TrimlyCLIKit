//
//  NotesMain.swift
//  Notes
//
//  The process entry. Whether the tool started the app has to be known before
//  SwiftUI builds its first scene, so it is asked here.
//

import SwiftUI
import TrimlyCLIKit

@main
@MainActor
enum NotesMain {
    /// Kept for as long as the app runs: it can hold the lock that makes this copy
    /// of the app the one that answers the tool.
    private(set) static var host: PreparedHost?

    /// Started by the tool, which only needs the app to run: no window and no Dock
    /// icon until a person opens it.
    static var startedByTool: Bool { host?.mode == .background }

    static func main() {
        if CommandLine.arguments.contains(ImageReportLaunch.argument) {
            ImageReportLaunch.reportAndExit()
        }
        #if NOTES_PROCESS_TEST
        ProcessTestHooks.prepare()
        #endif
        // A unit test's host app must not do this: it would take the endpoint from
        // the real one.
        host = CLILaunch.prepare(notesConfiguration)
        #if NOTES_PROCESS_TEST
        ProcessTestHooks.recordLaunch(background: startedByTool)
        #endif
        NotesApp.main()
    }
}
