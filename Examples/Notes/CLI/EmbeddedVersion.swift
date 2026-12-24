//
//  EmbeddedVersion.swift
//  notes
//
//  The tool's version, from the Info.plist the linker put into its executable
//  (CREATE_INFOPLIST_SECTION_IN_BINARY). Bundle.main is no source for it: it
//  finds no Info.plist when the tool is started through a symbolic link, which
//  is how a tool inside an app gets into the PATH.
//

import Foundation
import MachO

enum EmbeddedVersion {
    /// Written like the library's `CLIVersion`, so the two can be compared.
    static var current: String? {
        let header = #dsohandle.assumingMemoryBound(to: mach_header_64.self)
        var size: UInt = 0
        guard let section = getsectiondata(header, "__TEXT", "__info_plist", &size),
              let plist = try? PropertyListSerialization.propertyList(
                  from: Data(bytes: section, count: Int(size)), format: nil
              ) as? [String: Any],
              let version = plist["CFBundleShortVersionString"] as? String,
              let build = plist["CFBundleVersion"] as? String
        else { return nil }
        return "\(version) (\(build))"
    }
}
