import AppKit
import BobukUI
import TingCore
import XCTest
@testable import Ting

/// `Config.keepSearchFor` in launcha: which ways of closing launcha keep its search for the next open, and which
/// start empty. A temporary `TING_CONFIG`, an empty app index and Spotlight, demo Quicklinks, a fake
/// clock and fake hotkeys: no window is shown, no key is posted, no hotkey is registered.
@MainActor
final class LaunchaKeepSearchTests: XCTestCase {
    private var dir: URL!
    private var savedConfig: String?
    private var time = ContinuousClock.now
    private let links = (1...3).map { Quicklink(name: "Demo \($0)", link: "https://example.com/\($0)") }

    override func setUp() async throws {
        _ = NSApplication.shared
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ting-keep-search-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        savedConfig = ProcessInfo.processInfo.environment["TING_CONFIG"]
        setenv("TING_CONFIG", dir.appendingPathComponent("config.json").path, 1)
        time = ContinuousClock.now
    }

    override func tearDown() async throws {
        if let savedConfig { setenv("TING_CONFIG", savedConfig, 1) } else { unsetenv("TING_CONFIG") }
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: Fixtures

    private var services: LaunchaModel.ServiceFactory {
        let home = dir!
        return { policy in
            .init(index: LaunchaAppIndex(home: home, protectedFolders: policy, roots: []),
                  spotlight: LaunchaSpotlight(home: home, protectedFolders: policy, debounce: .zero) { _ in [] })
        }
    }

    private func controller() -> LaunchaController {
        let model = LaunchaModel(opener: ActionRunner(locateLowkey: { nil }),
                                 historyStore: LaunchaHistoryStore(url: dir.appendingPathComponent("history.json")),
                                 consent: LaunchaConsentStore(url: dir.appendingPathComponent("consent.json")),
                                 home: dir, makeServices: services)
        model.now = { [unowned self] in self.time }
        let controller = LaunchaController(model: model, presentsWindow: false)
        var config = Config()
        config.quicklinks = links
        config.keepSearchFor = 30
        controller.configure(config)
        addTeardownBlock { @MainActor in controller.close() }
        return controller
    }

    private final class FakeWindowManager: WindowManaging {
        func run(_ command: WindowCommand, gap: Double, respectStageManager: Bool) async throws {}
    }

    private func key(_ name: String) -> Hotkey { Hotkey(string: name)! }

    /// The app with every panel hotkey, a micro-app, a window command and an empty layout.
    private func app() throws -> (model: AppModel, flow: MicroAppFlowController) {
        let store = ConfigStore(url: dir.appendingPathComponent("config.json"))
        var config = Config()
        config.leader = key("home")
        config.alternateLeader = key("end")
        config.quicklinks = links
        config.keepSearchFor = 30
        config.launcha.hotkey = key("cmd+f1")
        config.lingva.enabled = true
        // The direct API chat connects only when a message is sent: Chatta starts no agent here.
        config.chatta.chatProvider = .openAICompatible
        config.microApps.keepPanelsFor = 30
        config.microHotkeys = [MicroShortcut(micro: "topic", hotkey: key("cmd+f2"))]
        config.windowManagement.shortcuts = [WindowShortcut(command: .leftHalf, hotkey: key("cmd+f3"))]
        config.windowManagement.layouts = [WindowLayout(name: "demo", hotkey: key("cmd+f4"), windows: [])]
        try store.write(config)
        let folder = MicroAppStore.folderURL(configURL: store.url)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try """
        format: ting.microapp/2
        description: Asks for a topic.
        input: none
        params:
          - name: topic
            type: text
            required: true
            prompt: Topic
        steps:
          - text: ${params.topic}
        output:
          to: [panel]

        """.write(to: folder.appendingPathComponent("topic.yaml"), atomically: true, encoding: .utf8)
        let approvals = MicroAppApprovalStore(url: dir.appendingPathComponent("approvals.json"))
        let pasteboard = NSPasteboard(name: .init("io.bobuk.ting.tests." + UUID().uuidString))
        let flow = MicroAppFlowController(approvals: approvals,
                                          values: MicroAppValueStore(url: dir.appendingPathComponent("values.json")),
                                          pasteboard: pasteboard, presentsWindow: false, frontmost: { nil },
                                          linkNotice: MicroAppLinkNoticeStore(url: dir.appendingPathComponent("links.json")))
        flow.scheduleExpiry = { _, _ in {} }
        let model = AppModel(presentsWindows: false, store: store, hotkeys: HotkeyService(register: { _, _ in .active }),
                             windowManager: FakeWindowManager(), accessibilityCheck: { true },
                             toastPresenter: MicroAppRetentionTests.NoToasts(), microAppFlow: flow, launchaServices: services)
        model.start()
        model.settingsOpener = {}
        model.settingsPageOpener = { _ in }
        model.launchaModel.now = { [unowned self] in self.time }
        let entry = try XCTUnwrap(model.microApps.first)
        XCTAssertEqual(entry.issues, [])
        try approvals.approve(id: "topic", hash: entry.contentHash)
        addTeardownBlock { @MainActor in
            flow.close()
            model.launcha.close()
            pasteboard.releaseGlobally()
        }
        return (model, flow)
    }

    /// Opens launcha with a fresh search and the second result selected; returns that row's id.
    private func search(_ launcha: LaunchaController, file: StaticString = #filePath, line: UInt = #line) throws -> LaunchaRow.ID {
        launcha.model.forgetSearch()
        launcha.open()
        launcha.model.query = "demo"
        launcha.model.moveSelection(by: 1)
        let row = try XCTUnwrap(launcha.model.selectedRow, file: file, line: line)
        XCTAssertEqual(row.name, "Demo 2", file: file, line: line)
        return row.id
    }

    private func assertKept(_ launcha: LaunchaController, _ row: LaunchaRow.ID, _ route: String,
                            file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(launcha.isOpen, "\(route) closes launcha", file: file, line: line)
        time += .milliseconds(29_999)
        launcha.open()
        XCTAssertEqual(launcha.model.query, "demo", route, file: file, line: line)
        XCTAssertEqual(launcha.model.selectedRow?.id, row, route, file: file, line: line)
        launcha.close()
    }

    private func assertEmpty(_ launcha: LaunchaController, _ route: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(launcha.isOpen, "\(route) closes launcha", file: file, line: line)
        launcha.open()
        XCTAssertEqual(launcha.model.query, "", route, file: file, line: line)
        XCTAssertEqual(launcha.model.selection, 0, route, file: file, line: line)
        launcha.close()
    }

    // MARK: Controller

    func testFocusLossAndToggleKeepTheSearch() throws {
        let launcha = controller()
        let panel = launcha.makePanel()
        var row = try search(launcha)
        panel.dismiss(.resignedKey)
        assertKept(launcha, row, "focus loss")

        row = try search(launcha)
        launcha.toggle()
        assertKept(launcha, row, "toggle")

        _ = try search(launcha)
        panel.dismiss(.resignedKey)
        time += .seconds(8 * 3600)
        assertEmpty(launcha, "a focus loss before a long sleep")
    }

    /// Hiding the panel resigns key: here that focus loss comes from the hide itself, after each close.
    func testOtherWaysOfClosingStartEmptyEvenWhenHidingLosesFocus() throws {
        let launcha = controller()
        let panel = launcha.makePanel()
        var focusLosses = 0
        launcha.onVisibilityChange = { [weak panel] open in
            guard !open else { return }
            focusLosses += 1
            panel?.dismiss(.resignedKey)
        }
        let commandW = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: panel.windowNumber,
            context: nil, characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13))
        let routes: [(String, () throws -> Void)] = [
            ("plain close", { launcha.close() }),
            ("Esc", { panel.cancelOperation(nil) }),
            ("⌘W", { XCTAssertTrue(panel.performKeyEquivalent(with: commandW)) }),
            ("Close", { try XCTUnwrap(launcha.panelActions().first { $0.action.id == .close }).perform() }),
            ("recover", { launcha.recover() }),
            ("a change of Space", {
                NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
            }),
            ("a change of screens", {
                NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
            }),
        ]
        for (route, close) in routes {
            _ = try search(launcha)
            let before = focusLosses
            try close()
            XCTAssertGreaterThan(focusLosses, before, route)
            assertEmpty(launcha, route)
        }
    }

    func testRecoverForgetsASearchKeptBeforeTheLock() throws {
        let launcha = controller()
        let panel = launcha.makePanel()
        _ = try search(launcha)
        panel.dismiss(.resignedKey)
        launcha.recover()
        assertEmpty(launcha, "recover after a focus loss")
    }

    func testOpeningAResultStartsEmptyAndClosesTheModelBeforeThePanelHides() async throws {
        let launcha = controller()
        let panel = launcha.makePanel()
        var wasOpen: [Bool] = []
        launcha.onVisibilityChange = { [weak launcha, weak panel] open in
            guard !open else { return }
            wasOpen.append(launcha?.isOpen == true)
            panel?.dismiss(.resignedKey)
        }
        launcha.model.clipbawdEnabled = true
        var opened = 0
        launcha.model.onOpenClipbawd = { opened += 1 }
        launcha.open()
        launcha.model.query = "clipbawd"
        await launcha.model.activateSelection()
        XCTAssertEqual(opened, 1)
        XCTAssertEqual(wasOpen, [false])
        assertEmpty(launcha, "opening a result")
    }

    /// The kept query comes back selected in the real field of a panel that is never shown.
    func testKeptQueryIsSelectedInTheField() async throws {
        let launcha = controller()
        let panel = launcha.makePanel()
        _ = try search(launcha)
        panel.dismiss(.resignedKey)
        launcha.open()
        launcha.chrome.focusToken += 1
        let end = ContinuousClock.now + .seconds(15)
        while (panel.firstResponder as? NSTextView)?.string != "demo", ContinuousClock.now < end {
            panel.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        let editor = try XCTUnwrap(panel.firstResponder as? NSTextView)
        XCTAssertEqual(editor.string, "demo")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 4))
    }

    // MARK: Dispatch

    func testLeadersHotkeysAndPanelSwitchesKeepTheSearch() throws {
        let (model, flow) = try app()
        var clock: TimeInterval = 100
        func press(_ slot: HotkeyService.Slot) -> () -> Void {
            { model.hotkeyPressed(slot, at: clock); model.hotkeyReleased(slot) }
        }
        let routes: [(String, () -> Void)] = [
            ("launcha's hotkey", press(.launcha)), ("the leader", press(.leader)),
            ("the alternate leader", press(.alternateLeader)), ("Clipbawd's hotkey", press(.clipbawd)),
            ("Chatta's hotkey", press(.chatta)), ("Emojja's hotkey", press(.emojja)),
            ("Lingva's hotkey", press(.lingva)), ("My Schedule's hotkey", press(.schedule)),
            ("Switch Window's hotkey", press(.windowSwitch)), ("a micro-app's hotkey", press(.micro(0))),
            ("Clipbawd", { model.openClipbawd() }), ("My Schedule", { model.openSchedule() }),
            ("Emojja", { model.openEmojja() }), ("Lingva", { model.openLingva() }),
            ("Switch Window", { model.openWindowSwitch() }), ("App Gallery", { model.openGallery() }),
            ("Chatta", { model.openChatta() }),
        ]
        for (route, run) in routes {
            // Far apart: two leader presses are no double tap.
            clock += 100
            let row = try search(model.launcha)
            run()
            assertKept(model.launcha, row, route)
            model.leader.close()
            flow.close()
        }
        XCTAssertEqual(model.chatta.session.phase, .disconnected)
    }

    func testLeaderDoubleTapFromLaunchaBringsTheSearchBack() throws {
        let (model, _) = try app()
        let row = try search(model.launcha)
        for time in [100, 100.1] {
            model.hotkeyPressed(.leader, at: time)
            model.hotkeyReleased(.leader)
        }
        XCTAssertTrue(model.launcha.isOpen)
        XCTAssertEqual(model.launchaModel.query, "demo")
        XCTAssertEqual(model.launchaModel.selectedRow?.id, row)
    }

    func testTheKeptMicroAppPanelKeepsTheSearch() throws {
        let (model, flow) = try app()
        flow.start(id: "topic")
        flow.dismiss(.resignedKey)
        XCTAssertTrue(flow.isRetained)
        let row = try search(model.launcha)
        model.openLauncha()
        XCTAssertFalse(flow.isRetained)
        assertKept(model.launcha, row, "the kept micro-app panel")
    }

    func testSettingsPauseWakeAndOtherHotkeysStartEmpty() throws {
        let (model, _) = try app()
        let routes: [(String, () -> Void)] = [
            ("⌘,", { model.launcha.onOpenSettings?() }),
            ("pause", { model.isPaused = true; model.isPaused = false }),
            ("wake", { model.repairAfterWake() }),
            ("a window command", { model.hotkeyPressed(.window(0), at: 100) }),
            ("a layout", { model.hotkeyPressed(.layout(0), at: 100) }),
        ]
        for (route, run) in routes {
            _ = try search(model.launcha)
            run()
            assertEmpty(model.launcha, route)
        }
        // The click on the menu bar, or the lock, took the focus first.
        for (route, run) in routes where route == "pause" || route == "wake" {
            _ = try search(model.launcha)
            model.launcha.close(keepSearch: true)
            run()
            assertEmpty(model.launcha, route + " after a focus loss")
        }
    }

    /// The panel a result opens closes launcha again, asking to keep: there is nothing left to keep.
    func testOpeningAPanelFromAResultStartsEmpty() async throws {
        let (model, _) = try app()
        model.launcha.open()
        model.launchaModel.query = "clipbawd"
        XCTAssertEqual(model.launchaModel.selectedRow?.kind, .clipbawd)
        await model.launchaModel.activateSelection()
        XCTAssertTrue(model.clipbawdPanel.isOpen)
        assertEmpty(model.launcha, "a result that opens Clipbawd")
    }
}
