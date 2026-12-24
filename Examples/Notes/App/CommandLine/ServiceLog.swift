//
//  ServiceLog.swift
//  Notes
//
//  What happens to the service, for the log. An app's log can be read by others:
//  ids and kinds of errors only, never what a command carried.
//

import os
import TrimlyCLIKit

enum ServiceLog {
    private static let logger = Logger(subsystem: "Notes", category: "command-line")

    /// Called on any thread.
    static func write(_ event: CLIServerEvent) {
        let line = describe(event)
        logger.info("\(line, privacy: .public)")
        #if NOTES_PROCESS_TEST
        ProcessTestHooks.record(line)
        #endif
    }

    static func cannotServe(_ error: any Error) {
        logger.error("cannot serve: \(String(describing: error), privacy: .public)")
        #if NOTES_PROCESS_TEST
        ProcessTestHooks.record("cannot serve: \(error)")
        #endif
    }

    private static func describe(_ event: CLIServerEvent) -> String {
        switch event {
        case .service(let event): describe(event)
        case .commandFailed(let name, let request, _): "command \(name) failed, request \(request)"
        @unknown default: "an event of a newer library"
        }
    }

    private static func describe(_ event: ServerEvent) -> String {
        switch event {
        case .serving(let tookOver): "serving, tookOver=\(tookOver)"
        case .cannotServe(let error): "cannot serve: \(error)"
        case .peerRejected(let error): "peerRejected: \(error)"
        case .tooManyConnections: "tooManyConnections"
        case .connectionEnded(let stage, let error): "connectionEnded at \(stage): \(error)"
        case .cancelRequested(let request, _): "cancelRequested \(request)"
        case .replySent(let request, let replaced): "replySent \(request), replaced=\(replaced)"
        case .replyNotSent(let request, let error): "replyNotSent \(request): \(error)"
        @unknown default: "an event of a newer library"
        }
    }
}
