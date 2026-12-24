//
//  DocumentationTests.swift
//  TrimlyCLIKitTests
//
//  What the README and the articles show has to be true: Swift is quoted from
//  `GettingStartedTests`, which compiles and runs, and messages are quoted from
//  the protocol samples, which are checked byte for byte.
//

import Foundation
import Testing

private let root: URL = {
    var url = URL(filePath: #filePath)
    for _ in 0..<4 { url.deleteLastPathComponent() }  // API, the target, Tests, the package
    return url
}()

private let catalog = "Sources/TrimlyCLIKit/TrimlyCLIKit.docc"

@Suite("Documentation")
struct DocumentationTests {
    static let documents = ["README.md"]
        + ((try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: catalog).path)) ?? [])
            .filter { $0.hasSuffix(".md") }.sorted().map { "\(catalog)/\($0)" }

    private static func text(_ path: String) throws -> String {
        try String(contentsOf: root.appending(path: path), encoding: .utf8)
    }

    /// The lines without their indentation, which differs between a block and its source.
    private static func lines(_ text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func blocks(of document: String, in language: String) throws -> [[String]] {
        var blocks: [[String]] = []
        var block: [String]?
        for line in try lines(text(document)) {
            if line == "```\(language)" {
                block = []
            } else if line == "```", let finished = block {
                blocks.append(finished)
                block = nil
            } else {
                block?.append(line)
            }
        }
        return blocks
    }

    @Test("Swift is quoted from GettingStartedTests", arguments: documents)
    func swiftIsCompiled(document: String) throws {
        let source = try Self.lines(Self.text("Tests/TrimlyCLIKitTests/API/GettingStartedTests.swift"))
        for block in try Self.blocks(of: document, in: "swift") {
            #expect(
                source.indices.contains { source[$0...].starts(with: block) },
                "\(document) shows code that is not in GettingStartedTests.swift:\n\(block.joined(separator: "\n"))"
            )
        }
    }

    @Test("messages are quoted from the protocol samples", arguments: documents)
    func messagesAreSamples(document: String) throws {
        let folder = "Tests/TrimlyCLIKitTests/Protocol/Samples"
        let samples = try FileManager.default.contentsOfDirectory(atPath: root.appending(path: folder).path)
            .map { try Self.text("\(folder)/\($0)").trimmingCharacters(in: .newlines) }
        for line in try Self.blocks(of: document, in: "json").joined() {
            #expect(samples.contains(line), "\(document) shows a message that is no sample:\n\(line)")
        }
    }

    @Test("the documents do show code and messages")
    func shows() throws {
        #expect(Self.documents.count == 7)
        #expect(try Self.documents.flatMap { try Self.blocks(of: $0, in: "swift") }.count >= 8)
        #expect(try !Self.documents.flatMap { try Self.blocks(of: $0, in: "json") }.isEmpty)
    }
}
