//
//  Terminal.swift
//  notes
//
//  What the tool writes. Results go to the standard output, so that they can be
//  piped; everything else goes to the standard error.
//

import Foundation
import TrimlyCLIKit

enum Terminal {
    static func print(_ text: String) {
        write(text + "\n", to: .standardOutput)
    }

    static func note(_ text: String) {
        write(text + "\n", to: .standardError)
    }

    /// One line that keeps changing on a terminal, and a line each elsewhere.
    static func progress(_ text: String) {
        write(isatty(STDERR_FILENO) == 1 ? "\r\u{1B}[K" + text : text + "\n", to: .standardError)
    }

    /// Ends what ``progress(_:)`` has been rewriting.
    static func endProgress() {
        if isatty(STDERR_FILENO) == 1 { write("\n", to: .standardError) }
    }

    /// The message for a person, the code for a script, and what to do about it.
    static func report(_ error: CLIError) {
        note("notes: \(error.message) [\(error.code)]")
        // The library says that it is another copy, and leaves it to us to say where.
        if case .differentAppInstance(let path)? = error.underlyingError as? TransportError {
            note("notes: It is \(path)")
        }
        // The app's own advice comes first. The library gives none, since it
        // depends on the product, so the tool adds its own.
        if let advice = error.recovery ?? advice(for: error.code) { note("notes: \(advice)") }
        if case .unknown = error.outcome {
            note("notes: Notes may or may not have carried out the command.")
        }
    }

    private static func advice(for code: String) -> String? {
        switch code {
        // An app that was updated while it ran shows up as one of these: the tool
        // cannot check the signature of a program whose files have changed.
        case "app-version-mismatch", "app-rejected", "different-app-copy":
            "If Notes was just updated, or another copy of it is open, quit Notes and run the command again."
        case "app-not-running": "Open Notes, or run the command without --no-launch."
        case "service-disabled": "Turn on “Command-line tool” in the settings of Notes."
        default: nil
        }
    }

    private static func write(_ text: String, to handle: FileHandle) {
        // A closed pipe (`notes list | head -1`) is no reason to crash.
        try? handle.write(contentsOf: Data(text.utf8))
    }
}
