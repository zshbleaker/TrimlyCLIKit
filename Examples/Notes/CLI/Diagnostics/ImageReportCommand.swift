//
//  ImageReportCommand.swift
//  notes
//
//  Part of the packaging test, not of the example: prints which TrimlyCLIKit
//  this process loaded.
//

import Foundation

enum ImageReportCommand {
    static let arguments = ["debug-images"]

    static func run() -> Never {
        LoadedImages.current().printJSON()
        exit(EXIT_SUCCESS)
    }
}
