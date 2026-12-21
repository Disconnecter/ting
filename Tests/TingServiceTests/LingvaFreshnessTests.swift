import AppKit
import XCTest
import TingCore
import BobukUI
@testable import Ting

/// Translates nothing by itself: each request waits until the test answers it. It ignores cancellation, as a
/// server whose answer is already on its way does.
@MainActor
private final class ControlledTranslator: LingvaEngine {
    private(set) var requested: [String] = []
    private var pending: [(text: String, answer: CheckedContinuation<LingvaResult, Never>)] = []
    private var expected: [(text: String, expectation: XCTestExpectation)] = []

    /// Fulfilled by the next request for `text`; made before the action that sends it.
    func nextRequest(_ text: String) -> XCTestExpectation {
        let expectation = XCTestExpectation(description: "a request for \(text)")
        expected.append((text, expectation))
        return expectation
    }

    func answer(_ text: String, _ translation: String) throws {
        let index = try XCTUnwrap(pending.firstIndex { $0.text == text }, "no waiting request for \(text)")
        pending.remove(at: index).answer.resume(returning: LingvaResult(text: translation, detected: "en"))
    }

    /// Answers what a failed test left waiting, so no task stays suspended.
    func answerAll() {
        for request in pending { request.answer.resume(returning: LingvaResult(text: "", detected: nil)) }
        pending = []
    }

    func translate(_ text: String, to target: LingvaLanguage, from source: LingvaLanguage?, key: String) async throws -> LingvaResult {
        await withCheckedContinuation { continuation in
            requested.append(text)
            pending.append((text, continuation))
            if let index = expected.firstIndex(where: { $0.text == text }) { expected.remove(at: index).expectation.fulfill() }
        }
    }

    func translate(_ texts: [String], to target: LingvaLanguage, from source: LingvaLanguage?, key: String,
                   context: String?) async throws -> [String] {
        XCTFail("synonyms are off in these tests")
        return texts
    }
}

/// Records what would be pasted.
@MainActor
private final class RecordingKeyboard: MicroAppKeyboardSending {
    private(set) var pasted: [String] = []
    private(set) var targets: [MicroAppTarget?] = []
    let sent = XCTestExpectation(description: "a paste")

    func send(_ action: MicroAppKeyboardAction, to target: MicroAppTarget?) async throws {
        guard case .paste(let text, _) = action else { return XCTFail("only pastes are expected") }
        pasted.append(text)
        targets.append(target)
        sent.fulfill()
    }
}

/// Lingva never delivers or saves the translation of a text that was edited since (PR #129). A is "cat", B is
/// "house"; the typing pause is ten minutes, so a request that arrives did not wait for it. The panel is built but
/// not shown; the translator, keyboard, pasteboard, API keys, config and learn list belong to the test.
@MainActor
final class LingvaFreshnessTests: XCTestCase {
    private var dir: URL!
    private var savedConfig: String?
    private var translator: ControlledTranslator!
    private var keyboard: RecordingKeyboard!
    private var pasteboard: NSPasteboard!

    override func setUp() async throws {
        _ = NSApplication.shared
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ting-lingva-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        savedConfig = ProcessInfo.processInfo.environment["TING_CONFIG"]
        setenv("TING_CONFIG", dir.appendingPathComponent("config.json").path, 1)
        translator = ControlledTranslator()
        keyboard = RecordingKeyboard()
        pasteboard = NSPasteboard(name: NSPasteboard.Name("io.bobuk.ting.tests." + UUID().uuidString))
        pasteboard.clearContents()
        pasteboard.setString("untouched", forType: .string)
    }

    override func tearDown() async throws {
        translator.answerAll()
        pasteboard.releaseGlobally()
        if let savedConfig { setenv("TING_CONFIG", savedConfig, 1) } else { unsetenv("TING_CONFIG") }
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: Fixtures

    /// The open panel with English and Russian rows: their scripts tell the source for sure.
    private func openLingva(learn: Bool = false, pauseMs: Int = 600_000) throws -> (LingvaController, BobukPanel, NSTextField) {
        let translator = translator!
        let controller = LingvaController(presentsWindow: false, configFolder: dir, keyboard: keyboard, pasteboard: pasteboard,
                                          makeEngine: { _, _ in translator })
        var config = Config()
        config.lingva.enabled = true
        config.lingva.languages = [.en, .ru]
        config.lingva.engine = .deepl
        config.lingva.synonyms = false
        config.lingva.dictionaries = ["en": [], "ru": []]
        config.lingva.learnEnabled = learn
        config.lingva.timing.shortDelayMs = pauseMs
        config.lingva.timing.longDelayMs = pauseMs
        controller.configure(config)
        XCTAssertNil(controller.store.setKey("test-key", for: .deepl), "a key in memory")
        controller.open()
        let panel = controller.makePanel()
        panel.contentView?.layoutSubtreeIfNeeded()
        return (controller, panel, try XCTUnwrap(field(in: panel.contentView), "the panel's text field"))
    }

    private func field(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.delegate is LingvaInputField.Coordinator { return field }
        return view.subviews.lazy.compactMap { self.field(in: $0) }.first
    }

    /// Edits the field as typing does.
    private func type(_ text: String, in field: NSTextField) {
        field.stringValue = text
        field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
    }

    /// ↩, as the field editor reports it.
    private func pressReturn(in field: NSTextField) {
        XCTAssertEqual(field.delegate?.control?(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))), true)
    }

    /// A ⌘ key given to the panel, not to the system.
    private func pressCommand(_ code: UInt16, _ characters: String, in panel: BobukPanel) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                                   windowNumber: 0, context: nil, characters: characters,
                                                   charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        XCTAssertTrue(panel.performKeyEquivalent(with: event), "the panel takes the key")
    }

    private func pressCommandReturn(in panel: BobukPanel) throws { try pressCommand(36, "\r", in: panel) }

    /// Types `text`, translates it with ↩ and answers.
    private func complete(_ text: String, _ translation: String, _ controller: LingvaController, _ field: NSTextField) async throws {
        type(text, in: field)
        let request = translator.nextRequest(text)
        pressReturn(in: field)
        await fulfillment(of: [request], timeout: 10)
        try translator.answer(text, translation)
        await controller.model.task?.value
        XCTAssertEqual(controller.model.selectedText, translation)
    }

    private func menu(_ controller: LingvaController) -> PanelActionMenu {
        PanelActionMenu(kind: .lingva, actions: controller.panelActions(), openSettings: {}, shared: [])
    }

    /// Chooses an item of an open menu, which runs once the menu closed.
    private func choose(_ title: String, in menu: PanelActionMenu) throws {
        menu.choose(try XCTUnwrap(menu.item(titled: title), title))
        menu.runChosen()
    }

    private func isEnabled(_ title: String, in menu: PanelActionMenu) throws -> Bool {
        try XCTUnwrap(menu.item(titled: title), title).isEnabled
    }

    private var copied: String? { pasteboard.string(forType: .string) }
    private var learned: String? { try? String(contentsOf: dir.appendingPathComponent(LingvaSettings.defaultLearnFileName), encoding: .utf8) }

    private func assertNothingDelivered(_ controller: LingvaController, _ message: String,
                                        file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(controller.isOpen, "\(message): a delivery closes the panel", file: file, line: line)
        XCTAssertEqual(keyboard.pasted, [], message, file: file, line: line)
        XCTAssertEqual(copied, "untouched", message, file: file, line: line)
    }

    // MARK: Return before and after readiness

    func testReturnBeforeThePauseTranslatesTheNewTextAndThenPastesIt() async throws {
        let (controller, _, field) = try openLingva()
        try await complete("cat", "кот", controller, field)

        type("house", in: field)
        XCTAssertEqual(controller.model.rows.map(\.state), [.loading, .loading], "stale at once")
        XCTAssertEqual(controller.model.rows.map(\.text), ["cat", "кот"], "the old text stays on screen, dimmed")
        XCTAssertNil(controller.model.selectedText)
        XCTAssertEqual(translator.requested, ["cat"], "the pause is not over")

        let request = translator.nextRequest("house")
        pressReturn(in: field)
        await fulfillment(of: [request], timeout: 10)
        assertNothingDelivered(controller, "↩ only translates")
        // Again while B is on its way: still nothing of A.
        let again = translator.nextRequest("house")
        pressReturn(in: field)
        await fulfillment(of: [again], timeout: 10)
        assertNothingDelivered(controller, "↩ while B loads")

        try translator.answer("house", "дом")
        try translator.answer("house", "дом")
        await controller.model.task?.value
        XCTAssertEqual(controller.model.rows.map(\.text), ["house", "дом"])
        let target = controller.target
        pressReturn(in: field)
        await fulfillment(of: [keyboard.sent], timeout: 10)
        XCTAssertEqual(keyboard.pasted, ["дом"])
        XCTAssertEqual(keyboard.targets, [target], "into the app that was in front")
        XCTAssertEqual(copied, "untouched", "↩ does not copy")
        XCTAssertFalse(controller.isOpen)
    }

    func testCommandReturnBeforeThePauseTranslatesTheNewTextAndThenCopiesIt() async throws {
        let (controller, panel, field) = try openLingva()
        try await complete("cat", "кот", controller, field)

        type("house", in: field)
        let request = translator.nextRequest("house")
        try pressCommandReturn(in: panel)
        await fulfillment(of: [request], timeout: 10)
        assertNothingDelivered(controller, "⌘↩ only translates")

        try translator.answer("house", "дом")
        await controller.model.task?.value
        try pressCommandReturn(in: panel)
        XCTAssertEqual(copied, "дом")
        XCTAssertEqual(keyboard.pasted, [], "⌘↩ does not paste")
        XCTAssertFalse(controller.isOpen)
    }

    func testThePauseAloneTranslatesTheNewText() async throws {
        let (controller, _, field) = try openLingva(pauseMs: 0)
        for (text, translation) in [("cat", "кот"), ("house", "дом")] {
            let request = translator.nextRequest(text)
            type(text, in: field)
            XCTAssertNil(controller.model.selectedText)
            await fulfillment(of: [request], timeout: 10)
            try translator.answer(text, translation)
            await controller.model.task?.value
            XCTAssertEqual(controller.model.selectedText, translation)
        }
        XCTAssertEqual(translator.requested, ["cat", "house"])
    }

    // MARK: The actions menu

    func testMenuCommandsWaitForTheNewResults() async throws {
        let (controller, _, field) = try openLingva(learn: true)
        try await complete("cat", "кот", controller, field)
        let titles = ["Paste", "Copy", "Learn", "Look Up in Dictionary"]
        let opened = menu(controller)
        for title in titles { XCTAssertTrue(try isEnabled(title, in: opened), "\(title) of A") }

        type("house", in: field)
        for title in titles { XCTAssertFalse(try isEnabled(title, in: menu(controller)), "\(title) while stale") }
        // The menu that was open before the edit still offers them.
        for title in ["Paste", "Copy", "Learn"] { try choose(title, in: opened) }
        assertNothingDelivered(controller, "commands of the old menu")
        XCTAssertNil(learned)

        let request = translator.nextRequest("house")
        pressReturn(in: field)
        await fulfillment(of: [request], timeout: 10)
        for title in ["Paste", "Copy", "Learn"] {
            XCTAssertFalse(try isEnabled(title, in: menu(controller)), "\(title) while B loads")
            try choose(title, in: opened)
        }
        assertNothingDelivered(controller, "commands of the old menu while B loads")
        XCTAssertNil(learned)

        try translator.answer("house", "дом")
        await controller.model.task?.value
        for title in titles { XCTAssertTrue(try isEnabled(title, in: menu(controller)), "\(title) of B") }
        try choose("Learn", in: opened)
        XCTAssertEqual(learned, LingvaLearnCSV.header + "\"house\",\"RU: дом\"\n", "B, never A")
        try choose("Copy", in: opened)
        XCTAssertEqual(copied, "дом")
        XCTAssertFalse(controller.isOpen)
    }

    // MARK: Learn

    func testLearnSavesOnlyTheCurrentEntry() async throws {
        let (controller, panel, field) = try openLingva(learn: true)
        try await complete("cat", "кот", controller, field)
        type("house", in: field)
        XCTAssertNil(controller.model.learnEntry)
        try pressCommand(37, "l", in: panel)
        XCTAssertNil(learned, "⌘L on a stale entry saves nothing")

        try await complete("house", "дом", controller, field)
        try pressCommand(37, "l", in: panel)
        XCTAssertEqual(learned, LingvaLearnCSV.header + "\"house\",\"RU: дом\"\n")
        XCTAssertTrue(controller.isOpen)
    }

    func testLearnIsOffByDefault() async throws {
        let (controller, panel, field) = try openLingva()
        try await complete("house", "дом", controller, field)
        XCTAssertNil(menu(controller).item(titled: "Learn"))
        try pressCommand(37, "l", in: panel)
        XCTAssertNil(learned)
    }

    // MARK: Late answers, clearing, the correction

    func testALateAnswerOfTheOldTextIsDropped() async throws {
        let (controller, _, field) = try openLingva()
        type("cat", in: field)
        let first = translator.nextRequest("cat")
        pressReturn(in: field)
        await fulfillment(of: [first], timeout: 10)
        let old = controller.model.task

        type("house", in: field)
        try translator.answer("cat", "кот")
        await old?.value
        XCTAssertNil(controller.model.selectedText, "A arrived during the pause of B")
        XCTAssertFalse(controller.model.rows.contains { $0.text == "кот" })

        let second = translator.nextRequest("house")
        pressReturn(in: field)
        await fulfillment(of: [second], timeout: 10)
        try translator.answer("house", "дом")
        await controller.model.task?.value
        XCTAssertEqual(controller.model.rows.map(\.text), ["house", "дом"])
        assertNothingDelivered(controller, "nothing was asked to be delivered")
    }

    func testClearingTheFieldDropsEverything() async throws {
        let (controller, panel, field) = try openLingva()
        try await complete("cat", "кот", controller, field)
        type("house", in: field)
        let request = translator.nextRequest("house")
        pressReturn(in: field)
        await fulfillment(of: [request], timeout: 10)
        let old = controller.model.task

        type("", in: field)
        XCTAssertEqual(controller.model.rows, [])
        try translator.answer("house", "дом")
        await old?.value
        XCTAssertEqual(controller.model.rows, [], "a late answer does not bring the rows back")
        pressReturn(in: field)
        await controller.model.task?.value
        try pressCommandReturn(in: panel)
        await controller.model.task?.value
        assertNothingDelivered(controller, "an empty field has nothing to deliver")
        XCTAssertEqual(translator.requested, ["cat", "house"], "an empty field asks nothing")
    }

    func testTabDoesNotReplaceANewerEditWithTheOldCorrection() async throws {
        try XCTSkipIf(LingvaSpelling.code(for: .en) == nil, "no English checker")
        let (controller, _, field) = try openLingva()
        type("recieve", in: field)
        let request = translator.nextRequest("receive")
        pressReturn(in: field)
        await fulfillment(of: [request], timeout: 10)
        try translator.answer("receive", "получить")
        await controller.model.task?.value
        XCTAssertEqual(controller.model.correction?.text, "receive")

        type("recieve house", in: field)
        controller.model.takeCorrection()
        XCTAssertEqual(controller.model.text, "recieve house")
    }

    // MARK: Off by default

    func testLingvaIsOffByDefault() {
        XCTAssertFalse(Config().lingva.enabled)
        XCTAssertFalse(Config().lingva.learnEnabled)
        let model = AppModel(presentsWindows: false, store: ConfigStore(url: dir.appendingPathComponent("config.json")),
                             hotkeys: HotkeyService(register: { _, _ in .active }), scheduleService: QuietSchedule(),
                             openWindows: FakeOpenWindows([]), accessibilityCheck: { true })
        model.start()
        model.openLingva(text: "cat")
        XCTAssertFalse(model.lingva.isOpen)
        XCTAssertEqual(model.lingva.model.text, "")
        XCTAssertNil(model.lingva.model.task, "nothing is translated")
        XCTAssertFalse(model.launchaModel.lingvaEnabled, "launcha does not list it")
    }
}
