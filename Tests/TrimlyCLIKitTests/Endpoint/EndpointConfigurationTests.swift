import Testing
import TrimlyCLIKit

@Suite("Endpoint configuration")
struct EndpointConfigurationTests {
    @Test func aConfigurationOfOrdinaryNamesIsValid() throws {
        try EndpointConfiguration.notes().validate()
        try EndpointConfiguration.notes(groupSuffix: "com.example.notes-2", directoryName: ".cli_1").validate()
    }

    @Test(arguments: [
        "", ".", "..", "a/b", "../a", "a\\b", "a\"b", "a'b", "a\u{0}b", "a\nb", "a b", "a\u{7f}", "剪", "e\u{301}",
        "a\" or anchor apple", String(repeating: "a", count: 156),
    ])
    func aTextThatCouldLeaveItsPlaceIsRefusedInEveryField(_ text: String) {
        let configurations: [(EndpointConfiguration.Field, EndpointConfiguration)] = [
            (.appIdentifier, .notes(appIdentifier: text)),
            (.cliIdentifier, .notes(cliIdentifier: text)),
            (.groupSuffix, .notes(groupSuffix: text)),
            (.directoryName, .notes(directoryName: text)),
            (.socketName, .notes(socketName: text)),
            (.ownerLockName, .notes(ownerLockName: text)),
            (.launchLockName, .notes(launchLockName: text)),
            (.launchTicketName, .notes(launchTicketName: text)),
        ]
        for (field, configuration) in configurations {
            #expect(throws: EndpointError.invalidConfiguration(field)) { try configuration.validate() }
        }
    }

    @Test func twoFilesNeedTwoNamesOnAVolumeThatIgnoresCase() {
        #expect(throws: EndpointError.invalidConfiguration(.launchLockName)) {
            try EndpointConfiguration.notes(ownerLockName: "a.lock", launchLockName: "a.lock").validate()
        }
        #expect(throws: EndpointError.invalidConfiguration(.launchTicketName)) {
            try EndpointConfiguration.notes(socketName: "v1", launchTicketName: "V1").validate()
        }
    }

    @Test func aNegativeProtocolVersionIsRefused() {
        #expect(throws: EndpointError.invalidConfiguration(.protocolMajor)) {
            try EndpointConfiguration.notes(protocolMajor: -1).validate()
        }
    }
}
