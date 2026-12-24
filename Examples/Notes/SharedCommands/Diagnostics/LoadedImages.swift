//
//  LoadedImages.swift
//  Notes, compiled into the app and into the tool
//
//  Part of the packaging test, not of the example: which TrimlyCLIKit this
//  process loaded, asked of dyld from the inside. The test compares the answers
//  of the two processes.
//

import Foundation
import MachO
import TrimlyCLIKit

struct LoadedImages: Codable, Sendable {
    /// This process's executable.
    let executable: String
    /// The image that holds the library type this code was linked against. It is
    /// the executable itself if the library was linked statically.
    let library: String?
    /// Every loaded image with the library's file name. Two mean two copies.
    let images: [String]
    /// What a call into the library returned.
    let answer: String

    static func current() -> LoadedImages {
        LoadedImages(
            executable: executablePath(),
            library: imagePath(of: TransportError.self),
            images: (0..<_dyld_image_count())
                .compactMap { _dyld_get_image_name($0).map { String(cString: $0) } }
                .filter { ($0 as NSString).lastPathComponent == "TrimlyCLIKit" }
                .map(realPath),
            answer: TransportError.timeout.description
        )
    }

    func printJSON() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self) else { return }
        FileHandle.standardOutput.write(data + Data("\n".utf8))
    }

    /// From the kernel. Bundle.main knows only "notes" when the tool is started
    /// by that name through a link in the PATH.
    private static func executablePath() -> String {
        var buffer = [UInt8](repeating: 0, count: Int(4 * MAXPATHLEN))
        let length = proc_pidpath(getpid(), &buffer, UInt32(buffer.count))
        return realPath(String(decoding: buffer.prefix(Int(max(length, 0))), as: UTF8.self))
    }

    /// The metadata of a type that is not generic is static data of the image
    /// that defines the type.
    private static func imagePath(of type: Any.Type) -> String? {
        var info = Dl_info()
        guard dladdr(unsafeBitCast(type, to: UnsafeRawPointer.self), &info) != 0,
              let name = info.dli_fname
        else { return nil }
        return realPath(String(cString: name))
    }

    private static func realPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
