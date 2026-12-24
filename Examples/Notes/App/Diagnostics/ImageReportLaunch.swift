//
//  ImageReportLaunch.swift
//  Notes
//
//  Part of the packaging test, not of the example: an app started with this
//  argument prints which TrimlyCLIKit it loaded and exits before any window.
//

import Foundation

enum ImageReportLaunch {
    static let argument = "--debug-images"

    static func reportAndExit() -> Never {
        LoadedImages.current().printJSON()
        exit(EXIT_SUCCESS)
    }
}
