import AppKit
import XCTest
import TingCore
@testable import Ting

/// The menus over the launchers: the status menu from the gear and each panel's actions menu (#99).
/// No launcher window is ever shown and no menu is presented on screen: a temporary `TING_CONFIG`,
/// fake hotkeys and an isolated pasteboard.
@MainActor
final class LauncherMenuGearTests: XCTestCase {
    private var dir: URL!
    private var savedConfig: String?

    override func setUp() async throws {
        _ = NSApplication.shared
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ting-gear-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        savedConfig = ProcessInfo.processInfo.environment["TING_CONFIG"]
        setenv("TING_CONFIG", dir.appendingPathComponent("config.json").path, 1)
    }

    override func tearDown() async throws {
        if let savedConfig { setenv("TING_CONFIG", savedConfig, 1) } else { unsetenv("TING_CONFIG") }
        try? FileManager.default.removeItem(at: dir)
    }

    private func gear() -> (StatusItemController, AppModel, NSView, NSWindow) {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("io.bobuk.ting.tests." + UUID().uuidString))
        let monitor = ClipboardMonitor(pasteboard: pasteboard, frontmost: { nil }, secureInput: { false })
        let history = ClipbawdHistory(monitor: monitor, pasteboard: pasteboard)
        history.configure(ClipbawdSettings())
        for text in ["alpha", "beta", "gamma"] {
            history.record(ClipCapture(types: [ClipboardTypes.plainText], text: text,
                                       representations: [ClipRepresentation(type: ClipboardTypes.plainText, data: Data(text.utf8))]))
        }
        addTeardownBlock { @MainActor in
            history.monitor.stop()
            pasteboard.releaseGlobally()
        }
        let model = AppModel(presentsWindows: false, store: ConfigStore(url: dir.appendingPathComponent("config.json")),
                             hotkeys: HotkeyService(register: { _, _ in .active }), clipbawd: history,
                             scheduleService: QuietSchedule(), openWindows: FakeOpenWindows(SampleWindows.all),
                             accessibilityCheck: { true })
        let controller = StatusItemController(model: model, makesStatusItem: false, openSettings: {}, openWelcome: {})
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
        window.contentView = view
        return (controller, model, view, window)
    }

    private func waitUntil(_ message: String, _ condition: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(3)
        while !condition() {
            guard ContinuousClock.now < end else { return XCTFail("Timed out waiting for \(message)") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testGearKeepsSelectaOpenInItsNestedPath() {
        let (controller, model, view, window) = gear()
        defer { withExtendedLifetime(window) {} }
        var config = Config()
        let child = Item(key: "c", label: "C", action: .url("https://example.com/c"))
        config.items = [Item(key: "g", label: "G", action: .group([child]))]
        model.leader.configure(config)
        model.leader.leaderPressed(at: 1)
        model.leader.leaderReleased()
        model.leader.select("g")
        XCTAssertEqual(model.leader.session.path, ["g"])
        let items = model.leader.session.items
        var whilePresented = false
        controller.popUp(from: view) { _, _ in
            whilePresented = model.leader.isOpen && model.isMenuTracking
                && model.leader.session.path == ["g"] && model.leader.session.items == items
        }
        XCTAssertTrue(whilePresented)
        XCTAssertTrue(model.leader.isOpen)
        XCTAssertEqual(model.leader.session.path, ["g"])
        XCTAssertEqual(model.leader.session.items, items)
        XCTAssertFalse(model.isMenuTracking)
    }

    func testGearKeepsLaunchaOpenWithItsQuery() {
        let (controller, model, view, window) = gear()
        defer { withExtendedLifetime(window) {} }
        model.launcha.open()
        model.launcha.model.query = "safari"
        XCTAssertTrue(model.launcha.isOpen)
        var whilePresented = false
        controller.popUp(from: view) { _, _ in
            whilePresented = model.launcha.isOpen && model.isMenuTracking && model.launcha.model.query == "safari"
        }
        XCTAssertTrue(whilePresented)
        XCTAssertTrue(model.launcha.isOpen)
        XCTAssertEqual(model.launcha.model.query, "safari")
        model.launcha.close()
    }

    /// The menu-bar menu is unchanged by the actions menu that shares its items.
    func testStatusMenuKeepsItsItemsInTheirOrder() throws {
        let (controller, model, _, window) = gear()
        defer { withExtendedLifetime(window) {} }
        let menu = NSMenu()
        controller.menuNeedsUpdate(menu)
        let titles = menu.items.map { $0.isSeparatorItem ? "—" : $0.title.components(separatedBy: " (").first! }
        XCTAssertEqual(Array(titles.dropFirst()), ["—", "Open launcha", "Open Clipbawd", "Open My Schedule", "Open Chatta",
                                                   "Open Emojja", "Open Scratchpad", "Fire Poppa", "Switch Window", "—", "Pause Ting", "—",
                                                   "Settings…", "Tools", "—", "Ting", "Quit Ting"])
        XCTAssertTrue(titles.first?.hasPrefix("Leader: ") ?? false)
        XCTAssertEqual(menu.items.first { $0.title == "Settings…" }?.keyEquivalent, ",")
        XCTAssertEqual(menu.items.first { $0.title == "Quit Ting" }?.keyEquivalent, "q")
        // The status menu's items keep their own targets: they are not the actions menu's.
        let launcha = try XCTUnwrap(menu.items.first { $0.title.hasPrefix("Open launcha") })
        XCTAssertTrue(launcha.target === controller)
        XCTAssertEqual(launcha.action.map(NSStringFromSelector), "openLauncha")
        XCTAssertNil(launcha.representedObject)
        model.isPaused = true
        controller.menuNeedsUpdate(menu)
        XCTAssertNil(menu.items.first { $0.title.hasPrefix("Open launcha") }?.action, "paused: disabled")
        XCTAssertEqual(menu.items.first { $0.title == "Pause Ting" }?.state, .on)
    }

    /// The actions menu (the gear and ⌘K) over every panel: each keeps its input and selection.
    func testActionsMenuKeepsEveryPanelOpenWithItsInputAndSelection() async throws {
        let (controller, model, _, window) = gear()
        defer { withExtendedLifetime(window) {} }
        model.start()
        model.update {
            $0.items = [.url("n", "Project Notes", "https://example.com/notes"),
                        Item(key: "g", label: "Demo group", action: .group([.url("d", "Docs", "https://example.com/docs"),
                                                                            .url("e", "Examples", "https://example.com/examples")]))]
        }
        var presented: [String] = []
        var check: () -> Bool = { false }
        var held: [Bool] = []
        controller.presentMenu = { menu, _ in
            presented.append(menu.title)
            held.append(check() && model.isMenuTracking)
        }

        model.leader.leaderPressed(at: 1)
        model.leader.leaderReleased()
        model.leader.select("g")
        model.leader.session.moveSelection(by: 1)
        let selecta = { model.leader.isOpen && model.leader.session.path == ["g"] && model.leader.session.selection == 1 }
        check = selecta
        model.showPanelActions(.selecta)
        XCTAssertTrue(selecta())
        model.leader.close()

        model.launcha.open()
        model.launcha.model.query = "ting-gear-demo"
        let launcha = { model.launcha.isOpen && model.launcha.model.query == "ting-gear-demo" }
        check = launcha
        model.showPanelActions(.launcha)
        XCTAssertTrue(launcha())
        model.launcha.close()

        model.clipbawdPanel.open()
        model.clipbawdPanel.state.query = "a"
        model.clipbawdPanel.state.move(by: 1)
        let selectedClip = model.clipbawdPanel.state.selected?.id
        XCTAssertNotNil(selectedClip)
        let clipbawd = { model.clipbawdPanel.isOpen && model.clipbawdPanel.state.query == "a"
            && model.clipbawdPanel.state.selected?.id == selectedClip }
        check = clipbawd
        model.showPanelActions(.clipbawd)
        XCTAssertTrue(clipbawd())
        model.clipbawdPanel.close()

        model.emojja.open()
        model.emojja.state.query = "smile"
        model.emojja.state.move(.right)
        let position = model.emojja.state.position
        let emojja = { model.emojja.isOpen && model.emojja.state.query == "smile" && model.emojja.state.position == position }
        check = emojja
        model.showPanelActions(.emojja)
        XCTAssertTrue(emojja())
        model.emojja.close()

        model.schedule.open()
        try await waitUntil("the calendar") { model.schedule.model.selectedEvent != nil }
        model.schedule.model.selectEvent("lunch")
        let schedule = { model.schedule.isOpen && model.schedule.model.selectedEvent?.id == "lunch" }
        check = schedule
        model.showPanelActions(.schedule)
        XCTAssertTrue(schedule())
        model.schedule.close()

        model.windowSwitch.open()
        try await waitUntil("the windows") { !model.windowSwitch.state.rows.isEmpty && !model.windowSwitch.state.isLoading }
        model.windowSwitch.state.query = "o"
        model.windowSwitch.state.move(by: 1)
        let row = model.windowSwitch.state.selected?.id
        let windows = { model.windowSwitch.isOpen && model.windowSwitch.state.query == "o" && model.windowSwitch.state.selected?.id == row }
        check = windows
        model.showPanelActions(.windowSwitch)
        XCTAssertTrue(windows())
        model.windowSwitch.close()

        model.chatta.session.draft = "Draft kept"
        let chatta = { model.chatta.session.draft == "Draft kept" }
        check = chatta
        model.showPanelActions(.chatta)
        XCTAssertTrue(chatta())

        XCTAssertEqual(presented, ["selecta Actions", "launcha Actions", "Clipbawd Actions", "Emojja Actions",
                                   "My Schedule Actions", "Switch Window Actions", "Chatta Actions"])
        XCTAssertEqual(held, Array(repeating: true, count: 7), "each panel waits under its menu with its input and selection")
        XCTAssertFalse(model.isMenuTracking)

        // A closed panel has no actions menu.
        model.showPanelActions(.launcha)
        XCTAssertEqual(presented.count, 7)
    }
}
