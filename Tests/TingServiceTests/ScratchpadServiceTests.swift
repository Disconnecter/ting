import AppKit
import BobukSystem
import BobukUI
import XCTest
import TingCore
@testable import Ting

/// Scratchpad on temporary files; no window is shown and no app is activated.
@MainActor
final class ScratchpadServiceTests: XCTestCase {
    private var folder: URL!
    private var url: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("scratchpad-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        url = folder.appendingPathComponent("scratchpad.md")
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private final class Recorder: HotkeyRecordingOwner { func cancel() {} }

    private func disk() -> String? { try? String(contentsOf: url, encoding: .utf8) }
    private func put(_ text: String) throws { try Data(text.utf8).write(to: url, options: .atomic) }
    private func others() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.contains("other version") }
    }
    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), what)
    }

    private func theme(_ appearance: AppearanceChoice = .dark) -> ThemeStore {
        ThemeStore(defaults: UserDefaults(suiteName: "io.bobuk.ting.tests." + UUID().uuidString)!,
                   defaultAppearance: appearance, appliesToApplication: false)
    }
    private func controller(_ theme: ThemeStore? = nil, onFontSize: @escaping (Double) -> Void = { _ in }) -> ScratchpadController {
        ScratchpadController(url: url, theme: theme ?? self.theme(), presentsWindow: false, onFontSize: onFontSize)
    }
    private func type(_ text: String, in pad: ScratchpadController) throws {
        let view = try XCTUnwrap(pad.page?.textView)
        view.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    // MARK: File

    func testTheFileIsBesideTheConfig() {
        let home = URL(fileURLWithPath: "/Users/me")
        XCTAssertEqual(ScratchpadFile.url(configURL: home.appendingPathComponent(".config/ting/config.json"), home: home).path,
                       "/Users/me/.config/ting/scratchpad.md")
        XCTAssertEqual(ScratchpadFile.url(configURL: URL(fileURLWithPath: "/tmp/x/a.json"), home: home).path,
                       "/tmp/x/a.json.scratchpad.md")
    }

    func testNothingIsWrittenUntilThereIsText() throws {
        let file = ScratchpadFile(url: url)
        file.start()
        file.stop()
        XCTAssertNil(disk())
        file.start()
        file.edit("note")
        XCTAssertTrue(file.flush())
        XCTAssertEqual(disk(), "note")
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        file.stop()
    }

    func testTypingIsSavedAfterAPause() async throws {
        let file = ScratchpadFile(url: url, delay: 0.05)
        file.start()
        file.edit("a")
        file.edit("ab")
        XCTAssertNil(disk())
        try await wait("saved") { disk() == "ab" }
        file.stop()
    }

    func testAnEditElsewhereShowsInTheOpenWindow() async throws {
        try put("one")
        let pad = controller()
        pad.open()
        XCTAssertEqual(pad.page?.textView.string, "one")
        try put("two")
        try await wait("external edit") { pad.page?.textView.string == "two" }
        XCTAssertEqual(try others(), [])
        pad.close()
    }

    func testBothVersionsStayWhenBothSidesChanged() throws {
        try put("base")
        let file = ScratchpadFile(url: url, delay: 60)
        file.start()
        file.edit("mine")
        try put("theirs")
        file.reload()
        XCTAssertEqual(disk(), "mine")
        XCTAssertEqual(file.text, "mine")
        let other = try XCTUnwrap(try others().first)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent(other), encoding: .utf8), "theirs")
        file.stop()
        XCTAssertEqual(try others().count, 1)
    }

    func testAFileThatIsNotTextIsNeverWrittenOver() throws {
        let bytes = Data([0xFF, 0xFE, 0x00, 0xD8])
        try bytes.write(to: url)
        let pad = controller()
        pad.open()
        XCTAssertEqual(pad.page?.textView.isEditable, false)
        XCTAssertEqual(pad.page?.notice.isHidden, false)
        pad.file.edit("typed")
        XCTAssertTrue(pad.file.flush())
        XCTAssertNotNil(pad.file.problem)
        XCTAssertEqual(pad.page?.notice.isHidden, false)
        pad.close()
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        try put("text again")
        pad.open()
        XCTAssertEqual(pad.page?.textView.string, "text again")
        XCTAssertEqual(pad.page?.textView.isEditable, true)
        XCTAssertEqual(pad.page?.notice.isHidden, true)
        pad.close()
    }

    func testAFailedSaveKeepsTheTextAndIsTriedAgain() throws {
        try put("old")
        let pad = controller()
        var failure: String?
        pad.onSaveFailed = { failure = $0 }
        pad.open()
        try type("!", in: pad)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        pad.close()
        XCTAssertNotNil(failure)
        XCTAssertTrue(pad.file.hasUnsavedText)
        XCTAssertEqual(disk(), "old")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        pad.open()
        XCTAssertEqual(disk(), "old!")
        XCTAssertNil(pad.file.problem)
        pad.close()
    }

    /// The window after a save that failed in a read-only folder; the folder stays read-only.
    private func padWithAFailedSave() throws -> ScratchpadController {
        try put("old")
        let pad = controller()
        pad.open()
        try type("!", in: pad)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        XCTAssertFalse(pad.file.flush())
        XCTAssertEqual(pad.file.problem?.hasPrefix("Not saved: "), true)
        XCTAssertEqual(pad.page?.notice.isHidden, false)
        // The file did not change, but there is unsaved text: the error stays.
        pad.file.reload()
        XCTAssertNotNil(pad.file.problem)
        return pad
    }

    func testUndoneEditsClearTheSaveError() throws {
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        for again in [{ XCTAssertTrue($0.flush()) }, { $0.reload() }] as [(ScratchpadFile) -> Void] {
            let pad = try padWithAFailedSave()
            pad.page?.textView.undoManager?.undo()
            XCTAssertEqual(pad.page?.textView.string, "old")
            XCTAssertFalse(pad.file.hasUnsavedText)
            again(pad.file)
            XCTAssertNil(pad.file.problem)
            XCTAssertEqual(pad.page?.notice.isHidden, true)
            XCTAssertEqual(disk(), "old")
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            pad.close()
        }
    }

    func testUndoneEditsShowWhatAnotherProgramWroteMeanwhile() throws {
        let pad = try padWithAFailedSave()
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        pad.page?.textView.undoManager?.undo()
        try put("theirs")
        XCTAssertTrue(pad.file.flush())
        XCTAssertNil(pad.file.problem)
        XCTAssertEqual(pad.page?.textView.string, "theirs")
        XCTAssertEqual(disk(), "theirs")
        pad.close()
    }

    func testASymlinkStaysALink() throws {
        let real = folder.appendingPathComponent("real.md")
        try Data("a".utf8).write(to: real)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: real)
        let file = ScratchpadFile(url: url)
        file.start()
        file.edit("b")
        file.stop()
        XCTAssertEqual(try String(contentsOf: real, encoding: .utf8), "b")
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: url.path))
    }

    // MARK: Window

    func testClosingSavesAndKeepsTheCaretAndUndo() throws {
        try put("hello")
        let pad = controller()
        pad.open()
        let view = try XCTUnwrap(pad.page?.textView)
        XCTAssertEqual(view.selectedRange(), NSRange(location: 5, length: 0))
        view.setSelectedRange(NSRange(location: 0, length: 0))
        try type("Oh, ", in: pad)
        view.cancelOperation(nil) // Esc
        XCTAssertFalse(pad.isOpen)
        XCTAssertEqual(disk(), "Oh, hello")
        pad.toggle()
        XCTAssertTrue(pad.isOpen)
        XCTAssertTrue(pad.page?.textView === view)
        XCTAssertEqual(view.selectedRange(), NSRange(location: 4, length: 0))
        view.undoManager?.undo()
        XCTAssertEqual(view.string, "hello")
        pad.toggle()
        XCTAssertFalse(pad.isOpen)
        XCTAssertEqual(disk(), "hello")
    }

    func testStyleFollowsTheSettingsAndTheTheme() throws {
        let theme = theme(.dark)
        let pad = controller(theme)
        pad.open()
        let page = try XCTUnwrap(pad.page), view = page.textView
        try type("text", in: pad)
        XCTAssertEqual(view.font?.pointSize, 17)
        XCTAssertEqual(view.backgroundColor, theme.tokens(dark: true).panelNSColor)
        var settings = ScratchpadSettings()
        settings.fontSize = 30
        settings.scheme = .reverse
        pad.configure(settings)
        XCTAssertEqual(view.font?.pointSize, 30)
        XCTAssertEqual(view.defaultParagraphStyle?.lineSpacing, 19)
        XCTAssertEqual(view.backgroundColor, theme.tokens(dark: false).panelNSColor)
        XCTAssertEqual(pad.window?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), .aqua)
        theme.appearance = .light
        XCTAssertEqual(view.backgroundColor, theme.tokens(dark: true).panelNSColor)
        XCTAssertEqual(view.string, "text")
        pad.close()
    }

    func testTheHeaderLooksLikeTheOtherWindows() throws {
        let theme = theme()
        let pad = controller(theme)
        pad.open()
        let window = try XCTUnwrap(pad.window)
        XCTAssertTrue(window.strip.showsTitle)
        XCTAssertEqual(window.strip.title, "Scratchpad")
        XCTAssertEqual(window.chromeStyle, theme.tokens(dark: true).chromeStyle())
        let content = try XCTUnwrap(window.contentView), page = try XCTUnwrap(pad.page)
        content.layoutSubtreeIfNeeded()
        XCTAssertFalse(window.separator.isHidden)
        XCTAssertEqual(window.separator.frame.height, ChromeMetrics.separatorHeight)
        XCTAssertEqual(window.separator.frame.width, content.bounds.width)
        XCTAssertNotEqual(window.chromeStyle.separator, page.textView.backgroundColor, "the line shows on the page")
        pad.close()
    }

    func testPaddingFollowsTheSettings() throws {
        let pad = controller()
        pad.open()
        try XCTUnwrap(pad.window?.contentView).layoutSubtreeIfNeeded()
        let view = try XCTUnwrap(pad.page?.textView)
        let automatic = view.textContainerInset
        XCTAssertGreaterThan(automatic.width, 60)
        var settings = ScratchpadSettings()
        settings.padding = 24
        pad.configure(settings)
        XCTAssertEqual(view.textContainerInset, NSSize(width: 24, height: 24))
        pad.configure(ScratchpadSettings())
        XCTAssertEqual(view.textContainerInset, automatic)
        pad.close()
    }

    func testFixedPaddingStaysWhenTheWindowIsResized() throws {
        // Overlay scrollers take no room; legacy ones do when the page scrolls.
        for style in [NSScroller.Style.overlay, .legacy] {
            let pad = controller()
            var settings = ScratchpadSettings()
            settings.padding = 120
            pad.configure(settings)
            pad.open()
            let window = try XCTUnwrap(pad.window), page = try XCTUnwrap(pad.page)
            func inset(_ width: CGFloat, _ height: CGFloat) throws -> NSSize {
                let size = NSSize(width: width, height: height)
                page.scrollView.scrollerStyle = style
                window.setContentSize(ChromeMetrics.windowSize(forBody: size))
                try XCTUnwrap(window.contentView).layoutSubtreeIfNeeded()
                XCTAssertEqual(page.scrollView.contentSize, size)
                XCTAssertEqual(page.textView.frame.size, size, "an empty page does not scroll")
                return page.textView.textContainerInset
            }
            XCTAssertEqual(try inset(1600, 900), NSSize(width: 120, height: 120))
            XCTAssertEqual(page.textView.textContainer?.size.width, 1600 - 2 * 120, "the lines fill the window")
            // The smallest window shows less padding, and the setting stays.
            XCTAssertEqual(try inset(260, 180), NSSize(width: 98, height: 58))
            XCTAssertEqual(pad.settings.padding, 120)
            XCTAssertEqual(page.settings.padding, 120)
            XCTAssertEqual(try inset(600, 600), NSSize(width: 120, height: 120))
            pad.close()
        }
    }

    func testTheNoticeNeverCoversTheText() throws {
        let pad = controller()
        pad.open()
        let content = try XCTUnwrap(pad.window?.contentView), page = try XCTUnwrap(pad.page)
        page.show(problem: String(repeating: "Not saved: the folder is not writable. ", count: 5), editable: true)
        content.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(page.notice.frame.height, 20, "the notice wraps")
        XCTAssertEqual(page.scrollView.frame.minY, page.notice.frame.maxY, accuracy: 0.5)
        XCTAssertEqual(page.scrollView.frame.maxY, page.bounds.maxY)
        page.show(problem: nil, editable: true)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(page.scrollView.frame, page.bounds)
        pad.close()
    }

    func testCommands() {
        XCTAssertEqual(ScratchpadWindow.command(latin: "=", flags: [.command, .shift]), .larger)
        XCTAssertEqual(ScratchpadWindow.command(latin: "-", flags: .command), .smaller)
        XCTAssertEqual(ScratchpadWindow.command(latin: "f", flags: .command), .find)
        XCTAssertNil(ScratchpadWindow.command(latin: "f", flags: []))
        XCTAssertNil(ScratchpadWindow.command(latin: "c", flags: .command))
        var size = 0.0
        let pad = controller(onFontSize: { size = $0 })
        pad.run(.larger)
        XCTAssertEqual(size, 18)
        pad.run(.standardSize)
        XCTAssertEqual(size, 17)
    }

    // MARK: Ting

    func testTheHotkeyTogglesAndNotesDoNotReloadTheConfig() async throws {
        var config = Config()
        config.scratchpad.hotkey = Hotkey(string: "f13")
        let configURL = folder.appendingPathComponent("config.json")
        try ConfigCodec.encode(config).write(to: configURL)
        let store = ConfigStore(url: configURL)
        let model = AppModel(presentsWindows: false, store: store, hotkeys: HotkeyService { _, _ in .active })
        model.reload()
        XCTAssertEqual(model.scratchpad.file.url.lastPathComponent, "config.json.scratchpad.md")
        model.hotkeyPressed(.scratchpad, at: 10)
        XCTAssertTrue(model.scratchpad.isOpen)
        model.hotkeyReleased(.scratchpad)
        model.hotkeyPressed(.scratchpad, at: 12)
        XCTAssertFalse(model.scratchpad.isOpen)

        var reloads = 0
        store.watch { reloads += 1 }
        try Data("note".utf8).write(to: model.scratchpad.file.url, options: .atomic)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(reloads, 0)
        config.scratchpad.fontSize = 20
        try ConfigCodec.encode(config).write(to: configURL, options: .atomic)
        try await wait("a changed config still reloads") { reloads > 0 }
    }

    func testTheQuitDialogOpensScratchpadWhileTingIsPausedOrRecordsAHotkey() throws {
        var config = Config()
        config.scratchpad.hotkey = Hotkey(string: "f13")
        let configURL = folder.appendingPathComponent("config.json")
        try ConfigCodec.encode(config).write(to: configURL)
        let model = AppModel(presentsWindows: false, store: ConfigStore(url: configURL), hotkeys: HotkeyService { _, _ in .active })
        model.reload()

        model.isPaused = true
        model.openScratchpad() // the menu item and launcha
        model.hotkeyPressed(.scratchpad, at: 10)
        model.hotkeyReleased(.scratchpad)
        XCTAssertFalse(model.scratchpad.isOpen)
        model.showUnsavedScratchpad()
        XCTAssertTrue(model.scratchpad.isOpen)
        XCTAssertTrue(model.isPaused)
        model.scratchpad.close()

        model.isPaused = false
        let recorder = Recorder()
        model.beginHotkeyRecording(recorder)
        XCTAssertTrue(model.isRecordingHotkey)
        model.openScratchpad()
        XCTAssertFalse(model.scratchpad.isOpen)
        model.showUnsavedScratchpad()
        XCTAssertTrue(model.scratchpad.isOpen)
        model.scratchpad.close()
        model.endHotkeyRecording(recorder)
    }

    /// `TING_SCRATCHPAD_SHOTS=<folder>` writes pictures of the window for a look by eye.
    func testPictures() throws {
        try put("Ideas for Sunday\n\n- call the plumber about the kitchen tap\n- buy coffee, milk and bread\n\nЗаметка: проверить, что длинная строка переносится по словам и поля остаются широкими.\n")
        for (scheme, name) in [(ScratchpadScheme.night, "night"), (.day, "day")] {
            let pad = controller()
            var settings = ScratchpadSettings()
            settings.scheme = scheme
            pad.configure(settings)
            pad.open()
            try XCTUnwrap(pad.window?.contentView).layoutSubtreeIfNeeded()
            let content = try XCTUnwrap(pad.page).textView
            let image = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: image)
            XCTAssertGreaterThan(try XCTUnwrap(pad.page).textView.textContainerInset.width, 60)
            if let shots = ProcessInfo.processInfo.environment["TING_SCRATCHPAD_SHOTS"] {
                try image.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: shots).appendingPathComponent("\(name).png"))
            }
            pad.close()
        }
    }
}
