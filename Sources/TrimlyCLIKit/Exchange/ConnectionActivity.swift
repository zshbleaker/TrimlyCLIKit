//
//  ConnectionActivity.swift
//  TrimlyCLIKit
//
//  How many connections are open and when that last changed, for an app that was
//  started by its tool and leaves by itself when nobody needs it. The library
//  only counts: it never ends the app.
//

import Foundation
import Synchronization

/// The connections an app is serving. Can be read from any thread.
public final class ConnectionActivity: Sendable {
    private struct State {
        var open = 0
        var lastChange: Date
    }

    private let state: Mutex<State>
    private let now: @Sendable () -> Date

    init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
        state = Mutex(State(lastChange: now()))
    }

    /// Connections being served now. One counts until its handler has returned,
    /// even after the tool went away.
    public var openConnections: Int { state.withLock { $0.open } }

    /// When a connection was last opened or closed. Before the first one, when
    /// counting began.
    public var lastChange: Date { state.withLock { $0.lastChange } }

    /// Counts a connection in, unless `limit` are open already.
    func admit(limit: Int) -> Bool {
        state.withLock { state in
            guard state.open < limit else { return false }
            state.open += 1
            state.lastChange = now()
            return true
        }
    }

    func end() {
        state.withLock { state in
            state.open -= 1
            state.lastChange = now()
        }
    }
}
