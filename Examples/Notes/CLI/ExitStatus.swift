//
//  ExitStatus.swift
//  notes
//
//  One exit status for each stage at which a command can fail, so that a script
//  can tell them apart without reading text. The numbers are those of
//  sysexits.h where one fits.
//

import TrimlyCLIKit

enum ExitStatus: Int32 {
    case ok = 0
    /// The app said no.
    case remote = 1
    case usage = 64
    case notAvailable = 69
    case unexpected = 70
    case transport = 74
    case unreadable = 76
    case identity = 77
    case configuration = 78
    /// As a shell reports a command ended by Ctrl-C.
    case cancelled = 130

    init(_ stage: CLIError.Stage) {
        switch stage {
        case .configuration: self = .configuration
        case .identity: self = .identity
        case .launch: self = .notAvailable
        case .protocol: self = .unreadable
        case .transport: self = .transport
        case .remote: self = .remote
        case .cancelled: self = .cancelled
        @unknown default: self = .unexpected
        }
    }
}
