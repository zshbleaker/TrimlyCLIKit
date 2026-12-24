//
//  InvisibleWindow.swift
//  Notes
//
//  Only in the build of Integration/process-test.py, which runs while somebody
//  works at this Mac: a window of the test app is real, but fully transparent
//  and lets clicks through.
//

#if NOTES_PROCESS_TEST
import AppKit
import SwiftUI

struct InvisibleWindow: NSViewRepresentable {
    private final class Probe: NSView {
        override func viewWillMove(toWindow window: NSWindow?) {
            super.viewWillMove(toWindow: window)
            guard let window else { return }
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            ProcessTestHooks.record("window")
        }
    }

    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ view: NSView, context: Context) {}
}
#endif
