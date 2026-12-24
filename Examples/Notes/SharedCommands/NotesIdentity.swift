//
//  NotesIdentity.swift
//  Notes, compiled into the app and into the tool
//
//  Who the app and the tool are. In your own app, put your identifiers here.
//  They have to say the same as the signing settings: the two bundle identifiers
//  in the project (here built from NOTES_IDENTIFIER_PREFIX, see Signing.xcconfig)
//  and the App Group in both entitlements files.
//

import TrimlyCLIKit

// The process test builds a copy with an identity of its own, so that it never
// meets the Notes that you run yourself. See TestHooks/ProcessTestIdentity.swift.
#if !NOTES_PROCESS_TEST
let notesConfiguration = CLIConfiguration(
    appIdentifier: "com.example.Notes",
    cliIdentifier: "com.example.Notes.CLI",
    appGroup: .teamPrefixed("Notes")
)
#endif
