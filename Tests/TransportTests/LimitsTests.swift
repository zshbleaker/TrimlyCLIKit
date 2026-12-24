//
//  LimitsTests.swift
//  TransportTests
//
//  The numbers, written down a second time. An app and a tool of different builds can
//  meet, and what one of them sends or waits for has to suit the other, so none of these
//  changes by accident.
//

import Testing
@testable import TrimlyCLIKit

@Suite("Limits")
struct LimitsTests {
    @Test func sizes() {
        let sizes: [(String, Int, Int)] = [
            ("maximumPayload", Limits.maximumPayload, 1_048_576),
            ("headerLength", Limits.headerLength, 4),
            ("maximumDepth", Limits.maximumDepth, 32),
            ("maximumBufferedBytes", Limits.maximumBufferedBytes, 2_097_160),
            ("readChunk", Limits.readChunk, 65_536),
            ("listenBacklog", Int(Limits.listenBacklog), 128),
            ("maximumSocketPathBytes", Limits.maximumSocketPathBytes, 103),
            ("maximumConnections", Limits.maximumConnections, 16),
            ("maximumCommandNameBytes", Limits.maximumCommandNameBytes, 100),
        ]
        for (name, value, expected) in sizes { #expect(value == expected, "\(name)") }
    }

    @Test func times() {
        let times: [(String, Duration, Duration)] = [
            ("sendTimeout", Limits.sendTimeout, .seconds(30)),
            ("acceptBackOff", Limits.acceptBackOff, .milliseconds(100)),
            ("lockPollInterval", Limits.lockPollInterval, .milliseconds(50)),
            ("startupTimeout", Limits.startupTimeout, .seconds(30)),
            ("startupTimeout of a policy", LaunchPolicy().startupTimeout, Limits.startupTimeout),
            ("startupPollInterval", Limits.startupPollInterval, .milliseconds(100)),
            ("openRetryDelay", Limits.openRetryDelay, .milliseconds(500)),
            ("ownerPollInterval", Limits.ownerPollInterval, .seconds(2)),
            ("ownerRetryInterval", Limits.ownerRetryInterval, .seconds(10)),
            ("welcomeTimeout", Limits.welcomeTimeout, .seconds(2)),
            ("replyTimeout", Limits.replyTimeout, .seconds(60)),
            ("refusalGrace", Limits.refusalGrace, .milliseconds(500)),
            ("helloTimeout", Limits.helloTimeout, .seconds(5)),
            ("requestTimeout", Limits.requestTimeout, .seconds(30)),
            ("peerWatchLimit", Limits.peerWatchLimit, .seconds(604_800)),
            ("stalledWriteLimit", Limits.stalledWriteLimit, .seconds(30)),
        ]
        for (name, value, expected) in times { #expect(value == expected, "\(name)") }
    }
}
