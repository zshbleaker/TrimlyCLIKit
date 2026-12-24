//
//  NotesMain.swift
//  Notes
//
//  The process entry. What has to be decided before SwiftUI builds its first
//  scene is decided here.
//

import SwiftUI

@main
enum NotesMain {
    static func main() {
        if CommandLine.arguments.contains(ImageReportLaunch.argument) {
            ImageReportLaunch.reportAndExit()
        }
        NotesApp.main()
    }
}
