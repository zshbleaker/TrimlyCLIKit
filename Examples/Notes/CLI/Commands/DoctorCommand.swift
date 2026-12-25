//
//  DoctorCommand.swift
//  notes
//
//  What is wrong, when something is. Looking changes nothing, so this command
//  never starts the app.
//

import TrimlyCLIKit

enum DoctorCommand {
    static func run() async throws(CLIError) -> ExitStatus {
        let tool = CLIVersion.ofRunningTool()?.description ?? "unknown"
        Terminal.print("tool      \(tool)")
        let client = CLIClient(notesConfiguration, launching: LaunchPolicy(allowsLaunching: false))
        // Answers also when the app is of another version or its service is off.
        let app = try await client.appInfo()
        Terminal.print("app       \(app.version?.description ?? "unknown")")
        Terminal.print("path      \(app.path)")
        Terminal.print("service   \(app.isEnabled ? "on" : "off")")
        Terminal.print("commands  \(app.commands.joined(separator: ", "))")
        return .ok
    }
}
