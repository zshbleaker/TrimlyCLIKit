import Darwin
import Foundation
import Testing
@testable import TrimlyCLIKit

@Suite("Code identity")
struct CodeIdentityTests {
    /// Both sides compare paths they got from different sources: the kernel, the
    /// system's list of running apps, a handshake, a ticket.
    @Test func everySpellingOfOnePathComesOutTheSame() throws {
        let directory = try TemporaryDirectory()
        let app = directory.url.appending(path: "Real/N\u{f6}tes.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        #expect(symlink("Real", directory.file("Link").path(percentEncoded: false)) == 0)

        let base = CodeIdentity.canonicalPath(directory.url.path(percentEncoded: false))
        let expected = CodeIdentity.canonicalPath(app.path(percentEncoded: false))
        #expect(expected == base + "/Real/N\u{f6}tes.app")
        var spellings = [
            base + "/Real/N\u{f6}tes.app/",
            base + "/Real/N\u{f6}tes.app//",
            base + "/Real/No\u{308}tes.app",
            base + "/Link/N\u{f6}tes.app/",
            base + "/Real/../Real/./N\u{f6}tes.app",
            "/private" + base + "/Real/N\u{f6}tes.app",
        ]
        let values = try app.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        if values.volumeSupportsCaseSensitiveNames == false {
            spellings.append(base + "/REAL/n\u{d6}tes.APP")
        }
        for spelling in spellings {
            #expect(CodeIdentity.canonicalPath(spelling) == expected, "\(spelling)")
        }
        #expect(CodeIdentity.canonicalPath(expected) == expected)
        #expect(CodeIdentity.canonicalPath(base + "/Real") != expected)
        #expect(CodeIdentity.canonicalPath("/") == "/")
    }

    @Test func theExecutableComesFromTheKernel() throws {
        let executable = try #require(CodeIdentity.executableURL())
        #expect(FileManager.default.isExecutableFile(atPath: executable.path(percentEncoded: false)))
    }

    @Test func onlyCapitalLettersAndDigitsMakeATeam() {
        #expect(CodeIdentity.isPlausibleTeam("ABCDE12345"))
        for team in ["", "abcde12345", "ABCDE 1234", "A\"B", "A.B", "../A", "ÀB", String(repeating: "A", count: 33)] {
            #expect(!CodeIdentity.isPlausibleTeam(team), "\(team)")
        }
    }
}
