//
//  StatusCommand.swift
//  notes
//
//  What the person allows this tool. Works also when that is nothing at all.
//

import TrimlyCLIKit

enum StatusCommand {
    static func run(_ client: CLIClient) async throws(CLIError) -> ExitStatus {
        let status = try await client.send(ShowStatus.self, input: .init())
        Terminal.print("command-line tool  \(status.isToolEnabled ? "on" : "off")")
        Terminal.print("adding notes       \(status.isToolEnabled && status.allowsAdding ? "on" : "off")")
        return .ok
    }
}
