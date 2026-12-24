import AppKit
import XCTest
import TingCore
import BobukUI
@testable import Ting

@MainActor
private final class FakePrivacy: ClipPrivacyChecking {
    /// Answers in the order the checks run; false when none is left.
    var answers: [Bool] = []
    var asked: [String] = []
    func isPrivate(_ check: ClipPrivateWindow.Check, pid: pid_t, bundleID: String) async -> Bool {
        asked.append(bundleID)
        return answers.isEmpty ? false : answers.removeFirst()
    }
}

@MainActor
final class ClipbawdServiceTests: XCTestCase {
    private var pasteboard: NSPasteboard!
    private var secure = false
    private static let editor = ClipboardMonitor.FrontApp(pid: 1, bundleID: "com.example.editor", name: "Editor")
    private var front: ClipboardMonitor.FrontApp? = editor
    private let privacy = FakePrivacy()

    override func setUp() async throws {
        pasteboard = NSPasteboard(name: NSPasteboard.Name("io.bobuk.ting.tests." + UUID().uuidString))
        secure = false
        front = Self.editor
    }

    override func tearDown() async throws {
        pasteboard.releaseGlobally()
    }

    private func makeMonitor() -> ClipboardMonitor {
        ClipboardMonitor(pasteboard: pasteboard, frontmost: { [unowned self] in front },
                         secureInput: { [unowned self] in secure }, privacy: privacy)
    }

    private func makeHistory() -> ClipbawdHistory {
        let history = ClipbawdHistory(monitor: makeMonitor(), pasteboard: pasteboard)
        history.configure(ClipbawdSettings())
        return history
    }

    /// An app model over `history`, with its config in a temporary folder.
    private func makeModel(_ history: ClipbawdHistory) -> AppModel {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ting-calculation-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return AppModel(presentsWindows: false, store: ConfigStore(url: directory.appendingPathComponent("config.json")),
                        clipbawd: history)
    }

    private func copy(_ text: String, extra: [String: Data] = [:]) {
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        for (type, data) in extra { item.setData(data, forType: NSPasteboard.PasteboardType(type)) }
        pasteboard.writeObjects([item])
    }

    func testRecordsStacksAndSkipsOwnWrites() throws {
        let history = makeHistory()
        defer { history.monitor.stop() }
        copy("first")
        history.monitor.poll()
        copy("second")
        history.monitor.poll()
        copy("first")
        history.monitor.poll()
        XCTAssertEqual(history.entries.map(\.title), ["first", "second"])
        XCTAssertEqual(history.entries[0].copyCount, 2)
        XCTAssertEqual(history.entries[0].source, ClipSource(bundleID: "com.example.editor", name: "Editor"))

        // Copy from the history: on the clipboard, moved up, not counted again.
        let second = try XCTUnwrap(history.entries.last?.id)
        XCTAssertTrue(history.copy(id: second))
        history.monitor.poll()
        XCTAssertEqual(pasteboard.string(forType: .string), "second")
        XCTAssertEqual(history.entries.map(\.title), ["second", "first"])
        XCTAssertEqual(history.entries[0].copyCount, 1)
    }

    func testCalculationIsRecordedWithItsExpressionAsSource() throws {
        let history = makeHistory()
        defer { history.monitor.stop() }
        var settings = ClipbawdSettings()
        settings.excludedApps = ["com.example.editor"]
        history.configure(settings)
        let model = makeModel(history)
        func calculate(_ value: String, _ expression: String) {
            model.copyValue(value, expression: expression, pasteboard: pasteboard)
        }

        // The app in front is excluded, but the value did not come from it.
        calculate("2", "1+1")
        history.monitor.poll()
        calculate("2", "4-2")
        history.monitor.poll()
        XCTAssertEqual(history.entries.map(\.title), ["2"])
        XCTAssertEqual(history.entries[0].copyCount, 2)
        XCTAssertEqual(history.entries[0].source, .calculation("4-2"))
        XCTAssertEqual(ClipFormat.symbol(history.entries[0]), "plus.forwardslash.minus")
        XCTAssertNotNil(NSImage(systemSymbolName: "plus.forwardslash.minus", accessibilityDescription: nil))
        // The preview shows the expression and offers no app for Never Keep from.
        XCTAssertNil(ClipFormat.excludableSource(history.entries[0]))
        XCTAssertEqual(ClipFormat.rows(history.entries[0]).first { $0.label == "Source" }?.value, "4-2")

        // Nor is a browser in front asked about a private window.
        front = .init(pid: 2, bundleID: "org.mozilla.firefox", name: "Firefox")
        privacy.answers = [true]
        calculate("1.609344", "1 mi to km")
        history.monitor.poll()
        XCTAssertTrue(privacy.asked.isEmpty)
        XCTAssertEqual(history.history.search("mi to km").map(\.title), ["1.609344"])

        // A copy that replaced the value before the poll belongs to the app in front.
        front = .init(pid: 3, bundleID: "com.example.notes", name: "Notes")
        calculate("9", "3*3")
        copy("from notes")
        history.monitor.poll()
        XCTAssertEqual(history.entries.first?.source?.name, "Notes")
        XCTAssertEqual(ClipFormat.excludableSource(try XCTUnwrap(history.entries.first))?.bundleID, "com.example.notes")
        XCTAssertNil(history.monitor.attributed)
        XCTAssertFalse(history.entries.contains { $0.title == "9" })
        XCTAssertEqual(ClipFormat.symbol(try XCTUnwrap(history.entries.first)), "text.alignleft")

        // The mark survives an archive; an archive without it still loads.
        let restored = try ClipHistory.decode(history.history.encoded())
        XCTAssertEqual(restored.search("4-2").first?.source, .calculation("4-2"))
        let old = try JSONDecoder().decode(ClipSource.self, from: Data(#"{"name":"Editor"}"#.utf8))
        XCTAssertEqual(old, ClipSource(bundleID: nil, name: "Editor"))
    }

    func testProtectiveFiltersApplyToCalculations() {
        let history = makeHistory()
        defer { history.monitor.stop() }
        let model = makeModel(history)
        var settings = ClipbawdSettings()
        settings.excludedApps = ["com.example.editor"]
        settings.ignoredPrefixes = ["4"]
        history.configure(settings)
        secure = true
        model.copyValue("2", expression: "1+1", pasteboard: pasteboard)
        history.monitor.poll()
        secure = false
        model.copyValue("42", expression: "6*7", pasteboard: pasteboard)
        history.monitor.poll()
        ClipboardQuiet.begin()
        model.copyValue("3", expression: "1+2", pasteboard: pasteboard)
        history.monitor.poll()
        ClipboardQuiet.end()
        // A copy that replaced the value before the poll has no exemption from the excluded app.
        model.copyValue("5", expression: "2+3", pasteboard: pasteboard)
        copy("from the excluded editor")
        history.monitor.poll()
        XCTAssertTrue(history.entries.isEmpty)
        XCTAssertNil(history.monitor.attributed)
    }

    /// The disk archive of a history with an app item and a calculation, and what the panel shows of it.
    func testArchiveKeepsCalculationAndAppSources() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ting-archive-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let disk = ClipHistoryDisk(directory: directory)
        let written = makeHistory()
        copy("1.609344")
        written.monitor.poll()
        makeModel(written).copyValue("2", expression: "1+1", pasteboard: pasteboard)
        written.monitor.poll()
        written.monitor.stop()
        try disk.save(written.history)

        var settings = ClipbawdSettings()
        settings.persistent = true
        let restored = ClipbawdHistory(monitor: makeMonitor(), pasteboard: pasteboard, directory: directory)
        defer { restored.monitor.stop() }
        restored.configure(settings)
        await restored.waitForStorage()
        XCTAssertEqual(restored.entries, written.entries)
        XCTAssertEqual(restored.entries.map(\.source), [.calculation("1+1"), ClipSource(bundleID: "com.example.editor", name: "Editor")])
        XCTAssertEqual(restored.entries.map(ClipFormat.symbol), ["plus.forwardslash.minus", "text.alignleft"])
        XCTAssertEqual(restored.entries.map { ClipFormat.excludableSource($0)?.name }, [nil, "Editor"])
    }

    /// The retained attribution itself is inspected: a kept expression would not show in the history.
    func testAttributionIsNotRetainedBeforeStart() {
        let monitor = makeMonitor()
        defer { monitor.stop() }
        copy("2")
        monitor.attribute(changeCount: pasteboard.changeCount, to: .calculation("1+1"))
        XCTAssertNil(monitor.attributed)
        monitor.start()
        XCTAssertNil(monitor.attributed)
    }

    func testAttributionIsNotRetainedAfterStopOrRestoredByRestart() {
        let monitor = makeMonitor()
        defer { monitor.stop() }
        var captured: [ClipCapture] = []
        monitor.onCapture = { captured.append($0) }
        monitor.start()
        copy("2")
        monitor.attribute(changeCount: pasteboard.changeCount, to: .calculation("1+1"))
        XCTAssertEqual(monitor.attributed?.source, .calculation("1+1"))
        monitor.stop()
        XCTAssertNil(monitor.attributed)

        // The count of the next copy: a kept attribution would claim it after the restart.
        copy("3")
        monitor.attribute(changeCount: pasteboard.changeCount + 1, to: .calculation("1+2"))
        XCTAssertNil(monitor.attributed)
        monitor.start()
        XCTAssertNil(monitor.attributed)
        copy("from the editor")
        monitor.poll()
        XCTAssertEqual(captured.map(\.text), ["from the editor"])
        XCTAssertEqual(captured.first?.source, ClipSource(bundleID: "com.example.editor", name: "Editor"))
    }

    func testCalculationLeavesNoExpressionWhileClipbawdIsOff() {
        let history = makeHistory()
        defer { history.monitor.stop() }
        let model = makeModel(history)
        var settings = ClipbawdSettings()
        settings.enabled = false
        history.configure(settings)
        model.copyValue("2", expression: "1+1", pasteboard: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "2")
        XCTAssertNil(history.monitor.attributed)
        settings.enabled = true
        history.configure(settings)
        history.monitor.poll()
        XCTAssertNil(history.monitor.attributed)
        XCTAssertTrue(history.entries.isEmpty)
    }

    func testPrivateContextsAreNotKept() async throws {
        let history = makeHistory()
        defer { history.monitor.stop() }
        copy("password", extra: [ClipboardTypes.concealed: Data()])
        history.monitor.poll()
        secure = true
        copy("typed in a password field")
        history.monitor.poll()
        XCTAssertTrue(history.entries.isEmpty)

        ClipboardQuiet.begin()
        secure = false
        copy("selection read by a micro-app")
        history.monitor.poll()
        ClipboardQuiet.end()
        XCTAssertTrue(history.entries.isEmpty)
    }

    func testRichTextAndRoundTrip() throws {
        let history = makeHistory()
        defer { history.monitor.stop() }
        let rtf = Data(#"{\rtf1\ansi Bold}"#.utf8)
        copy("Bold", extra: [ClipboardTypes.rtf: rtf])
        history.monitor.poll()
        let entry = try XCTUnwrap(history.entries.first)
        XCTAssertEqual(entry.content, .text("Bold", rich: true))
        pasteboard.clearContents()
        ClipboardWriter.write(entry, to: pasteboard)
        XCTAssertEqual(pasteboard.data(forType: .rtf), rtf)
        XCTAssertEqual(pasteboard.string(forType: .string), "Bold")
    }

    func testBrowserPrivateWindowIsAskedAndSkipped() async throws {
        let history = makeHistory()
        defer { history.monitor.stop() }
        front = ClipboardMonitor.FrontApp(pid: 2, bundleID: "org.mozilla.firefox", name: "Firefox")
        privacy.answers = [true, false]
        copy("private tab")
        history.monitor.poll()
        copy("normal tab")
        history.monitor.poll()
        for _ in 0..<50 where privacy.asked.count < 2 || history.entries.isEmpty { await Task.yield() }
        XCTAssertEqual(privacy.asked, ["org.mozilla.firefox", "org.mozilla.firefox"])
        XCTAssertEqual(history.entries.map(\.title), ["normal tab"])
    }

    func testPendingBrowserCaptureDoesNotReturnAfterDisable() async {
        let history = makeHistory()
        defer { history.monitor.stop() }
        front = ClipboardMonitor.FrontApp(pid: 2, bundleID: "org.mozilla.firefox", name: "Firefox")
        copy("must be forgotten")
        history.monitor.poll()
        var settings = ClipbawdSettings()
        settings.enabled = false
        history.configure(settings)
        settings.enabled = true
        history.configure(settings)
        for _ in 0..<50 { await Task.yield() }
        XCTAssertTrue(history.entries.isEmpty)
    }

    func testFilesAndImages() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ting-clip-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let a = folder.appendingPathComponent("a.txt")
        try Data("hello".utf8).write(to: a)

        // Reading file URLs from a pasteboard makes macOS log a sandbox line in tests, so the
        // strings are given directly.
        let (files, representations) = ClipboardMonitor.files([a.absoluteString, "https://example.org", folder.absoluteString])
        XCTAssertEqual(files.map(\.name), ["a.txt", folder.lastPathComponent])
        XCTAssertEqual(files.map(\.byteCount), [5, nil])
        XCTAssertEqual(representations.count, 2)

        let image = NSImage(size: NSSize(width: 3, height: 2), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
        let png = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))?
            .representation(using: .png, properties: [:]))
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        let info = try XCTUnwrap(ClipboardMonitor.read(pasteboard).image)
        XCTAssertEqual(info.format, "PNG")
        XCTAssertEqual(info.byteCount, png.count)
        XCTAssertGreaterThan(info.width, 0)
    }

    func testPreviewForCopiedPNGPreservesFileCopyAndFallsBackAfterRemoval() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Capture.PNG")
        let image = NSImage(size: NSSize(width: 12, height: 8), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: url)

        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        item.setData(png, forType: .png)
        let history = makeHistory()
        defer { history.monitor.stop() }
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        history.monitor.poll()
        let entry = try XCTUnwrap(history.entries.first)
        guard case .files(let files) = entry.content else { return XCTFail("Expected a file entry") }

        let images = ClipImageCache()
        let preview = await images.filePreview(files, maxPixels: 6)
        XCTAssertEqual(preview?.size, NSSize(width: 6, height: 4))
        ClipboardWriter.write(entry, to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .fileURL), url.absoluteString)
        XCTAssertNil(pasteboard.data(forType: .png))

        try FileManager.default.removeItem(at: url)
        let missingPreview = await images.filePreview(files, maxPixels: 6)
        XCTAssertNil(missingPreview)
    }

    func testDisablingForgetsAndExcludingRemoves() {
        let history = makeHistory()
        defer { history.monitor.stop() }
        copy("kept")
        history.monitor.poll()
        var settings = ClipbawdSettings()
        settings.exclude(app: "com.example.editor")
        history.configure(settings)
        XCTAssertTrue(history.entries.isEmpty)
        copy("from an excluded app")
        history.monitor.poll()
        XCTAssertTrue(history.entries.isEmpty)
        settings = ClipbawdSettings()
        history.configure(settings)
        copy("again")
        history.monitor.poll()
        XCTAssertEqual(history.entries.count, 1)
        settings.enabled = false
        history.configure(settings)
        XCTAssertTrue(history.entries.isEmpty)
        XCTAssertFalse(history.monitor.isRunning)
    }
}

@MainActor
final class ClipbawdPanelTests: XCTestCase {
    /// clipbawd's own ⌘ keys first, then BobukPanel's `EditCommand` routing.
    func testKeyRoutes() {
        func command(_ keyCode: UInt16, _ latin: String?, _ flags: NSEvent.ModifierFlags) -> ClipbawdPanel.Command? {
            ClipbawdPanel.command(EditCommand.classify(keyCode: keyCode, latin: latin, flags: flags), keyCode: keyCode, latin: latin, flags: flags)
        }
        XCTAssertEqual(command(VirtualKey.returnKey, nil, .command), .copy)
        XCTAssertEqual(command(VirtualKey.keypadEnter, nil, .command), .copy)
        XCTAssertEqual(command(VirtualKey.delete, nil, [.command, .shift]), .delete)
        // ⌘⌫ still erases the search text; the rest is BobukPanel's.
        XCTAssertNil(command(VirtualKey.delete, nil, .command))
        XCTAssertEqual(EditCommand.classify(keyCode: VirtualKey.delete, latin: nil, flags: .command), .editor)
        XCTAssertEqual(EditCommand.classify(keyCode: VirtualKey.delete, latin: nil, flags: .option), .notCommand)
        XCTAssertNil(command(9, "v", .command))
        XCTAssertEqual(EditCommand.classify(keyCode: 9, latin: "v", flags: .command), .text(#selector(NSText.paste(_:))))
        XCTAssertNil(command(40, "k", [.command, .shift]))
        XCTAssertEqual(EditCommand.classify(keyCode: 40, latin: "k", flags: [.command, .shift]), .other)
        XCTAssertNil(command(12, "q", .command))
        XCTAssertEqual(command(43, ",", .command), .settings)
        XCTAssertNil(command(43, ",", [.command, .shift]))
        XCTAssertNil(command(VirtualKey.returnKey, nil, [.command, .shift]))
        XCTAssertNil(command(0, "a", []))
    }

    func testPanelCopiesDeletesAndSwallowsQuit() throws {
        _ = NSApplication.shared
        let panel = ClipbawdPanel()
        var copies = 0
        var deletes = 0
        var settings = 0
        panel.onCopy = { copies += 1 }
        panel.onDelete = { deletes += 1 }
        panel.onOpenSettings = { settings += 1 }
        func key(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags, repeat isARepeat: Bool = false) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                           windowNumber: panel.windowNumber, context: nil, characters: text,
                                           charactersIgnoringModifiers: text, isARepeat: isARepeat, keyCode: code))
        }
        XCTAssertTrue(panel.performKeyEquivalent(with: try key(VirtualKey.returnKey, "\r", .command)))
        XCTAssertTrue(panel.performKeyEquivalent(with: try key(VirtualKey.delete, "\u{7F}", [.command, .shift])))
        XCTAssertFalse(panel.performKeyEquivalent(with: try key(VirtualKey.delete, "\u{7F}", .command)))
        XCTAssertTrue(panel.performKeyEquivalent(with: try key(KeyCodes.code(for: "q")!, "q", .command)))
        XCTAssertTrue(panel.performKeyEquivalent(with: try key(KeyCodes.code(for: ",")!, ",", .command)))
        XCTAssertTrue(panel.performKeyEquivalent(with: try key(KeyCodes.code(for: ",")!, ",", .command, repeat: true)))
        XCTAssertEqual(copies, 1)
        XCTAssertEqual(deletes, 1)
        XCTAssertEqual(settings, 1)
    }

    private func controller() -> (ClipbawdController, ClipbawdHistory, NSPasteboard) {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("io.bobuk.ting.tests." + UUID().uuidString))
        addTeardownBlock { pasteboard.releaseGlobally() }
        let monitor = ClipboardMonitor(pasteboard: pasteboard, frontmost: { nil }, secureInput: { false })
        let history = ClipbawdHistory(monitor: monitor, pasteboard: pasteboard)
        history.configure(ClipbawdSettings())
        addTeardownBlock { history.monitor.stop() }
        for text in ["alpha", "beta", "gamma"] {
            history.record(ClipCapture(types: [ClipboardTypes.plainText], text: text,
                                       representations: [ClipRepresentation(type: ClipboardTypes.plainText, data: Data(text.utf8))]))
        }
        return (ClipbawdController(history: history, presentsWindow: false), history, pasteboard)
    }

    func testSelectionSearchAndRemove() {
        let (controller, _, _) = controller()
        let state = controller.state
        controller.open()
        XCTAssertEqual(state.selected?.title, "gamma")
        state.move(by: 1)
        XCTAssertEqual(state.selected?.title, "beta")
        state.move(by: 8)
        XCTAssertEqual(state.selected?.title, "alpha")
        controller.removeSelected()
        XCTAssertEqual(state.results.map(\.title), ["gamma", "beta"])
        XCTAssertEqual(state.selected?.title, "beta")
        state.query = "gam"
        XCTAssertEqual(state.selected?.title, "gamma")
        controller.close()
        controller.open()
        XCTAssertEqual(state.query, "")
    }

    func testShiftReturnIsPasteAlternate() {
        XCTAssertTrue(ClipbawdPanel.isPasteAlternate(keyCode: VirtualKey.returnKey, flags: .shift, composing: false))
        XCTAssertTrue(ClipbawdPanel.isPasteAlternate(keyCode: VirtualKey.keypadEnter, flags: [.shift, .capsLock], composing: false))
        XCTAssertFalse(ClipbawdPanel.isPasteAlternate(keyCode: VirtualKey.returnKey, flags: [], composing: false))
        XCTAssertFalse(ClipbawdPanel.isPasteAlternate(keyCode: VirtualKey.returnKey, flags: [.shift, .command], composing: false))
        XCTAssertFalse(ClipbawdPanel.isPasteAlternate(keyCode: VirtualKey.returnKey, flags: .shift, composing: true),
                       "An input method's Return confirms its text")
    }

    func testPlainTextCopyDropsRichTextAndIsNotRecordedAgain() throws {
        let (_, history, pasteboard) = controller()
        let rtf = Data(#"{\rtf1\ansi {\b Bold} text}"#.utf8)
        let html = Data("<b>Bold</b> text".utf8)
        history.record(ClipCapture(types: [ClipboardTypes.plainText, ClipboardTypes.rtf, ClipboardTypes.html], text: "Bold text",
                                   representations: [ClipRepresentation(type: ClipboardTypes.plainText, data: Data("Bold text".utf8)),
                                                     ClipRepresentation(type: ClipboardTypes.rtf, data: rtf),
                                                     ClipRepresentation(type: ClipboardTypes.html, data: html)]))
        let rich = try XCTUnwrap(history.entries.first)
        XCTAssertEqual(rich.content.plainText, "Bold text")

        XCTAssertTrue(history.copy(id: rich.id))
        XCTAssertNotNil(pasteboard.data(forType: .rtf), "↩ keeps the formatting")

        XCTAssertTrue(history.copy(id: rich.id, plainText: true))
        XCTAssertNil(pasteboard.data(forType: .rtf))
        XCTAssertNil(pasteboard.data(forType: .html))
        XCTAssertEqual(pasteboard.string(forType: .string), "Bold text")
        let count = history.entries.count
        history.monitor.poll()
        XCTAssertEqual(history.entries.count, count, "Ting's own write is not a new item")
        XCTAssertEqual(history.entries.first?.id, rich.id)

        // An image has no text: it is written whole.
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let image = ClipContent.image(ClipImageInfo(width: 1, height: 1, format: "PNG", byteCount: png.count))
        XCTAssertNil(image.plainText)
        XCTAssertEqual(ClipContent.link("https://bobuk.io").plainText, "https://bobuk.io")
        XCTAssertEqual(ClipContent.color("#ff8800").plainText, "#ff8800")
    }

    func testPastePlainTextMakesCopyPlain() {
        let (controller, history, pasteboard) = controller()
        history.record(ClipCapture(types: [ClipboardTypes.plainText, ClipboardTypes.rtf], text: "Bold text",
                                   representations: [ClipRepresentation(type: ClipboardTypes.plainText, data: Data("Bold text".utf8)),
                                                     ClipRepresentation(type: ClipboardTypes.rtf, data: Data(#"{\rtf1\ansi {\b Bold} text}"#.utf8))]))
        var config = Config()
        config.clipbawd.pastePlainText = true
        controller.configure(config)
        XCTAssertTrue(controller.state.pastePlainText)
        controller.open()
        controller.choose(paste: false)
        XCTAssertNil(pasteboard.data(forType: .rtf), "⌘↩ copies plain text")
        XCTAssertEqual(pasteboard.string(forType: .string), "Bold text")

        config.clipbawd.pastePlainText = false
        controller.configure(config)
        controller.open()
        controller.choose(paste: false)
        XCTAssertNotNil(pasteboard.data(forType: .rtf), "Off: ⌘↩ keeps the formatting")
    }

    func testCopyPutsTheItemBackAndCloses() {
        let (controller, history, pasteboard) = controller()
        var toasts: [String] = []
        controller.onToast = { toasts.append($0) }
        controller.open()
        controller.state.move(by: 2)
        controller.choose(paste: false)
        XCTAssertFalse(controller.isOpen)
        XCTAssertEqual(pasteboard.string(forType: .string), "alpha")
        XCTAssertEqual(history.entries.map(\.title), ["alpha", "gamma", "beta"])
        XCTAssertEqual(toasts, ["Copied alpha"])
        history.monitor.poll()
        XCTAssertEqual(history.entries.first?.copyCount, 1)
    }
}

@MainActor
final class ClipbawdHotkeyTests: XCTestCase {
    private func model() throws -> (AppModel, HotkeyService) {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ting-clipbawd-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let service = HotkeyService(register: { _, _ in .active })
        let model = AppModel(presentsWindows: false, store: ConfigStore(url: directory.appendingPathComponent("config.json")),
                             hotkeys: service)
        addTeardownBlock { model.clipbawd.monitor.stop() }
        return (model, service)
    }

    /// A toast of a test model must not appear on the person's screen.
    func testAModelWithoutWindowsPutsNoToastOnScreen() throws {
        let (model, _) = try model()
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        model.copyValue("42", expression: "6*7", pasteboard: pasteboard)
        let shown = NSApp.windows.filter { $0.isVisible && !before.contains(ObjectIdentifier($0)) }
        XCTAssertTrue(shown.isEmpty, "\(shown)")
    }

    func testOpeningLaunchaClosesClipbawd() throws {
        let (model, _) = try model()
        model.openClipbawd()
        XCTAssertTrue(model.clipbawdPanel.isOpen)
        model.openLauncha()
        XCTAssertFalse(model.clipbawdPanel.isOpen)
        XCTAssertTrue(model.launcha.isOpen)
        model.launcha.close()
    }

    func testSlotIDs() {
        XCTAssertEqual(HotkeyService.Slot(rawValue: HotkeyService.Slot.clipbawd.rawValue), .clipbawd)
        XCTAssertEqual(HotkeyService.Slot(rawValue: 3), .application(0))
    }

    func testHotkeyRegistersAndToggles() throws {
        let (model, service) = try model()
        model.update { $0.leader = Hotkey(string: "f13") }
        model.setClipbawdHotkey(Hotkey(string: "cmd+shift+v"))
        XCTAssertEqual(service.hotkey(.clipbawd), Hotkey(string: "cmd+shift+v"))
        XCTAssertEqual(model.clipbawdHotkeyStatus, .active)
        XCTAssertNil(model.clipbawdHotkeyProblem)

        model.hotkeyPressed(.clipbawd, at: 1)
        XCTAssertTrue(model.clipbawdPanel.isOpen)
        // A held key repeats: never toggles twice.
        model.hotkeyPressed(.clipbawd, at: 1.05)
        XCTAssertTrue(model.clipbawdPanel.isOpen)
        model.hotkeyReleased(.clipbawd)
        model.hotkeyPressed(.clipbawd, at: 2)
        XCTAssertFalse(model.clipbawdPanel.isOpen)

        // The same key as the leader: reported, never registered.
        model.setClipbawdHotkey(Hotkey(string: "f13"))
        XCTAssertNil(service.hotkey(.clipbawd))
        XCTAssertNotNil(model.clipbawdHotkeyProblem)
        model.setClipbawdHotkey(nil)
        XCTAssertNil(model.clipbawdHotkeyProblem)
    }

    func testTurnedOffFreesEverything() throws {
        let (model, service) = try model()
        model.setClipbawdHotkey(Hotkey(string: "cmd+shift+v"))
        XCTAssertTrue(model.clipbawd.monitor.isRunning)
        model.openClipbawd()
        XCTAssertTrue(model.clipbawdPanel.isOpen)

        model.update { $0.clipbawd.enabled = false }
        XCTAssertFalse(model.clipbawdPanel.isOpen)
        XCTAssertFalse(model.clipbawd.monitor.isRunning)
        XCTAssertNil(service.hotkey(.clipbawd))
        model.openClipbawd()
        XCTAssertFalse(model.clipbawdPanel.isOpen)
        model.hotkeyPressed(.clipbawd, at: 1)
        XCTAssertFalse(model.clipbawdPanel.isOpen)

        model.update { $0.clipbawd.enabled = true }
        XCTAssertEqual(service.hotkey(.clipbawd), Hotkey(string: "cmd+shift+v"))
        XCTAssertTrue(model.clipbawd.monitor.isRunning)
    }

    func testPausedHotkeyDoesNotOpen() throws {
        let (model, service) = try model()
        model.setClipbawdHotkey(Hotkey(string: "cmd+shift+v"))
        model.isPaused = true
        XCTAssertNil(service.hotkey(.clipbawd))
        model.openClipbawd()
        XCTAssertFalse(model.clipbawdPanel.isOpen)
    }
}
