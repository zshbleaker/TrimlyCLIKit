//
//  IdleExit.swift
//  Notes
//
//  A background app has no Dock icon and no menu to quit it, so it leaves by
//  itself once its tool stopped asking. Only an app that the tool started and
//  that no person has opened since: any other is quit by its person, not by a
//  timer. The library only counts connections; quitting is the app's business.
//

import AppKit
import TrimlyCLIKit

@MainActor
final class IdleExit {
    /// Long enough that a script running one command after another never waits
    /// for a new start in between.
    static let defaultLimit: Duration = .seconds(5 * 60)

    private let activity: ConnectionActivity
    private let limit: Duration
    private var task: Task<Void, Never>?

    init(activity: ConnectionActivity, after limit: Duration) {
        self.activity = activity
        self.limit = limit
    }

    func start() {
        let pause = min(limit / 4, .seconds(15))
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: pause)
                self?.quitIfIdle()
            }
        }
    }

    private func quitIfIdle() {
        // `.regular` means that a person opened it.
        guard NSApp.activationPolicy() == .accessory,
              activity.openConnections == 0,
              .seconds(Date().timeIntervalSince(activity.lastChange)) >= limit,
              !NSApp.windows.contains(where: \.isVisible)
        else { return }
        task?.cancel()
        // The same way out as Quit in the menu, so whatever saves on quit runs.
        NSApp.terminate(nil)
    }
}
