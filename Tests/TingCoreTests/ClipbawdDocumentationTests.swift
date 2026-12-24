import Foundation
import Testing
import TingCore

/// What the documents, the sources and the contributor records say about the source of a calculation (#138).
@Suite struct ClipbawdDocumentationTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func text(_ path: String) throws -> String {
        try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)
    }

    /// One line, so that a wrapped line or a comment mark does not hide a phrase.
    private func flat(_ text: String) -> String {
        text.replacingOccurrences(of: "///", with: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The doc comment directly above a declaration.
    private func comment(above declaration: String, in path: String) throws -> String {
        let source = try text(path)
        let end = try #require(source.range(of: declaration), "\(path): \(declaration)").lowerBound
        let lines = source[..<end].split(separator: "\n", omittingEmptySubsequences: false).dropLast()
            .reversed().prefix { $0.trimmingCharacters(in: .whitespaces).hasPrefix("///") }
        return flat(lines.reversed().joined(separator: "\n"))
    }

    @Test func securityPolicyExplainsCalculationSources() throws {
        let policy = try text("SECURITY.md")
        let item = try #require(policy.components(separatedBy: "\n- ").first { $0.hasPrefix("The source of a calculator or converter result") })
        let section = flat(item)
        for phrase in ["is the expression you typed, such as `1 mi to km`, not the app in front",
                       "keeps it as long as the history item",
                       "in memory by default, and in the unencrypted archive on disk when **Keep history between launches** is on",
                       "removing the item, Clear History or disabling Clipbawd removes it",
                       "An excluded app or a private browser window in front does not suppress such a result",
                       "the value and the expression come from launcha, not from that app or window",
                       "Secure Keyboard Entry and ignored prefixes of the value still apply",
                       "While Clipbawd is off, the expression is not kept"] {
            #expect(section.contains(phrase), "SECURITY.md: \(phrase)")
        }
    }

    @Test func sourceCommentsAgree() throws {
        let copy = try comment(above: "    func copyValue(", in: "Sources/Ting/Model/AppModel.swift")
        for phrase in ["While Clipbawd runs", "the expression with the value as its source",
                       "an excluded app or a private browser window in front does not suppress it",
                       "also on disk when history is kept between launches"] {
            #expect(copy.contains(phrase), "copyValue: \(phrase)")
        }
        #expect(!copy.contains("agent prompt"))
        let source = try comment(above: "    public var source: ClipSource?\n    public var firstCopied",
                                 in: "Sources/TingCore/Clipbawd.swift")
        for phrase in ["the app in front, or the expression of a launcha calculation", "archived with the item"] {
            #expect(source.contains(phrase), "ClipEntry.source: \(phrase)")
        }
    }

    /// After the release the notes move from `unreleased.md` into `v<version>.md`.
    @Test func releaseNotesCreditTheAuthor() throws {
        let notes = try FileManager.default
            .contentsOfDirectory(at: Self.root.appendingPathComponent("docs/releases"), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "md" }
            .map { try String(contentsOf: $0, encoding: .utf8) }
            .filter { $0.contains("#138") }
        #expect(notes.count == 1)
        let lines = try #require(notes.first).split(separator: "\n").filter { $0.contains("#138") }
        #expect(lines.contains { $0.contains("@pavel-alay") && $0.contains("expression as the source") })
    }

    @Test func bothContributorRecordsDescribeTheSameContribution() throws {
        let contribution = "the expression as the source of a calculation in Clipbawd"
        let rows = try text("CONTRIBUTORS.md").split(separator: "\n").filter { $0.contains("pavel-alay") }
        #expect(rows.count == 1)
        #expect(rows.first?.contains("\(contribution) (#138)") == true)
        let entries = Contributors.all.filter { $0.login == "pavel-alay" }
        #expect(entries.count == 1)
        #expect(entries.first?.contributions.contains(contribution) == true)
        #expect(try text("Sources/TingCore/Contributors.swift").contains("#138"))
    }
}
