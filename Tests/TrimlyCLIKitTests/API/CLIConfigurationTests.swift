//
//  CLIConfigurationTests.swift
//  TrimlyCLIKitTests
//
//  Where the two meet, and which build each of them is.
//

import Foundation
import Testing
@testable import TrimlyCLIKit

@Suite("Client and server configuration")
struct CLIConfigurationTests {
    /// Builds of an app that differ here cannot find each other.
    @Test func theMeetingPlaceDoesNotChange() throws {
        #expect(CLIConfiguration.notes().endpoint == EndpointConfiguration(
            appIdentifier: "com.example.notes", cliIdentifier: "com.example.notes.cli", groupSuffix: "Notes",
            directoryName: "CLI", socketName: "v1.sock", ownerLockName: "owner.lock",
            launchLockName: "launch.lock", launchTicketName: "launch-ticket.json", protocolMajor: 1
        ))
        try CLIConfiguration.notes().endpoint.validate()
    }

    @Test func aVersionNeedsBothNumbers() {
        #expect(CLIVersion(info: ["CFBundleShortVersionString": "1.2", "CFBundleVersion": "42"]) == .test)
        #expect(CLIVersion(info: ["CFBundleShortVersionString": "1.2"]) == nil)
        #expect(CLIVersion(info: ["CFBundleVersion": "42"]) == nil)
        #expect(CLIVersion.test.description == "1.2 (42)")
    }
}
