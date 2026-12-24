//
//  CommandLineService.swift
//  Notes
//
//  The app's end of the tool: one server, kept for as long as the app runs.
//

import Foundation
import TrimlyCLIKit

@MainActor
final class CommandLineService {
    private let server: CLIServer
    private let settings: CommandLineSettings

    /// Registers every command. Nothing is answered before ``start()``.
    init(host: PreparedHost, store: NoteStore, settings: CommandLineSettings) {
        server = CLIServer(host, onEvent: { ServiceLog.write($0) })
        self.settings = settings
        do {
            try registerCommands(on: server, store: store, settings: settings)
        } catch {
            // A duplicate or a bad name: a mistake in this file.
            assertionFailure("\(error)")
        }
    }

    /// The connections being served, for ``IdleExit``.
    var activity: ConnectionActivity { server.activity }

    func start() {
        // A switch that is off keeps the app listening, so that the tool can say
        // what is wrong.
        server.isEnabled = settings.isToolEnabled
        settings.onToolSwitched = { [server] in server.isEnabled = $0 }
        do {
            try server.start()
        } catch {
            // An unsigned build, or no App Group. The app is otherwise fine.
            ServiceLog.cannotServe(error)
        }
    }

    func stop() {
        server.stop()
    }
}
