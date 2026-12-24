import AppKit
import BobukUI
import SwiftUI
import TingCore
import XCTest
@testable import Ting

/// Settings › General › Keep search after closing: the one row of the setting, the pages that no longer
/// have one, and what the documentation says. A temporary config; no window is shown.
@MainActor
final class KeepSearchSettingsTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private var dir: URL!
    private var model: AppModel!

    override func setUp() async throws {
        _ = NSApplication.shared
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ting-keep-search-settings-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = ConfigStore(url: dir.appendingPathComponent("config.json"))
        var config = Config()
        config.lingva.enabled = true
        config.lingva.engine = .mock
        try store.write(config)
        model = AppModel(presentsWindows: false, store: store, hotkeys: HotkeyService(register: { _, _ in .active }))
        model.reload()
    }

    override func tearDown() async throws {
        model = nil
        try? FileManager.default.removeItem(at: dir)
    }

    private func text(_ path: String) throws -> String {
        try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)
    }

    /// The page laid out in a window that is never shown.
    private func page(_ page: SettingsPage) async throws -> (window: ChromeWindow, view: NSView) {
        let hosting = ChromeWindow.hosting(SettingsRoot(page: page).environment(model))
        let window = SettingsWindow.make(contentSize: NSSize(width: 1040, height: 1600))
        window.isReleasedWhenClosed = false
        window.setContent(hosting)
        hosting.setFrameSize(NSSize(width: 1040, height: 1600))
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        addTeardownBlock { @MainActor in window.close() }
        return (window, hosting)
    }

    /// PNG previews for a look at the pages, only with `TING_SETTINGS_PREVIEW_DIR`.
    private func savePreview(_ view: NSView, _ name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["TING_SETTINGS_PREVIEW_DIR"] else { return }
        let output = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: output.appendingPathComponent(name + ".png"))
    }

    private func steppers(_ view: NSView) -> [NSStepper] {
        ((view as? NSStepper).map { [$0] } ?? []) + view.subviews.flatMap { steppers($0) }
    }

    /// Clicks the stepper's up (1) or down (-1) arrow; false when it is at the end of its range.
    private func click(_ stepper: NSStepper, _ direction: Double) async throws -> Bool {
        let next = stepper.doubleValue + direction
        guard (stepper.minValue...stepper.maxValue).contains(next) else { return false }
        stepper.doubleValue = next
        XCTAssertTrue(stepper.sendAction(stepper.action, to: stepper.target))
        // SwiftUI gives the control its new range in its next update.
        try await Task.sleep(for: .milliseconds(50))
        return true
    }

    /// The steppers of a page that change `keepSearchFor`; it is 60 before and after.
    private func keepSearchSteppers(_ view: NSView) async throws -> [NSStepper] {
        model.update { $0.keepSearchFor = 60 }
        try await Task.sleep(for: .milliseconds(50))
        var found: [NSStepper] = []
        for stepper in steppers(view) {
            let direction: Double = stepper.maxValue > stepper.doubleValue ? 1 : -1
            guard try await click(stepper, direction), model.config.keepSearchFor != 60 else { continue }
            found.append(stepper)
            model.update { $0.keepSearchFor = 60 }
            try await Task.sleep(for: .milliseconds(50))
        }
        return found
    }

    // MARK: The row

    func testOnlyGeneralHasTheRow() async throws {
        for item in [SettingsPage.general, .activation, .lingva, .emojja, .clipbawd] {
            let (window, view) = try await page(item)
            XCTAssertFalse(window.isVisible)
            let count = try await keepSearchSteppers(view).count
            XCTAssertEqual(count, item == .general ? 1 : 0, item.title)
            try savePreview(view, "keep-search-\(item.rawValue)")
        }
        XCTAssertEqual(SettingsCatalog.search("keep search").map(\.id), ["keep-search"])
        XCTAssertEqual(SettingsCatalog.search(KeepSearchSection.title).map(\.page), [.general])
        for name in ["launcha", "lingva", "emojja", "clipbawd"] {
            XCTAssertTrue(SettingsCatalog.search(name).contains { $0.id == "keep-search" }, name)
        }
    }

    func testTheRowStepsByFiveFromOffTo180AndSaves() async throws {
        let (_, view) = try await page(.general)
        let found = try await keepSearchSteppers(view)
        let stepper = try XCTUnwrap(found.first)

        model.update { $0.keepSearchFor = 0 }
        try await Task.sleep(for: .milliseconds(50))
        let below = try await click(stepper, -1)
        XCTAssertFalse(below, "Off is the lowest")
        for expected in [5, 10] {
            let stepped = try await click(stepper, 1)
            XCTAssertTrue(stepped)
            XCTAssertEqual(model.config.keepSearchFor, expected)
        }
        XCTAssertEqual(try model.store.load().get().keepSearchFor, 10, "saved")

        model.update { $0.keepSearchFor = 175 }
        try await Task.sleep(for: .milliseconds(50))
        let last = try await click(stepper, 1)
        XCTAssertTrue(last)
        XCTAssertEqual(model.config.keepSearchFor, 180)
        let above = try await click(stepper, 1)
        XCTAssertFalse(above, "180 is the highest")
    }

    func testTheRowShowsOffOrSecondsAndNamesTheFourPanels() {
        XCTAssertEqual(KeepSearchSection.title, "Keep search after closing")
        XCTAssertEqual(KeepSearchSection.step, 5)
        XCTAssertEqual(KeepSearchSection.display(0), "Off")
        XCTAssertEqual(KeepSearchSection.display(5), "5 s")
        XCTAssertEqual(KeepSearchSection.display(180), "180 s")
        for phrase in ["launcha", "Lingva", "Emojja", "Clipbawd", "Esc", "⌘W", "Close", "Off always starts empty"] {
            XCTAssertTrue(KeepSearchSection.hint.contains(phrase), phrase)
        }
    }

    // MARK: What is gone, and the documentation

    func testTheOldControlsAreGone() throws {
        let lingva = try text("Sources/Ting/Settings/LingvaSettingsView.swift")
        for old in ["Forget the text", "forgetAfterMinutes", "forgetChoices"] { XCTAssertFalse(lingva.contains(old), old) }
        let settings = try FileManager.default.contentsOfDirectory(atPath: Self.root.appendingPathComponent("Sources/Ting/Settings").path)
            .map { try text("Sources/Ting/Settings/" + $0) }.joined()
        XCTAssertEqual(settings.components(separatedBy: "Keep search after closing\"").count, 2, "one row")
        XCTAssertFalse(settings.contains("launcha.keepSearchFor"))
    }

    func testTheConfigurationGuideDescribesTheRootKeyOnly() throws {
        let guide = try text("docs/CONFIGURING.md")
        for old in ["forgetAfterMinutes", "launcha.keepSearchFor", "Settings › launcha › Keep", "\"windows\": true, \"keepSearchFor\""] {
            XCTAssertFalse(guide.contains(old), old)
        }
        let start = try XCTUnwrap(guide.range(of: "\n### Keep search after closing\n")).upperBound
        let section = String(guide[start..<(try XCTUnwrap(guide.range(of: "\n### ", range: start..<guide.endIndex)).lowerBound)])
        for phrase in ["launcha, Lingva, Emojja and Clipbawd", "Settings › General › Keep search after closing", "The default `0` is off",
                       "less than that time", "`Esc`, `⌘W`, **Close**", "A wake, an unlock", "never written to disk", "Chatta"] {
            XCTAssertTrue(section.contains(phrase), phrase)
        }
        // The example is a config that Ting reads.
        let example = try XCTUnwrap(section.components(separatedBy: "```json\n").last?.components(separatedBy: "```").first)
        XCTAssertEqual(try ConfigCodec.decode(Data(example.utf8)).keepSearchFor, 60)
    }

    func testTheReleaseNotesTellWhatChangesForLingva() throws {
        // The release Ticket moves the entry to the notes of the release that ships it.
        let folder = Self.root.appendingPathComponent("docs/releases")
        let notes = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".md") }
            .map { try text("docs/releases/" + $0) }.first { $0.contains("`keepSearchFor` at the root") }
        let found = try XCTUnwrap(notes)
        for phrase in ["Settings › General › Keep search after closing", "launcha, Lingva, Emojja and Clipbawd", "#79, #132", "@pavel-alay",
                       "By default it now clears both as soon as it closes", "`Esc` always clears them", "for up to 180 seconds"] {
            XCTAssertTrue(found.contains(phrase), phrase)
        }
        XCTAssertFalse(found.contains("launcha.keepSearchFor"))
    }
}
