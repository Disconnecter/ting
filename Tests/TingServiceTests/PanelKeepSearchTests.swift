import AppKit
import BobukUI
import TingCore
import XCTest
@testable import Ting

/// `Config.keepSearchFor` in launcha, Lingva, Emojja and Clipbawd: which ways of closing a panel keep its
/// search for the next open, and which forget it. A temporary `TING_CONFIG`, a fake clock, hotkeys, keyboard,
/// translator and named pasteboards: no window is shown, no key is posted, no hotkey is registered.
@MainActor
final class PanelKeepSearchTests: XCTestCase {
    private var dir: URL!
    private var savedConfig: String?
    private var time = ContinuousClock.now
    private var pressClock: TimeInterval = 100
    private var pasteboard: NSPasteboard!

    override func setUp() async throws {
        _ = NSApplication.shared
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ting-panel-keep-search-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        savedConfig = ProcessInfo.processInfo.environment["TING_CONFIG"]
        setenv("TING_CONFIG", dir.appendingPathComponent("config.json").path, 1)
        pasteboard = NSPasteboard(name: .init("io.bobuk.ting.tests." + UUID().uuidString))
        pasteboard.clearContents()
        time = ContinuousClock.now
    }

    override func tearDown() async throws {
        pasteboard.releaseGlobally()
        if let savedConfig { setenv("TING_CONFIG", savedConfig, 1) } else { unsetenv("TING_CONFIG") }
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: Fixtures

    /// One of the four panels, through its real controller and built (never shown) window.
    private struct Panel {
        let name: String
        let slot: HotkeyService.Slot
        let window: BobukPanel
        let open: () -> Void
        let close: () -> Void
        let isOpen: () -> Bool
        let actions: () -> [PanelMenuAction]
        let text: () -> String
        let type: (String) -> Void
    }

    private struct Fixture {
        let model: AppModel
        let panels: [Panel]
        func panel(_ name: String) -> Panel { panels.first { $0.name == name }! }
    }

    private func key(_ name: String) -> Hotkey { Hotkey(string: name)! }

    private func config(keep: Int = 30) -> Config {
        var config = Config()
        config.keepSearchFor = keep
        config.leader = key("home")
        config.alternateLeader = key("end")
        config.launcha.hotkey = key("cmd+f1")
        config.windowManagement.shortcuts = [WindowShortcut(command: .leftHalf, hotkey: key("cmd+f3"))]
        config.windowManagement.layouts = [WindowLayout(name: "demo", hotkey: key("cmd+f4"), windows: [])]
        // The direct API chat connects only when a message is sent: Chatta starts no agent here.
        config.chatta.chatProvider = .openAICompatible
        config.lingva = lingvaSettings()
        return config
    }

    /// English and Russian by a fake engine; the pause after typing never ends in a test.
    private func lingvaSettings() -> LingvaSettings {
        var settings = LingvaSettings()
        settings.enabled = true
        settings.languages = [.en, .ru]
        settings.engine = .mock
        settings.synonyms = false
        settings.dictionaries = ["en": [], "ru": []]
        settings.timing.shortDelayMs = 600_000
        settings.timing.longDelayMs = 600_000
        return settings
    }

    private final class FakeWindowManager: WindowManaging {
        func run(_ command: WindowCommand, gap: Double, respectStageManager: Bool) async throws {}
    }

    private func app(keep: Int = 30) throws -> Fixture {
        let store = ConfigStore(url: dir.appendingPathComponent("config.json"))
        try store.write(config(keep: keep))
        let home = dir!
        let flow = MicroAppFlowController(approvals: MicroAppApprovalStore(url: dir.appendingPathComponent("approvals.json")),
                                          values: MicroAppValueStore(url: dir.appendingPathComponent("values.json")),
                                          pasteboard: pasteboard, presentsWindow: false, frontmost: { nil },
                                          linkNotice: MicroAppLinkNoticeStore(url: dir.appendingPathComponent("links.json")))
        let model = AppModel(presentsWindows: false, store: store, hotkeys: HotkeyService(register: { _, _ in .active }),
                             windowManager: FakeWindowManager(), openWindows: FakeOpenWindows([]), accessibilityCheck: { true },
                             toastPresenter: MicroAppRetentionTests.NoToasts(), microAppFlow: flow,
                             launchaServices: { policy in
                                 .init(index: LaunchaAppIndex(home: home, protectedFolders: policy, roots: []),
                                       spotlight: LaunchaSpotlight(home: home, protectedFolders: policy, debounce: .zero) { _ in [] })
                             })
        model.start()
        model.settingsOpener = {}
        model.settingsPageOpener = { _ in }
        let clock: () -> ContinuousClock.Instant = { [unowned self] in self.time }
        // The first open loads the shipped list; a short one keeps the many searches here quick.
        model.emojja.open()
        model.emojja.close()
        model.emojja.state.catalog = EmojjaCatalog(data: "|Test\n😀|grin||\n🔥|fire||")
        model.launchaModel.now = clock
        model.lingva.now = clock
        model.emojja.now = clock
        model.clipbawdPanel.now = clock
        addTeardownBlock { @MainActor in
            flow.close()
            for close in [model.launcha.recover, model.lingva.recover, model.emojja.recover, model.clipbawdPanel.recover] { close() }
        }
        let (launcha, lingva, emojja, clipbawd) = (model.launcha, model.lingva, model.emojja, model.clipbawdPanel)
        return Fixture(model: model, panels: [
            Panel(name: "launcha", slot: .launcha, window: launcha.makePanel(), open: { model.openLauncha() },
                  close: { launcha.close() }, isOpen: { launcha.isOpen }, actions: { launcha.panelActions() },
                  text: { launcha.model.query }, type: { launcha.model.query = $0 }),
            Panel(name: "Lingva", slot: .lingva, window: lingva.makePanel(), open: { model.openLingva() },
                  close: { lingva.close() }, isOpen: { lingva.isOpen }, actions: { lingva.panelActions() },
                  text: { lingva.model.text }, type: { lingva.model.text = $0 }),
            Panel(name: "Emojja", slot: .emojja, window: emojja.makePanel(), open: { model.openEmojja() },
                  close: { emojja.close() }, isOpen: { emojja.isOpen }, actions: { emojja.panelActions() },
                  text: { emojja.state.query }, type: { emojja.state.query = $0 }),
            Panel(name: "Clipbawd", slot: .clipbawd, window: clipbawd.makePanel(), open: { model.openClipbawd() },
                  close: { clipbawd.close() }, isOpen: { clipbawd.isOpen }, actions: { clipbawd.panelActions() },
                  text: { clipbawd.state.query }, type: { clipbawd.state.query = $0 }),
        ])
    }

    /// Far apart: two leader presses are no double tap.
    private func press(_ slot: HotkeyService.Slot, _ model: AppModel) {
        pressClock += 100
        model.hotkeyPressed(slot, at: pressClock)
        model.hotkeyReleased(slot)
    }

    /// Opens the panel and types its own query.
    private func search(_ panel: Panel, file: StaticString = #filePath, line: UInt = #line) {
        panel.open()
        XCTAssertTrue(panel.isOpen(), panel.name, file: file, line: line)
        panel.type("query of " + panel.name)
    }

    private func assertReopens(_ panel: Panel, kept: Bool, _ route: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(panel.isOpen(), "\(route) closes \(panel.name)", file: file, line: line)
        panel.open()
        XCTAssertEqual(panel.text(), kept ? "query of " + panel.name : "", "\(panel.name) after \(route)", file: file, line: line)
        panel.close()
    }

    private func setKeep(_ seconds: Int, _ model: AppModel) { model.update { $0.keepSearchFor = seconds } }

    // MARK: Kept

    func testFocusLossHotkeyLeadersAndPanelSwitchesKeepEachSearch() throws {
        let app = try app()
        let model = app.model
        for panel in app.panels {
            var routes: [(String, () -> Void)] = [
                ("focus loss", { panel.window.dismiss(.resignedKey) }),
                ("the leader", { self.press(.leader, model) }),
                ("the alternate leader", { self.press(.alternateLeader, model) }),
                ("My Schedule's hotkey", { self.press(.schedule, model) }),
                ("Chatta's hotkey", { self.press(.chatta, model) }),
                ("Switch Window's hotkey", { self.press(.windowSwitch, model) }),
                ("My Schedule", { model.openSchedule() }), ("Chatta", { model.openChatta() }),
                ("Switch Window", { model.openWindowSwitch() }), ("App Gallery", { model.openGallery() }),
            ]
            // Its own hotkey toggles it, that of another panel switches.
            for other in app.panels {
                routes.append(("\(other.name)'s hotkey", { self.press(other.slot, model) }))
                if other.name != panel.name { routes.append((other.name, { other.open() })) }
            }
            for (route, run) in routes {
                search(panel)
                run()
                time += .milliseconds(29_999)
                assertReopens(panel, kept: true, route)
                model.leader.close()
            }
        }
        XCTAssertEqual(model.chatta.session.phase, .disconnected)
    }

    func testAKeptSearchEndsExactlyAtTheConfiguredTime() throws {
        let app = try app()
        for panel in app.panels {
            for (seconds, elapsed, kept) in [(30, Duration.zero, true), (30, .milliseconds(29_999), true), (30, .seconds(30), false),
                                             (30, .milliseconds(30_001), false), (180, .milliseconds(179_999), true),
                                             (180, .seconds(180), false), (180, .seconds(8 * 3600), false)] {
                setKeep(seconds, app.model)
                search(panel)
                panel.window.dismiss(.resignedKey)
                time += elapsed
                assertReopens(panel, kept: kept, "\(elapsed) of \(seconds) s")
            }
        }
    }

    func testEachPanelKeepsItsOwnSearchFromItsOwnClose() throws {
        let app = try app()
        // Each opens over the one before, nine seconds apart: they closed 27, 18, 9 and 0 seconds ago.
        for panel in app.panels {
            search(panel)
            time += .seconds(9)
        }
        app.panels[3].window.dismiss(.resignedKey)
        let texts = app.panels.map { panel in
            panel.open()
            defer { panel.window.dismiss(.resignedKey) }
            return panel.text()
        }
        XCTAssertEqual(texts, app.panels.map { "query of " + $0.name })

        // Esc in one forgets only that one; a kept search that was not used is kept from its last close.
        app.panel("Emojja").open()
        app.panel("Emojja").window.cancelOperation(nil)
        for panel in app.panels { assertReopens(panel, kept: panel.name != "Emojja", "Esc in Emojja") }
    }

    func testTheOldestSearchExpiresAlone() throws {
        let app = try app()
        for panel in app.panels {
            search(panel)
            time += .seconds(10)
        }
        app.panels[3].window.dismiss(.resignedKey)
        // launcha closed when Lingva opened, 30 seconds ago; the others later.
        for panel in app.panels {
            panel.open()
            XCTAssertEqual(panel.text(), panel.name == "launcha" ? "" : "query of " + panel.name)
            panel.window.dismiss(.resignedKey)
        }
    }

    // MARK: Off

    func testOffKeepsNothing() throws {
        let app = try app(keep: 0)
        for panel in app.panels {
            for (route, run) in [("focus loss", { panel.window.dismiss(.resignedKey) }),
                                 ("its hotkey", { self.press(panel.slot, app.model) }),
                                 ("the leader", { self.press(.leader, app.model) })] {
                search(panel)
                run()
                XCTAssertEqual(panel.text(), "", "\(panel.name) hidden by \(route)")
                assertReopens(panel, kept: false, route)
                app.model.leader.close()
            }
        }
    }

    func testTurningOffWhileHiddenForgetsForGood() throws {
        let app = try app()
        for panel in app.panels {
            search(panel)
            panel.window.dismiss(.resignedKey)
        }
        setKeep(0, app.model)
        XCTAssertEqual(app.model.lingva.model.text, "", "at once, not at the next open")
        setKeep(180, app.model)
        for panel in app.panels { assertReopens(panel, kept: false, "Off and on again") }
    }

    func testAnotherSettingLeavesTheKeptSearch() throws {
        let app = try app()
        for panel in app.panels {
            search(panel)
            panel.window.dismiss(.resignedKey)
        }
        app.model.update { $0.showPanelHeader.toggle() }
        for panel in app.panels { assertReopens(panel, kept: true, "an unrelated change") }
    }

    // MARK: Discarded

    func testEscCommandWCloseAndOtherHotkeysForget() throws {
        let app = try app()
        let model = app.model
        for panel in app.panels {
            let commandW = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: panel.window.windowNumber,
                context: nil, characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13))
            let routes: [(String, () throws -> Void)] = [
                ("Esc", { panel.window.cancelOperation(nil) }),
                ("⌘W", { XCTAssertTrue(panel.window.performKeyEquivalent(with: commandW)) }),
                ("Close", { try XCTUnwrap(panel.actions().first { $0.action.id == .close }).perform() }),
                ("⌘,", { model.openSettingsFromLauncher() }),
                ("a window command", { self.press(.window(0), model) }),
                ("a layout", { self.press(.layout(0), model) }),
                ("pause", { model.isPaused = true; model.isPaused = false }),
            ]
            for (route, run) in routes {
                // Kept once before: the close forgets that search too.
                search(panel)
                panel.window.dismiss(.resignedKey)
                panel.open()
                try run()
                // Hiding resigns key: a late focus loss must not keep the search after all.
                panel.window.dismiss(.resignedKey)
                assertReopens(panel, kept: false, route)
            }
        }
    }

    func testWakeAndUnlockForgetOpenAndHiddenPanels() throws {
        let app = try app()
        // What `WakeRepairMonitor` runs after a wake, an unlock and a change of screens.
        for panel in app.panels {
            search(panel)
            app.model.repairAfterWake()
            assertReopens(panel, kept: false, "a wake with the panel open")
        }
        for panel in app.panels {
            search(panel)
            panel.window.dismiss(.resignedKey)
        }
        app.model.repairAfterWake()
        XCTAssertEqual(app.model.lingva.model.text, "")
        // `recover()` drops clipbawd's panel: the next open is through its controller.
        for panel in app.panels { assertReopens(panel, kept: false, "a wake after a focus loss") }
    }

    /// The repair waits a second for the screens; the kept searches go before it.
    func testAWakeOrUnlockForgetsHiddenPanelsBeforeTheRepair() throws {
        let app = try app()
        let monitor = WakeRepairMonitor()
        defer { monitor.stop() }
        monitor.onTrigger = { _ in app.model.forgetKeptSearches() }
        monitor.onRepair = { _ in XCTFail("the repair comes later") }
        for trigger in [WakeRepairTrigger.didWake, .screenUnlocked] {
            for panel in app.panels {
                search(panel)
                panel.window.dismiss(.resignedKey)
            }
            monitor.receive(trigger)
            XCTAssertEqual(app.model.lingva.model.text, "")
            for panel in app.panels { assertReopens(panel, kept: false, "\(trigger)") }
        }
        // An open panel is left to the repair.
        search(app.panel("Lingva"))
        monitor.receive(.screenUnlocked)
        XCTAssertEqual(app.panel("Lingva").text(), "query of Lingva")
    }

    /// Pausing after the click on the menu bar took the focus.
    func testPauseForgetsHiddenPanels() throws {
        let app = try app()
        for panel in app.panels {
            search(panel)
            panel.window.dismiss(.resignedKey)
        }
        app.model.isPaused = true
        app.model.isPaused = false
        for panel in app.panels { assertReopens(panel, kept: false, "pause") }
    }

    // MARK: Results

    /// launcha's result is used, so launcha starts empty; the panel it opens shows its own kept search.
    func testAResultThatOpensAnotherPanelForgetsOnlyLauncha() async throws {
        let app = try app()
        let launcha = app.panel("launcha")
        for other in app.panels where other.name != "launcha" {
            search(other)
            other.window.dismiss(.resignedKey)
            launcha.open()
            launcha.type(other.name.lowercased())
            await app.model.launchaModel.activateSelection()
            XCTAssertTrue(other.isOpen(), "launcha opens \(other.name)")
            XCTAssertEqual(other.text(), "query of " + other.name)
            // The switch back keeps the other panel's search, not launcha's.
            assertReopens(launcha, kept: false, "a result that opens \(other.name)")
            assertReopens(other, kept: true, "a switch to launcha")
        }
    }

    func testCopyingAClipForgetsAndRemovingStaysOpen() throws {
        let monitor = ClipboardMonitor(pasteboard: pasteboard, frontmost: { nil }, secureInput: { false })
        let history = ClipbawdHistory(monitor: monitor, pasteboard: pasteboard)
        history.configure(ClipbawdSettings())
        defer { history.monitor.stop() }
        for text in ["alpha one", "alpha two", "beta"] {
            history.record(ClipCapture(types: [ClipboardTypes.plainText], text: text,
                                       representations: [ClipRepresentation(type: ClipboardTypes.plainText, data: Data(text.utf8))]))
        }
        let controller = ClipbawdController(history: history, presentsWindow: false)
        controller.now = { [unowned self] in self.time }
        controller.configure(config())
        controller.open()
        controller.state.query = "alpha"
        controller.removeSelected()
        XCTAssertTrue(controller.isOpen)
        XCTAssertEqual(controller.state.query, "alpha")
        controller.close(keepSearch: true)
        XCTAssertEqual(history.entries.map(\.title), ["beta", "alpha one"], "the history stays")

        controller.open()
        XCTAssertEqual(controller.state.query, "alpha")
        XCTAssertEqual(controller.state.selected?.title, "alpha one")
        controller.choose(paste: false)
        XCTAssertFalse(controller.isOpen)
        XCTAssertEqual(pasteboard.string(forType: .string), "alpha one")
        controller.open()
        XCTAssertEqual(controller.state.query, "")
    }

    func testUsingAnEmojiForgetsAndPastingWithOptionReturnStaysOpen() async {
        let keyboard = RecordingPastes()
        let controller = EmojjaController(presentsWindow: false, keyboard: keyboard, pasteboard: pasteboard,
                                          catalog: EmojjaCatalog(data: "|Test\n😀|grin||\n🔥|fire||"))
        controller.now = { [unowned self] in self.time }
        controller.configure(config())
        for paste in [true, false] {
            controller.open()
            XCTAssertEqual(controller.state.query, "")
            controller.state.query = "fire"
            controller.pasteKeepingOpen()
            await fulfillment(of: [keyboard.next()], timeout: 10)
            XCTAssertTrue(controller.isOpen)
            XCTAssertEqual(controller.state.query, "fire")
            controller.toggle()
            controller.toggle()
            XCTAssertEqual(controller.state.query, "fire")
            XCTAssertEqual(controller.state.selected?.character, "🔥")
            XCTAssertEqual(controller.state.recent, ["🔥"], "recently used stay")
            controller.choose(paste: paste)
            if paste { await fulfillment(of: [keyboard.next()], timeout: 10) }
            XCTAssertFalse(controller.isOpen)
        }
        controller.open()
        XCTAssertEqual(controller.state.query, "")
        XCTAssertEqual(keyboard.pasted, ["🔥", "🔥", "🔥"])
        XCTAssertEqual(pasteboard.string(forType: .string), "🔥", "⌘↩ copies")
    }

    // MARK: Lingva

    private func lingva(_ translator: HeldTranslator, _ keyboard: RecordingPastes? = nil, keep: Int = 30) -> LingvaController {
        let controller = LingvaController(presentsWindow: false, configFolder: dir, keyboard: keyboard ?? RecordingPastes(),
                                          pasteboard: pasteboard, makeEngine: { _, _ in translator })
        controller.now = { [unowned self] in self.time }
        controller.configure(config(keep: keep))
        addTeardownBlock { @MainActor in translator.answer("") }
        return controller
    }

    private func translate(_ text: String, _ controller: LingvaController, _ translator: HeldTranslator) async {
        controller.model.text = text
        let request = translator.nextRequest()
        controller.model.translateNow()
        await fulfillment(of: [request], timeout: 10)
    }

    func testLingvaKeepsItsTranslationWithTheTextAndClearsBoth() async {
        let translator = HeldTranslator()
        let controller = lingva(translator)
        controller.open()
        await translate("cat", controller, translator)
        translator.answer("кот")
        await controller.model.task?.value
        XCTAssertEqual(controller.model.rows.map(\.text), ["cat", "кот"])

        controller.toggle()
        time += .milliseconds(29_999)
        controller.toggle()
        XCTAssertEqual(controller.model.text, "cat")
        XCTAssertEqual(controller.model.rows.map(\.text), ["cat", "кот"])
        XCTAssertEqual(translator.requests, 1, "a kept translation is not asked for again")

        controller.toggle()
        time += .seconds(30)
        controller.toggle()
        XCTAssertEqual(controller.model.text, "")
        XCTAssertEqual(controller.model.rows, [])

        await translate("house", controller, translator)
        translator.answer("дом")
        await controller.model.task?.value
        controller.close()
        XCTAssertEqual(controller.model.text, "")
        XCTAssertEqual(controller.model.rows, [])
        XCTAssertNil(controller.model.selectedText)
    }

    func testALateTranslationDoesNotBringForgottenTextBack() async {
        let forgets: [(String, (LingvaController) -> Void)] = [
            ("Esc", { $0.close() }),
            ("Off", { $0.close(keepSearch: true); $0.configure(self.config(keep: 0)) }),
            ("wake", { $0.close(keepSearch: true); $0.recover() }),
            ("expiry", { $0.close(keepSearch: true); self.time += .seconds(30); $0.open(); $0.close(keepSearch: true) }),
        ]
        for (route, forget) in forgets {
            let translator = HeldTranslator()
            let controller = lingva(translator)
            controller.open()
            await translate("cat", controller, translator)
            let old = controller.model.task
            forget(controller)
            translator.answer("кот")
            await old?.value
            XCTAssertEqual(controller.model.rows, [], route)
            controller.open()
            XCTAssertEqual(controller.model.text, "", route)
            XCTAssertEqual(controller.model.rows, [], route)
            XCTAssertNil(controller.model.problem, route)
        }
    }

    /// The text is kept, so its translation may arrive while the panel is hidden.
    func testATranslationOfKeptTextArrivesWhileHidden() async {
        let translator = HeldTranslator()
        let controller = lingva(translator)
        controller.open()
        await translate("cat", controller, translator)
        controller.close(keepSearch: true)
        translator.answer("кот")
        await controller.model.task?.value
        controller.open()
        XCTAssertEqual(controller.model.rows.map(\.text), ["cat", "кот"])
    }

    func testByDefaultLingvaForgetsAtEveryClose() async {
        let translator = HeldTranslator()
        let controller = lingva(translator, keep: Config().keepSearchFor)
        controller.open()
        await translate("cat", controller, translator)
        translator.answer("кот")
        await controller.model.task?.value
        controller.makePanel().dismiss(.resignedKey)
        XCTAssertFalse(controller.isOpen)
        XCTAssertEqual(controller.model.text, "")
        XCTAssertEqual(controller.model.rows, [])
    }

    func testPastingATranslationForgetsAndLearningStaysOpen() async throws {
        let (translator, keyboard) = (HeldTranslator(), RecordingPastes())
        let controller = lingva(translator, keyboard)
        var config = config()
        config.lingva.learnEnabled = true
        controller.configure(config)
        for id in [PanelActionID.paste, .copy] {
            controller.open()
            XCTAssertEqual(controller.model.text, "")
            await translate("cat", controller, translator)
            translator.answer("кот")
            await controller.model.task?.value
            try XCTUnwrap(controller.panelActions().first { $0.action.id == .learn }).perform()
            XCTAssertTrue(controller.isOpen)
            XCTAssertEqual(controller.model.text, "cat")
            try XCTUnwrap(controller.panelActions().first { $0.action.id == id }).perform()
            if id == .paste { await fulfillment(of: [keyboard.next()], timeout: 10) }
            XCTAssertFalse(controller.isOpen)
        }
        XCTAssertEqual(keyboard.pasted, ["кот"])
        XCTAssertEqual(pasteboard.string(forType: .string), "кот")
        controller.open()
        XCTAssertEqual(controller.model.text, "")
    }

    func testATextGivenAtTheOpenWinsOverTheKeptOne() async throws {
        let app = try app()
        search(app.panel("Lingva"))
        app.panel("Lingva").window.dismiss(.resignedKey)
        app.model.openLingva(text: "house")
        XCTAssertEqual(app.model.lingva.model.text, "house")

        // Nothing of the kept translation stays, and the kept text itself keeps its rows.
        let translator = HeldTranslator()
        let controller = lingva(translator)
        controller.open()
        await translate("cat", controller, translator)
        translator.answer("кот")
        await controller.model.task?.value
        controller.close(keepSearch: true)
        controller.open(text: "cat")
        XCTAssertEqual(controller.model.rows.map(\.text), ["cat", "кот"])
        controller.close(keepSearch: true)
        controller.open(text: "house")
        XCTAssertEqual(controller.model.text, "house")
        XCTAssertFalse(controller.model.rows.contains { $0.text == "кот" })
        controller.close(keepSearch: true)
        controller.open()
        XCTAssertEqual(controller.model.text, "house")
    }

    // MARK: Disk

    func testKeptSearchesNeverReachTheDisk() throws {
        let app = try app()
        for panel in app.panels {
            search(panel)
            panel.window.dismiss(.resignedKey)
        }
        app.model.update { $0.showPanelHeader.toggle() }
        let files = try XCTUnwrap(FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey]))
        var read = 0
        for case let file as URL in files where (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            XCTAssertNil(try Data(contentsOf: file).range(of: Data("query of".utf8)), file.lastPathComponent)
            read += 1
        }
        XCTAssertGreaterThan(read, 0, "config.json at least")
    }
}

/// Holds each request until the test answers it, also after its task was cancelled, as a server whose
/// answer is already on its way does.
@MainActor
private final class HeldTranslator: LingvaEngine {
    private(set) var requests = 0
    private var pending: [CheckedContinuation<LingvaResult, Never>] = []
    private var expected: XCTestExpectation?

    func nextRequest() -> XCTestExpectation {
        let expectation = XCTestExpectation(description: "a translation request")
        expected = expectation
        return expectation
    }

    func answer(_ text: String) {
        for request in pending { request.resume(returning: LingvaResult(text: text, detected: "en")) }
        pending = []
    }

    func translate(_ text: String, to target: LingvaLanguage, from source: LingvaLanguage?, key: String) async throws -> LingvaResult {
        await withCheckedContinuation { continuation in
            requests += 1
            pending.append(continuation)
            expected?.fulfill()
            expected = nil
        }
    }

    func translate(_ texts: [String], to target: LingvaLanguage, from source: LingvaLanguage?, key: String,
                   context: String?) async throws -> [String] { texts }
}

/// Records what would be pasted.
@MainActor
private final class RecordingPastes: MicroAppKeyboardSending {
    private(set) var pasted: [String] = []
    private var waited = 0
    private var expected: XCTestExpectation?

    /// Fulfilled by the first paste that no earlier `next()` waited for.
    func next() -> XCTestExpectation {
        let expectation = XCTestExpectation(description: "a paste")
        waited += 1
        if pasted.count >= waited { expectation.fulfill() } else { expected = expectation }
        return expectation
    }

    func send(_ action: MicroAppKeyboardAction, to target: MicroAppTarget?) async throws {
        guard case .paste(let text, _) = action else { return XCTFail("only pastes are expected") }
        pasted.append(text)
        expected?.fulfill()
        expected = nil
    }
}
