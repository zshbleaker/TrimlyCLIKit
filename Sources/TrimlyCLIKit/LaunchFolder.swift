//
//  LaunchFolder.swift
//  TrimlyCLIKit
//
//  The folder a relative path starts from. The tool is sandboxed, and the system
//  moves a sandboxed tool into its container before `main`, so the process's own
//  working directory is not the one the person is in. The launcher that a link on
//  a PATH leads to (`notes.sh`) is not sandboxed: it notes that folder with its
//  process ID and `exec`s the tool. Only a note that names this very process is
//  believed. A wrong folder would export into the wrong place or import another
//  file of the same name, so anything else is refused.
//
//  `PWD` is deliberately not read. It is what the parent happened to leave in the
//  environment (stale after `subprocess.run(cwd:)` or `env -C`, or made up), and
//  the parent's own folder agrees with it in just those cases.
//
//  Pure, over plain values.
//

import Foundation

public nonisolated enum LaunchFolder {
    public enum Resolution: Equatable, Sendable {
        /// Relative paths start here.
        case folder(String)
        /// The person's folder was deleted. Its name, if the launcher still had one.
        case gone(String?)
        /// The system moved the tool and nothing says from where.
        case unknown
    }

    /// - isGone: whether a folder of this name is surely not there any more.
    public static func resolve(
        variable: String,
        environment: [String: String], processID: Int32, isGone: (String) -> Bool,
        workingDirectory: String, containerPath: String, userHome: String
    ) -> Resolution {
        let own = "\(processID):"
        if let note = environment[variable], note.hasPrefix(own) {
            let folder = String(note.dropFirst(own.count))
            if folder.isEmpty { return .gone(nil) }
            if folder.hasPrefix("/") { return isGone(folder) ? .gone(folder) : .folder(folder) }
        }
        // No note. Where the system moves the tool, its working directory is the
        // container; only where it does not is it still the person's.
        let sandboxed = environment["APP_SANDBOX_CONTAINER_ID"] != nil || containerPath != userHome
        return sandboxed ? .unknown : .folder(workingDirectory)
    }
}
