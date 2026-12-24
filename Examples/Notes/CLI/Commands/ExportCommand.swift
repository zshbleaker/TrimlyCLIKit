//
//  ExportCommand.swift
//  notes
//
//  A long command: progress on the way, and Ctrl-C that asks the app to stop and
//  still learns what became of the work.
//

import TrimlyCLIKit

enum ExportCommand {
    static func run(_ client: CLIClient, count: Int, interrupts: Interrupts) async throws(CLIError) -> ExitStatus {
        let call = try await client.start(ExportNotes.self, input: .init(count: count)) { progress in
            Terminal.progress("exported \(progress.done) of \(progress.total)")
        }
        // Until here Ctrl-C gave up on waiting for the app. From here on there is
        // work to stop, and an answer worth waiting for.
        interrupts.whenInterrupted {
            Terminal.note("Cancelling… (Ctrl-C again to quit without an answer)")
            call.requestCancellation()
        }
        let output = try await call.value()
        Terminal.endProgress()
        Terminal.print("\(output.exported) of \(output.total) pages in \(output.folder)")
        return output.exported < output.total ? .cancelled : .ok
    }
}
