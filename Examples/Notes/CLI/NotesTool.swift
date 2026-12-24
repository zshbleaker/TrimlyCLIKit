//
//  NotesTool.swift
//  notes
//
//  The command-line tool inside Notes.app.
//

import Foundation

@main
enum NotesTool {
    static func main() {
        switch Array(CommandLine.arguments.dropFirst()) {
        case ["--version"]:
            print(EmbeddedVersion.current ?? "unknown")
        case ["debug-images"]:
            LoadedImages.current().printJSON()
        default:
            FileHandle.standardError.write(Data("usage: notes --version\n".utf8))
            exit(EX_USAGE)
        }
    }
}
