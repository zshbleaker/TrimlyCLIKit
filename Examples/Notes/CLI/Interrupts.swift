//
//  Interrupts.swift
//  notes
//
//  Ctrl-C. The first one asks the command to stop and lets the tool hear how it
//  ended; the second one ends the tool at once, for when that takes too long.
//

import Foundation
import Synchronization

final class Interrupts: Sendable {
    private struct State {
        var count = 0
        /// What the command under way does about it, and what happens otherwise.
        var command: (@Sendable () -> Void)?
        var fallback: (@Sendable () -> Void)?

        var action: (@Sendable () -> Void)? { command ?? fallback }
    }

    private let state = Mutex(State())
    /// Kept so that it goes on delivering.
    private let source: any DispatchSourceSignal

    init() {
        // Ignored as a signal, delivered through the source instead.
        signal(SIGINT, SIG_IGN)
        source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
        source.setEventHandler { [weak self] in self?.interrupted() }
        source.activate()
    }

    /// What the first Ctrl-C does while a command has nothing better to do.
    func otherwise(_ action: @escaping @Sendable () -> Void) {
        set { $0.fallback = action }
    }

    /// What the first Ctrl-C does from now on.
    func whenInterrupted(_ action: @escaping @Sendable () -> Void) {
        set { $0.command = action }
    }

    /// Runs the action at once when the key has been pressed already.
    private func set(_ change: (inout sending State) -> Void) {
        let late = state.withLock { state in
            change(&state)
            return state.count > 0 ? state.action : nil
        }
        late?()
    }

    private func interrupted() {
        let (count, action) = state.withLock { state in
            state.count += 1
            return (state.count, state.action)
        }
        if count > 1 { _exit(ExitStatus.cancelled.rawValue) }
        action?()
    }
}
