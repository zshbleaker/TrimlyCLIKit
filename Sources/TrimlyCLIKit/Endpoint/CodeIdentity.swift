//
//  CodeIdentity.swift
//  TrimlyCLIKit
//
//  Who this process is, from its own signature and from the kernel. Never
//  from `argv` or the current directory: a caller chooses the first, and the
//  start of the sandbox changes the second.
//

import Darwin
import Foundation
import Security

/// Facts about running code that both sides must establish in the same way.
public enum CodeIdentity {
    /// The one spelling of a path to an app: symbolic links resolved, no slash at the
    /// end, letters as they are on the disk.
    ///
    /// Compare two paths to an app only when both went through this function, and
    /// compare them as `String`, which treats the composed and the decomposed form of
    /// a letter as equal. It drops the `/private` before `/tmp` and `/var`, so its
    /// result can differ from that of `realpath`.
    public static func canonicalPath(_ path: String) -> String {
        var path = URL(fileURLWithPath: path).resolvingSymlinksInPath().path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// The Team ID in this process's signature. Nil when it is not signed, or only
    /// ad hoc.
    static func teamIdentifier() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        return teamIdentifier(of: code)
    }

    /// The Team ID in the signature of `code`. Proves nothing by itself: check the
    /// signature first.
    static func teamIdentifier(of code: SecCode) -> String? {
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var information: CFDictionary?
        let status = SecCodeCopySigningInformation(
            staticCode,
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &information
        )
        guard status == errSecSuccess,
              let dictionary = information as? [String: Any],
              let team = dictionary[kSecCodeInfoTeamIdentifier as String] as? String,
              isPlausibleTeam(team) else { return nil }
        return team
    }

    /// This process's executable, symbolic links resolved.
    static func executableURL() -> URL? {
        var buffer = [CChar](repeating: 0, count: Int(4 * MAXPATHLEN))
        let length = proc_pidpath(getpid(), &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        let bytes = buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }
        return URL(fileURLWithPath: String(decoding: bytes, as: UTF8.self)).resolvingSymlinksInPath()
    }

    /// Team IDs are short, of capital letters and digits. Anything else would end up
    /// inside a code requirement and a path, so it is refused.
    static func isPlausibleTeam(_ team: String) -> Bool {
        (1...32).contains(team.utf8.count) && team.utf8.allSatisfy { byte in
            (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
        }
    }
}
