import AppKit
import XCTest
import TingCore
@testable import Ting

/// The README, Settings and accessibility help say what Lingva's keys do and what leaves the Mac (PR #129).
@MainActor
final class LingvaDocumentationTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func text(_ path: String) throws -> String {
        try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)
    }

    /// The text after `start` up to `end`.
    private func part(of text: String, from start: String, to end: String) throws -> String {
        let from = try XCTUnwrap(text.range(of: start), "no \(start)")
        let to = try XCTUnwrap(text.range(of: end, range: from.upperBound..<text.endIndex), "no \(end) after \(start)")
        return String(text[from.upperBound..<to.lowerBound])
    }

    private func assert(_ text: String, says phrases: [String], file: StaticString = #filePath, line: UInt = #line) {
        for phrase in phrases {
            XCTAssertTrue(text.localizedCaseInsensitiveContains(phrase), "missing: \(phrase)", file: file, line: line)
        }
    }

    func testReadmePrivacySectionTellsWhatLingvaSends() throws {
        let section = try part(of: try text("README.md"), from: "\n## Privacy and permissions\n", to: "\n## ")
        let lingva = try XCTUnwrap(section.components(separatedBy: "\n\n").first { $0.hasPrefix("Lingva ") || $0.hasPrefix("\nLingva ") })
        assert(lingva, says: ["off until you turn on", "DeepL", "Google", "automatically sends the text", "after each pause in typing",
                              "Synonyms of a single word send extra requests", "**Apple** (macOS 26 or later) translates on this Mac",
                              "API keys are stored in the Keychain"])
    }

    func testSettingsTellsWhatTheSelectedServiceGetsBesideTranslateWith() throws {
        for engine in [LingvaSettings.Engine.deepl, .google] {
            assert(try XCTUnwrap(engine.privacyNote),
                   says: ["After each typing pause", "automatically sends the text to \(engine.title)", "Synonyms", "extra requests",
                          "stored in the Keychain", "Apple translates on this Mac"])
        }
        XCTAssertNil(LingvaSettings.Engine.apple.privacyNote, "Apple has its own note")

        let view = try text("Sources/Ting/Settings/LingvaSettingsView.swift")
        let below = try part(of: view, from: "Picker(\"Translate with\"", to: "SettingsSectionTitle(\"Engine\")")
        assert(below, says: ["note(privacy)", "Translates on this Mac, no key."])
        let privacy = try XCTUnwrap(below.range(of: "engine.privacyNote")).lowerBound
        XCTAssertLessThan(privacy, try XCTUnwrap(below.range(of: "SecureField(")).lowerBound, "above the key field, next to the choice")
    }

    /// The sidebar list of the README is the sidebar.
    func testReadmeListsTheSettingsSidebar() throws {
        let use = try part(of: try text("README.md"), from: "\n## Use\n", to: "\n## ")
        let list = try part(of: use, from: "with a permanent sidebar for ", to: ". ")
        XCTAssertEqual(list.replacingOccurrences(of: " and Advanced", with: ", Advanced").components(separatedBy: ", "),
                       SettingsPage.allCases.map(\.title))
        XCTAssertTrue(list.contains("Lingva"))
    }

    func testEveryDescriptionOfReturnSaysPasteAndOfCommandReturnCopy() throws {
        let field = try XCTUnwrap(inputField())
        assert(try XCTUnwrap(field.accessibilityHelp()),
               says: ["Return pastes into the previously active app", "Command-Return copies"])

        let actions = PanelActions.lingva(.init(hasText: true))
        XCTAssertEqual(actions.first { $0.id == .paste }?.keys, "↩")
        XCTAssertEqual(actions.first { $0.id == .copy }?.keys, "⌘↩")

        let use = try part(of: try text("README.md"), from: "- **Lingva:**", to: "\n- **")
        assert(use, says: ["`↩` pastes a row into the app in front", "`⌘↩` copies it"])
        assert(try text("docs/CONFIGURING.md"), says: ["↩ pastes it into the app that was in front and ⌘↩ copies it"])

        let controller = try text("Sources/Ting/Lingva/LingvaController.swift")
        assert(controller, says: ["↩ pastes the chosen row into it; ⌘↩ copies the row", "↩ pastes into it (⌘↩ only copies)"])
        XCTAssertFalse(controller.contains("↩ or ⌘↩ pastes"))
    }

    func testBothContributorListsCreditLingva() throws {
        let row = try XCTUnwrap(try text("CONTRIBUTORS.md").components(separatedBy: "\n")
            .first { $0.contains("(https://github.com/pavel-alay)") })
        assert(row, says: ["the Lingva translator (#129)"])
        assert(try XCTUnwrap(Contributors.all.first { $0.login == "pavel-alay" }).contributions, says: ["the Lingva translator"])
    }

    /// The field of a panel that is built, not shown.
    private func inputField() -> NSTextField? {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ting-lingva-docs-" + UUID().uuidString)
        let panel = LingvaController(presentsWindow: false, configFolder: folder).makePanel()
        panel.contentView?.layoutSubtreeIfNeeded()
        func find(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.delegate is LingvaInputField.Coordinator { return field }
            return view.subviews.lazy.compactMap(find).first
        }
        return panel.contentView.flatMap(find)
    }
}
