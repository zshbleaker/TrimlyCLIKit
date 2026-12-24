//
//  CommandLineSettings.swift
//  Notes
//
//  What the person allows. Only the app's own tool can reach the app, but a
//  signature says nothing about who runs that tool: a script or an agent can.
//  So writing is off until somebody turns it on here.
//

import Foundation
import Observation

@MainActor
@Observable
final class CommandLineSettings {
    private enum Key {
        static let isToolEnabled = "commandLineEnabled"
        static let allowsAdding = "commandLineMayAdd"
    }

    var isToolEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isToolEnabled, forKey: Key.isToolEnabled)
            onToolSwitched?(isToolEnabled)
        }
    }

    var allowsAdding: Bool {
        didSet { UserDefaults.standard.set(allowsAdding, forKey: Key.allowsAdding) }
    }

    /// For the service, which has a switch of its own.
    @ObservationIgnored var onToolSwitched: ((Bool) -> Void)?

    init() {
        isToolEnabled = UserDefaults.standard.object(forKey: Key.isToolEnabled) as? Bool ?? true
        allowsAdding = UserDefaults.standard.bool(forKey: Key.allowsAdding)
    }
}
