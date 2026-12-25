//
//  NotesTool.swift
//  notes
//
//  The command-line tool inside Notes.app: reads the arguments, runs one command
//  and turns how it ended into an exit status.
//

import Foundation
import TrimlyCLIKit

@main
enum NotesTool {
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        #if NOTES_PROCESS_TEST
        if arguments.first == "test" { ToolTestHooks.run(Array(arguments.dropFirst())) }
        #endif
        if arguments == ImageReportCommand.arguments { ImageReportCommand.run() }

        let invocation: Invocation
        do {
            invocation = try Invocation(arguments)
        } catch {
            Terminal.note(error.message)
            Terminal.note(Invocation.usage)
            exit(ExitStatus.usage.rawValue)
        }

        // Signals are the tool's business, not the library's.
        let interrupts = Interrupts()
        let work = Task { await run(invocation, interrupts: interrupts) }
        interrupts.otherwise { work.cancel() }
        exit(await work.value.rawValue)
    }

    private static func run(_ invocation: Invocation, interrupts: Interrupts) async -> ExitStatus {
        do throws(CLIError) {
            switch invocation.command {
            case .help:
                Terminal.print(Invocation.usage)
                return .ok
            case .version:
                Terminal.print(CLIVersion.ofRunningTool()?.description ?? "unknown")
                return .ok
            case .list(let limit, let json):
                return try await ListCommand.run(client(for: invocation), limit: limit, json: json)
            case .add(let title):
                return try await AddCommand.run(client(for: invocation), title: title)
            case .export(let count):
                return try await ExportCommand.run(client(for: invocation), count: count, interrupts: interrupts)
            case .status:
                return try await StatusCommand.run(client(for: invocation))
            case .doctor:
                return try await DoctorCommand.run()
            }
        } catch {
            Terminal.report(error)
            return ExitStatus(error.stage)
        }
    }

    /// Starting the app is the default, `--no-launch` turns it off.
    private static func client(for invocation: Invocation) -> CLIClient {
        var launching = LaunchPolicy(allowsLaunching: !invocation.noLaunch)
        #if NOTES_PROCESS_TEST
        launching.startupTimeout = ToolTestHooks.startupTimeout ?? launching.startupTimeout
        #endif
        return CLIClient(notesConfiguration, launching: launching) { stage in
            switch stage {
            case .launching: Terminal.note("Starting Notes…")
            case .waitingForRunningApp: Terminal.note("Waiting for Notes…")
            @unknown default: break
            }
        }
    }
}
