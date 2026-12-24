import Foundation
import Testing
import TingCore

/// What the documents, the sources and the contributor records say about the final micro-app toast (#136).
@Suite struct Toast136DocumentationTests {
    private func text(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// One line, so that a wrapped line of a document does not hide a phrase.
    private func flat(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    @Test func readmeExplainsTheEndOfARun() throws {
        let readme = flat(try text("README.md"))
        for phrase in ["held back only while that spinner is on screen",
                       "however long it worked",
                       "Warnings and errors can show next to this final toast",
                       "**Settings › Micro-apps › Keep final toast on screen**",
                       "0–30 seconds, 3 by default",
                       "at your next pointer movement, click or key press",
                       "**Off** (0) shows no final toast",
                       "A copy you make by hand in a micro-app panel always shows an ordinary **Copied** toast",
                       "a banner notification only for a `notify` step"] {
            #expect(readme.contains(phrase), "README.md: \(phrase)")
        }
        #expect(!readme.contains("A longer run sends one system notification"))
        #expect(!readme.contains("if it worked for 3 seconds or less"))
    }

    @Test func formatExplainsTheEndOfARun() throws {
        let document = try text("docs/micro-apps/FORMAT.md")
        let start = try #require(document.range(of: "\n## How a run ends\n"))
        let end = try #require(document.range(of: "\n## ", range: start.upperBound..<document.endIndex))
        let section = flat(String(document[start.upperBound..<end.lowerBound]))
        for phrase in ["not on how long the run took",
                       "While the spinner of `running_panel: toast` is on screen, Ting's other short notifications are held back",
                       "The `✓` holds nothing back: warnings and errors show next to it",
                       "`microApps.keepToastsFor`",
                       "0–30, 3 by default",
                       "next pointer movement, click or key press",
                       "**Zero** shows none of these final toasts",
                       "a copy the person makes by hand in a panel",
                       "A banner notification comes only from a `notify` step"] {
            #expect(section.contains(phrase), "FORMAT.md: \(phrase)")
        }
        #expect(!document.contains("hides after three seconds"))
        #expect(document.contains("(#how-a-run-ends)"))
    }

    @Test func obsoleteCutoffCommentsAreGone() throws {
        let controller = try text("Sources/Ting/Micro/MicroAppFlowController.swift")
        for old in ["The execution time starts here", "completionToastLimit", "notifyCompletion", "executionTime"] {
            #expect(!controller.contains(old), "MicroAppFlowController.swift: \(old)")
        }
        let tests = try text("Tests/TingServiceTests/MicroAppInteractionFlowTests.swift")
        for old in ["A clock that stands still", "flow.clock", "FakeClock"] {
            #expect(!tests.contains(old), "MicroAppInteractionFlowTests.swift: \(old)")
        }
    }

    /// After the release the notes move from `unreleased.md` into `v<version>.md`.
    @Test func releaseNotesCreditTheSettingAndTheFix() throws {
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/releases")
        let notes = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "md" }
            .map { try String(contentsOf: $0, encoding: .utf8) }
            .filter { $0.contains("#136") }
        #expect(notes.count == 1)
        let lines = try #require(notes.first).split(separator: "\n").filter { $0.contains("#136") && $0.contains("@pavel-alay") }
        #expect(lines.contains { $0.contains("microApps.keepToastsFor") })
        #expect(lines.contains { $0.contains("Warnings and errors no longer get lost") })
    }

    @Test func bothContributorRecordsDescribeTheSameContribution() throws {
        let contribution = "how long final micro-app toasts stay, with banners only from notify steps"
        let rows = try text("CONTRIBUTORS.md").split(separator: "\n").filter { $0.contains("pavel-alay") }
        #expect(rows.count == 1)
        #expect(rows.first?.contains("\(contribution) (#136)") == true)
        let entry = try #require(Contributors.all.first { $0.login == "pavel-alay" })
        #expect(entry.contributions.contains(contribution))
        #expect(try text("Sources/TingCore/Contributors.swift").contains("#136"))
    }
}
