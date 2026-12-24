//
//  ProcessTestIdentity.swift
//  Notes, compiled into the app and into the tool
//
//  Only in the build of Integration/process-test.py. That test runs several
//  copies of Notes side by side, each in a folder named lane-<x> and signed with
//  identifiers and an App Group of its own. One build serves them all, so the
//  lane is read from the path of the running executable.
//

#if NOTES_PROCESS_TEST
import Darwin
import Foundation
import Security
import TrimlyCLIKit

let notesConfiguration = CLIConfiguration(
    appIdentifier: "com.example.notes-process-test-\(ProcessTestIdentity.lane).app",
    cliIdentifier: "com.example.notes-process-test-\(ProcessTestIdentity.lane).cli",
    appGroup: .teamPrefixed(ProcessTestIdentity.groupSuffix)
)

enum ProcessTestIdentity {
    static let lane: String = {
        var buffer = [UInt8](repeating: 0, count: Int(4 * MAXPATHLEN))
        let length = proc_pidpath(getpid(), &buffer, UInt32(buffer.count))
        let path = String(decoding: buffer.prefix(Int(max(length, 0))), as: UTF8.self)
        let folder = path.split(separator: "/").last { $0.hasPrefix("lane-") }
        return folder.map { String($0.dropFirst("lane-".count)) } ?? "none"
    }()

    static let groupSuffix = "NotesPT-\(lane)"

    /// `<Team ID>.NotesPT-<lane>`, or nil for code without a team.
    static let group: String? = {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(
                  staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information
              ) == errSecSuccess,
              let team = (information as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
        else { return nil }
        return "\(team).\(groupSuffix)"
    }()

    /// Where the test and the two processes leave each other notes.
    static let container: URL? = group.flatMap {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0)
    }
}
#endif
