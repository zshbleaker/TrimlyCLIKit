//
//  PreparedHost.swift
//  TrimlyCLIKit
//
//  What an app has to know before it builds its first window: whether a tool
//  started it, and so whether to show that window at all.
//
//  The owner lock is tried first, and only the process that gets it reads the
//  launch ticket. A second copy of the app is an ordinary one, and the ticket
//  is not meant for it. The ticket only decides about the presentation, never
//  about a permission.
//

import Foundation
import Synchronization

/// How an app was started.
///
/// A later minor version may add cases, so a `switch` over them needs an
/// `@unknown default`.
#if hasAttribute(nonexhaustive)
@nonexhaustive
#endif
public enum LaunchMode: Equatable, Sendable {
    /// By a person, or by anything else than the tool.
    case interactive
    /// By the tool, which only needs the app to run. The app should show no window and
    /// no Dock icon until a person opens it.
    case background
}

/// The app's side of the endpoint, looked at once and early.
///
/// Call ``prepare(_:)`` first thing in `main`, before SwiftUI or AppKit builds a
/// window, and keep the result for as long as the app runs: it can hold the lock that
/// makes this process the one that serves.
public final class PreparedHost: Sendable {
    /// How this process was started. It does not change, also not when the process takes
    /// over the endpoint later.
    public let mode: LaunchMode
    /// This app, as ``CodeIdentity/canonicalPath(_:)`` spells it.
    public let appPath: String
    /// Why this process can never serve its tool, or nil when it can. Mostly an
    /// ``EndpointError``, such as the one of an app without a Team ID. The app is
    /// otherwise not affected.
    public let unavailabilityReason: (any Error)?
    /// Whether this process got the endpoint when it was prepared. If not, another copy
    /// of the app has it, and this one can take over when that quits.
    public let ownsEndpointAtLaunch: Bool

    /// Nil exactly when there is an `unavailabilityReason`.
    let endpoint: ResolvedEndpoint?
    private let ownerLock: Mutex<FileLock?>

    /// Finds the endpoint, tries to become its owner and takes the launch ticket. It
    /// never waits for another process, and never fails: without an endpoint the app is
    /// the app it always was.
    public static func prepare(_ configuration: EndpointConfiguration) -> PreparedHost {
        prepare(configuration, system: .live, now: Date())
    }

    static func prepare(_ configuration: EndpointConfiguration, system: EndpointSystem, now: Date) -> PreparedHost {
        let endpoint: ResolvedEndpoint
        do {
            endpoint = try ResolvedEndpoint.forApp(configuration, system: system)
        } catch {
            let app = system.mainBundle().path(percentEncoded: false)
            return PreparedHost(appPath: CodeIdentity.canonicalPath(app), unavailabilityReason: error)
        }
        // An error is not final: `EndpointOwner` tries again, and reports it.
        guard let lock = try? FileLock.tryAcquire(endpoint.ownerLockURL) else {
            return PreparedHost(endpoint: endpoint, ownerLock: nil, mode: .interactive)
        }
        let mode: LaunchMode = takeTicket(of: endpoint, now: now) ? .background : .interactive
        return PreparedHost(endpoint: endpoint, ownerLock: lock, mode: mode)
    }

    /// The owner lock, for the one caller that gets it: nil when another process has it,
    /// and from the second call on.
    func takeOwnerLock() -> FileLock? {
        ownerLock.withLock { lock in
            defer { lock = nil }
            return lock
        }
    }

    // MARK: Private

    private init(endpoint: ResolvedEndpoint, ownerLock: FileLock?, mode: LaunchMode) {
        self.mode = mode
        appPath = endpoint.appPath
        unavailabilityReason = nil
        ownsEndpointAtLaunch = ownerLock != nil
        self.endpoint = endpoint
        self.ownerLock = Mutex(ownerLock)
    }

    private init(appPath: String, unavailabilityReason: any Error) {
        mode = .interactive
        self.appPath = appPath
        self.unavailabilityReason = unavailabilityReason
        ownsEndpointAtLaunch = false
        endpoint = nil
        ownerLock = Mutex(nil)
    }

    /// Whether a waiting tool started this process. The ticket is deleted in any case:
    /// one that does not count now must not decide about the next start either.
    private static func takeTicket(of endpoint: ResolvedEndpoint, now: Date) -> Bool {
        defer { unlink(endpoint.launchTicketURL.path(percentEncoded: false)) }
        guard let ticket = LaunchTicket.read(from: endpoint.launchTicketURL) else { return false }
        return ticket.accepts(
            now: now,
            appPath: endpoint.appPath,
            protocolMajor: endpoint.configuration.protocolMajor,
            launchLockHeld: FileLock.isHeldElsewhere(endpoint.launchLockURL)
        )
    }
}
