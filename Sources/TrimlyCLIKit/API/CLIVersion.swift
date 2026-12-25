//
//  CLIVersion.swift
//  TrimlyCLIKit
//
//  Which build an app or a tool is, read from the running code.
//

import Foundation
import MachO

/// The version and the build number of an app or a tool.
public struct CLIVersion: Equatable, Sendable {
    /// `CFBundleShortVersionString`
    public let version: String
    /// `CFBundleVersion`
    public let build: String

    init(version: String, build: String) {
        self.version = version
        self.build = build
    }

    init?(info: [String: Any]) {
        guard let version = info["CFBundleShortVersionString"] as? String,
              let build = info["CFBundleVersion"] as? String else { return nil }
        self.init(version: version, build: build)
    }

    static func ofRunningApp() -> CLIVersion? {
        Bundle.main.infoDictionary.flatMap(CLIVersion.init(info:))
    }

    /// The version of the command-line tool that calls this, for its `--version`. It is what the
    /// app's version is compared with under ``CLIVersionPolicy/sameBuild``.
    ///
    /// It is read from the Info.plist that the linker put into the executable
    /// (`CREATE_INFOPLIST_SECTION_IN_BINARY`). `Bundle.main` does not find that one when the tool
    /// was started through a symbolic link, which is how a tool inside an app gets into the
    /// `PATH`. Nil when the executable has none, or it lacks one of the two numbers.
    public static func ofRunningTool() -> CLIVersion? {
        let executable = (0..<_dyld_image_count()).lazy
            .compactMap { _dyld_get_image_header($0) }
            .first { $0.pointee.filetype == UInt32(MH_EXECUTE) }
        guard let executable else { return nil }
        // Every Mac this runs on is 64-bit.
        let header = UnsafeRawPointer(executable).assumingMemoryBound(to: mach_header_64.self)
        var size: UInt = 0
        guard let section = getsectiondata(header, "__TEXT", "__info_plist", &size) else { return nil }
        let data = Data(bytes: section, count: Int(size))
        let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        return info.flatMap(CLIVersion.init(info:))
    }
}

extension CLIVersion: CustomStringConvertible {
    /// Such as "1.2 (42)".
    public var description: String { "\(version) (\(build))" }
}
