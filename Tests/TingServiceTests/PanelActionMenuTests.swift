import AppKit
import XCTest
import TingCore
import BobukSystem
import BobukUI
@testable import Ting

/// A calendar without EventKit: a meeting in half an hour and an event without a link after it.
/// Shared by the actions-menu tests.
actor QuietSchedule: ScheduleServing {
    let data: ScheduleData
    private(set) var loads = 0

    /// Without `now` both events are still today, whenever the test runs: Week shows no later week.
    init(now fixed: Date? = nil) {
        let now = fixed ?? Date()
        let today = ScheduleDates.day(1, after: now, calendar: .autoupdatingCurrent).timeIntervalSince(now)
        let pace = fixed == nil ? min(1, today / 9_001) : 1
        let meeting = ScheduleMeetingLink(url: URL(string: "https://meet.google.com/abc-defg-hij")!, platform: .googleMeet)
        data = ScheduleData(access: .fullAccess,
                            calendars: [ScheduleCalendarInfo(id: "work", title: "Work", source: "iCloud", colorHex: "FF8800")],
                            events: [ScheduleEvent(id: "sync", calendarID: "work", calendarTitle: "Work", title: "Demo sync",
                                                   meeting: meeting, start: now.addingTimeInterval(1_800 * pace), end: now.addingTimeInterval(3_600 * pace)),
                                     ScheduleEvent(id: "lunch", calendarID: "work", calendarTitle: "Work", title: "Demo lunch",
                                                   start: now.addingTimeInterval(7_200 * pace), end: now.addingTimeInterval(9_000 * pace))])
    }

    func load(from start: Date, to end: Date, calendarIDs: [String]?, meetingHosts: [ScheduleMeetingHost]) async throws -> ScheduleData {
        loads += 1
        return data
    }

    func requestAccess() async throws -> ScheduleAccess { data.access }
}

/// The actions menu of Ting's panels (#99): opened by ⌘K and the gear over the open panel, which keeps
/// the keyboard, closed by Esc, and each item running its key's handler once.
/// A temporary `TING_CONFIG`, fake hotkeys, isolated pasteboards, fake calendars and windows, and an
/// injected presentation of the list: no window is shown on a display and no key is posted.
@MainActor
final class PanelActionMenuTests: XCTestCase {
    private var dir: URL!
    private var savedConfig: String?
    /// Kept alive for the test: the model holds its status menu weakly.
    private var statusMenus: [StatusItemController] = []

    override func setUp() async throws {
        _ = NSApplication.shared
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ting-panel-menu-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        savedConfig = ProcessInfo.processInfo.environment["TING_CONFIG"]
        setenv("TING_CONFIG", dir.appendingPathComponent("config.json").path, 1)
    }

    override func tearDown() async throws {
        if let savedConfig { setenv("TING_CONFIG", savedConfig, 1) } else { unsetenv("TING_CONFIG") }
        statusMenus = []
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: Fixtures

    /// What the injected menu presentation saw, and what Settings opened.
    private final class Spy {
        var presented: [NSMenu] = []
        /// The gear each menu opened from.
        var gears: [NSView?] = []
        var pages: [SettingsPage] = []
        var settings = 0
        /// The list shown last.
        var list: PanelActionsWindow?
        /// Runs as a list shows; it stays open afterwards unless this chooses an item or closes it.
        var whilePresented: (NSMenu) -> Void = { _ in }
    }

    private func clipHistory(_ texts: [String] = []) -> (ClipbawdHistory, NSPasteboard) {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("io.bobuk.ting.tests." + UUID().uuidString))
        let monitor = ClipboardMonitor(pasteboard: pasteboard, frontmost: { nil }, secureInput: { false })
        let history = ClipbawdHistory(monitor: monitor, pasteboard: pasteboard)
        history.configure(ClipbawdSettings())
        addTeardownBlock { @MainActor in
            history.monitor.stop()
            pasteboard.releaseGlobally()
        }
        for text in texts {
            history.record(ClipCapture(types: [ClipboardTypes.plainText], text: text,
                                       representations: [ClipRepresentation(type: ClipboardTypes.plainText, data: Data(text.utf8))]))
        }
        return (history, pasteboard)
    }

    /// The app on the temporary config with fake hotkeys, fake Settings openers and an injected menu.
    private func appModel(register: @escaping (Hotkey, HotkeyService.Slot) -> HotkeyService.Status = { _, _ in .active },
                          clips: [String] = []) -> (AppModel, StatusItemController, Spy) {
        let spy = Spy()
        let model = AppModel(presentsWindows: false, store: ConfigStore(url: dir.appendingPathComponent("config.json")),
                             hotkeys: HotkeyService(register: register), clipbawd: clipHistory(clips).0,
                             scheduleService: QuietSchedule(), openWindows: FakeOpenWindows(SampleWindows.all),
                             accessibilityCheck: { true })
        model.start()
        model.update {
            $0.items = [.url("n", "Project Notes", "https://example.com/notes"),
                        Item(key: "g", label: "Demo group", action: .group([.url("d", "Docs", "https://example.com/docs"),
                                                                            .url("e", "Examples", "https://example.com/examples")]))]
            $0.schedule.showInSelecta = false
        }
        model.settingsOpener = { spy.settings += 1 }
        model.settingsPageOpener = { spy.pages.append($0) }
        let status = StatusItemController(model: model, makesStatusItem: false, openSettings: { spy.settings += 1 }, openWelcome: {})
        status.presentActions = { list, gear in
            spy.list = list
            spy.presented.append(list.actions.menu)
            spy.gears.append(gear)
            spy.whilePresented(list.actions.menu)
        }
        statusMenus.append(status)
        return (model, status, spy)
    }

    /// The long limit is for a busy Mac; a wait ends as soon as its condition holds.
    private func waitUntil(_ message: String, _ condition: () async -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(15)
        while !(await condition()) {
            guard ContinuousClock.now < end else { return XCTFail("Timed out waiting for \(message)") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Opens the panel of `kind` in the model and builds its real panel without showing it; nil for
    /// Chatta, whose ⌘K is a SwiftUI shortcut beside its ⌘N.
    private func open(_ kind: PanelKind, in model: AppModel) async throws -> BobukPanel? {
        switch kind {
        case .selecta:
            model.leader.leaderPressed(at: 1)
            model.leader.leaderReleased()
            return model.leader.makePanel()
        case .launcha:
            model.launcha.open()
            return model.launcha.makePanel()
        case .clipbawd:
            model.clipbawdPanel.open()
            return model.clipbawdPanel.makePanel()
        case .schedule:
            model.schedule.open()
            return model.schedule.makePanel()
        case .emojja:
            model.emojja.open()
            return model.emojja.makePanel()
        case .lingva:
            model.lingva.open()
            return model.lingva.makePanel()
        case .windowSwitch:
            model.windowSwitch.open()
            try await waitUntil("the windows") { !model.windowSwitch.state.rows.isEmpty }
            return model.windowSwitch.makePanel()
        case .chatta:
            return nil
        }
    }

    private func isOpen(_ kind: PanelKind, in model: AppModel) -> Bool {
        switch kind {
        case .selecta: model.leader.isOpen
        case .launcha: model.launcha.isOpen
        case .clipbawd: model.clipbawdPanel.isOpen
        case .schedule: model.schedule.isOpen
        case .emojja: model.emojja.isOpen
        case .lingva: model.lingva.isOpen
        case .windowSwitch: model.windowSwitch.isOpen
        case .chatta: true
        }
    }

    /// What the panel's footer gear calls: the controller's `onShowActions`, or Chatta's `showActions`.
    private func gear(_ kind: PanelKind, in model: AppModel) -> (() -> Void)? {
        switch kind {
        case .selecta: model.leader.onShowActions
        case .launcha: model.launcha.onShowActions
        case .clipbawd: model.clipbawdPanel.onShowActions
        case .schedule: model.schedule.onShowActions
        case .emojja: model.emojja.onShowActions
        case .lingva: model.lingva.onShowActions
        case .windowSwitch: model.windowSwitch.onShowActions
        case .chatta: model.chatta.showActions
        }
    }

    private func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = [], repeat isARepeat: Bool = false,
                     in window: NSWindow? = nil) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                       windowNumber: window?.windowNumber ?? 0, context: nil, characters: characters,
                                       charactersIgnoringModifiers: characters, isARepeat: isARepeat, keyCode: code))
    }

    private func commandK(repeat isARepeat: Bool = false, _ flags: NSEvent.ModifierFlags = .command) throws -> NSEvent {
        try key(40, flags.contains(.shift) ? "K" : "k", flags, repeat: isARepeat)
    }

    private func item(_ title: String, in menu: NSMenu) -> NSMenuItem? {
        for item in menu.items {
            let shown = PanelActionMenu.title(of: item)
            if shown == title || shown.hasPrefix(title + " (") { return item }
            if let submenu = item.submenu, let found = self.item(title, in: submenu) { return found }
        }
        return nil
    }

    /// Chooses an item as a click on its row does.
    private func choose(_ title: String, in menu: NSMenu, file: StaticString = #filePath, line: UInt = #line) {
        guard let item = item(title, in: menu), let owner = item.menu else {
            return XCTFail("No \(title) in \(menu.items.map(\.title))", file: file, line: line)
        }
        owner.performActionForItem(at: owner.index(of: item))
    }

    private func titles(_ menu: NSMenu) -> [String] { menu.items.map { $0.isSeparatorItem ? "—" : PanelActionMenu.title(of: $0) } }

    /// The items as `toggleActions` builds them, without a list: a standalone panel's own part.
    private func menu(_ kind: PanelKind, _ actions: [PanelMenuAction], settings: @escaping () -> Void = {}) -> PanelActionMenu {
        PanelActionMenu(kind: kind, actions: actions, openSettings: settings, shared: [])
    }

    private func run(_ title: String, _ menu: PanelActionMenu, file: StaticString = #filePath, line: UInt = #line) {
        choose(title, in: menu.menu, file: file, line: line)
    }

    // MARK: Opening and closing

    func testCommandKAndTheGearToggleTheListOverEveryPanelWhichStaysOpen() async throws {
        try XCTSkipUnless(KeyTranslator.latin(40) == "k", "⌘K is read by the Latin layout")
        let (model, status, spy) = appModel()
        for kind in PanelKind.allCases {
            let panel = try await open(kind, in: model)
            let before = spy.presented.count
            if let panel {
                XCTAssertTrue(panel.performKeyEquivalent(with: try commandK()), "\(kind): ⌘K is taken")
            } else {
                model.chatta.showActions()
            }
            XCTAssertEqual(spy.presented.count, before + 1, "\(kind): ⌘K opens one list")
            XCTAssertEqual(spy.presented.last?.title, "\(kind.title) Actions")
            let list = try XCTUnwrap(status.openActions, "\(kind)")
            XCTAssertTrue(list.takes(try commandK(repeat: true)))
            XCTAssertTrue(list.isOpen, "\(kind): a held ⌘K does not close what it opened")
            XCTAssertTrue(list.takes(try commandK()))
            XCTAssertNil(status.openActions, "\(kind): ⌘K again closes the list")
            XCTAssertTrue(isOpen(kind, in: model), "\(kind)")

            try XCTUnwrap(gear(kind, in: model), "\(kind)")()
            XCTAssertEqual(spy.presented.count, before + 2, "\(kind): the gear opens the same list")
            XCTAssertEqual(titles(spy.presented[before + 1]), titles(spy.presented[before]))
            try XCTUnwrap(gear(kind, in: model), "\(kind)")()
            XCTAssertEqual(spy.presented.count, before + 2, "\(kind): the gear again closes it")
            XCTAssertNil(status.openActions, "\(kind)")
            XCTAssertTrue(isOpen(kind, in: model), "\(kind)")

            if let panel {
                // A held ⌘K opens no list; ⌥⌘K and ⌃⌘K are not its keys.
                _ = panel.performKeyEquivalent(with: try commandK(repeat: true))
                _ = panel.performKeyEquivalent(with: try commandK([.command, .option]))
                _ = panel.performKeyEquivalent(with: try commandK([.command, .control]))
                if kind != .launcha { _ = panel.performKeyEquivalent(with: try commandK([.command, .shift])) }
                XCTAssertEqual(spy.presented.count, before + 2, "\(kind)")
            }
        }
    }

    func testKeysInTheListMoveOpenAndClose() async throws {
        let (model, status, spy) = appModel()
        _ = try await open(.launcha, in: model)
        model.launcha.model.query = "ting-list-demo"
        model.launcha.onShowActions?()
        let list = try XCTUnwrap(spy.list)
        let selected = { list.state.selected.map(PanelActionMenu.title(of:)) }
        let selectable = list.actions.menu.items.filter(PanelActionsListState.isSelectable)
        XCTAssertTrue(list.state.selected === selectable.first)
        XCTAssertTrue(list.takes(try key(VirtualKey.up, "\u{F700}", [.function, .numericPad])))
        XCTAssertTrue(list.state.selected === selectable.first, "no wrap")
        XCTAssertTrue(list.takes(try key(VirtualKey.down, "\u{F701}", [.function, .numericPad])))
        XCTAssertTrue(list.state.selected === selectable[1], "separators and disabled rows are skipped")

        // Tools opens in place, with → and ↩, and ← goes back to it.
        for open in [try key(VirtualKey.right, "\u{F703}"), try key(VirtualKey.returnKey, "\r")] {
            list.state.select(try XCTUnwrap(item("Tools", in: list.actions.menu)))
            XCTAssertTrue(list.takes(open))
            XCTAssertEqual(selected(), "Open Config File")
            XCTAssertEqual(list.state.parent.map(PanelActionMenu.title(of:)), "Tools")
            XCTAssertTrue(list.takes(try key(VirtualKey.left, "\u{F702}")))
            XCTAssertEqual(selected(), "Tools")
            XCTAssertNil(list.state.parent)
        }

        XCTAssertTrue(list.takes(try key(0, "a")), "typing does not reach the panel")
        XCTAssertTrue(list.isOpen)
        XCTAssertTrue(list.takes(try key(VirtualKey.escape, "\u{1b}")))
        XCTAssertNil(status.openActions)
        XCTAssertTrue(model.launcha.isOpen, "Esc closes only the list")
        XCTAssertEqual(model.launcha.model.query, "ting-list-demo")

        // A shortcut of the panel closes the list and goes on to the panel.
        model.launcha.onShowActions?()
        XCTAssertFalse(try XCTUnwrap(status.openActions).takes(try key(VirtualKey.returnKey, "\r", .command)))
        XCTAssertNil(status.openActions)
    }

    /// ⌥T is T to selecta, which would run its binding.
    func testOnlyThePanelsOwnShortcutsLeaveTheList() async throws {
        let (model, status, _) = appModel(clips: ["alpha"])
        _ = try await open(.selecta, in: model)
        model.leader.onShowActions?()
        let selecta = try XCTUnwrap(status.openActions)
        for flags in [NSEvent.ModifierFlags.option, .control, .shift] {
            XCTAssertTrue(selecta.takes(try key(45, "n", flags)))
            XCTAssertTrue(selecta.takes(try key(VirtualKey.returnKey, "\r", flags)), "not a shortcut of the selected row")
        }
        XCTAssertTrue(selecta.isOpen)
        XCTAssertTrue(selecta.takes(try key(VirtualKey.escape, "\u{1b}", .option)))
        XCTAssertFalse(selecta.isOpen)
        XCTAssertTrue(model.leader.isOpen, "⌥Esc too closes only the list")
        model.leader.close()

        for (kind, flags) in [(PanelKind.clipbawd, NSEvent.ModifierFlags.shift), (.emojja, .option)] {
            for code in [VirtualKey.returnKey, VirtualKey.keypadEnter] {
                _ = try await open(kind, in: model)
                try XCTUnwrap(gear(kind, in: model))()
                XCTAssertFalse(try XCTUnwrap(status.openActions).takes(try key(code, "\r", flags)), "\(kind)")
                XCTAssertNil(status.openActions, "\(kind)")
            }
        }
    }

    func testARestingPointerDoesNotSelectTheRowThatMovedUnderIt() throws {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for title in ["A", "B", "C"] { menu.addItem(withTitle: title, action: nil, keyEquivalent: "") }
        let state = PanelActionsListState(menu: menu, pointer: NSPoint(x: 5, y: 5))
        state.move(by: 1)
        XCTAssertTrue(state.scrollTarget === menu.items[1])
        state.hover(menu.items[2], at: NSPoint(x: 5, y: 5))
        XCTAssertTrue(state.selected === menu.items[1])
        state.hover(menu.items[2], at: NSPoint(x: 5, y: 6))
        XCTAssertTrue(state.selected === menu.items[2])
        XCTAssertNil(state.scrollTarget, "the pointer does not scroll")
        XCTAssertEqual(state.spokenSelection, "C, 3 of 3")
    }

    func testAnotherSpaceClosesTheList() async throws {
        let (model, status, _) = appModel()
        let opened = try await open(.launcha, in: model)
        let list = try XCTUnwrap(status.toggleActions(.launcha, actions: [], in: try XCTUnwrap(opened)) {})
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        XCTAssertFalse(list.isOpen)
        XCTAssertNil(status.openActions)
    }

    func testAChosenItemRunsOnceWithTheListClosed() async throws {
        let (model, status, spy) = appModel(clips: ["alpha", "beta", "gamma"])
        _ = try await open(.emojja, in: model)
        let section = try XCTUnwrap(model.emojja.state.position?.section)
        model.emojja.onShowActions?()
        choose("Next Group", in: try XCTUnwrap(spy.presented.last))
        XCTAssertNil(status.openActions)
        XCTAssertEqual(model.emojja.state.position?.section, section + 1, "one group, once")
        XCTAssertTrue(model.emojja.isOpen)
        model.emojja.close()

        _ = try await open(.clipbawd, in: model)
        XCTAssertEqual(model.clipbawdPanel.state.results.map(\.title), ["gamma", "beta", "alpha"])
        model.clipbawdPanel.onShowActions?()
        let list = try XCTUnwrap(status.openActions)
        list.state.select(try XCTUnwrap(item("Remove from History", in: list.actions.menu)))
        XCTAssertTrue(list.takes(try key(VirtualKey.returnKey, "\r")))
        XCTAssertNil(status.openActions)
        XCTAssertEqual(model.clipbawdPanel.state.results.map(\.title), ["beta", "alpha"], "removes one item")
        XCTAssertTrue(model.clipbawdPanel.isOpen)
    }

    // MARK: Settings…

    func testSettingsOpensThePanelsOwnPageAsCommandCommaDoes() async throws {
        let (model, _, spy) = appModel()
        let commaReadsLatin = KeyTranslator.latin(43) == ","
        for kind in PanelKind.allCases {
            spy.pages = []
            let panel = try await open(kind, in: model)
            spy.whilePresented = { menu in
                XCTAssertEqual(self.item("Settings…", in: menu).flatMap(PanelActionMenu.keys(of:)), "⌘,")
                self.choose("Settings…", in: menu)
            }
            try XCTUnwrap(gear(kind, in: model))()
            XCTAssertEqual(spy.pages, [kind.settingsPage], "\(kind): \(kind.settingsPage.title)")
            if kind != .chatta { XCTAssertFalse(isOpen(kind, in: model), "\(kind): Settings closes the launchers, as before") }
            spy.whilePresented = { _ in }

            // ⌘, still goes straight to the same page, without the menu.
            guard commaReadsLatin, kind != .chatta else { continue }
            let presented = spy.presented.count
            let again = try await open(kind, in: model)
            XCTAssertTrue(try XCTUnwrap(again ?? panel).performKeyEquivalent(with: try key(43, ",", .command)))
            XCTAssertEqual(spy.pages, [kind.settingsPage, kind.settingsPage], "\(kind): ⌘,")
            XCTAssertEqual(spy.presented.count, presented)
        }
        XCTAssertEqual(spy.settings, 0, "every panel has a page of its own")
    }

    // MARK: The status menu's items

    func testTheStatusMenusItemsFollowTheActionsAndSettingsInItsOrder() async throws {
        let (model, status, spy) = appModel()
        let launchaKey = try XCTUnwrap(Hotkey(string: "ctrl+option+f13"))
        model.update { $0.launcha.hotkey = launchaKey }
        _ = try await open(.launcha, in: model)
        model.launcha.onShowActions?()
        let menu = try XCTUnwrap(spy.presented.last)
        let all = titles(menu)
        let settings = try XCTUnwrap(all.firstIndex(of: "Settings…"))
        XCTAssertEqual(Array(all[..<settings]), ["Open", "Show in Finder", "Set Global Shortcut…", "—", "Jump to Files", "—"],
                       "the selected row's actions, then the panel's")
        let statusMenu = NSMenu()
        status.menuNeedsUpdate(statusMenu)
        let opens = titles(statusMenu).filter { $0.hasPrefix("Open ") }
        XCTAssertEqual(opens.map { $0.components(separatedBy: " (").first! },
                       ["Open launcha", "Open Clipbawd", "Open My Schedule", "Open Chatta", "Open Emojja", "Open Scratchpad"])
        XCTAssertEqual(Array(all[(settings + 1)...]), ["—"] + opens + ["—", "Pause Ting", "—", "Tools"],
                       "the status menu's items, in its order, without Fire Poppa, Switch Window or Quit")
        XCTAssertEqual(all.filter { $0.hasPrefix("Open launcha") }, ["Open launcha (\(launchaKey.display))"], "its hotkey label")

        let selectors = ["Open launcha": "openLauncha", "Open Clipbawd": "openClipbawd", "Open My Schedule": "openSchedule",
                         "Open Chatta": "openChatta", "Open Emojja": "openEmojja", "Open Scratchpad": "openScratchpad", "Pause Ting": "togglePause",
                         "Open Config File": "openConfig", "Configure Ting with Chatta": "configureWithChatta",
                         "Copy Agent Prompt": "copyAgentPrompt", "Reload Config and Micro-apps": "reloadConfig"]
        for (title, selector) in selectors {
            let entry = try XCTUnwrap(item(title, in: menu), title)
            let choice = try XCTUnwrap(PanelActionMenu.choice(of: entry), title)
            XCTAssertEqual(choice.selector.map(NSStringFromSelector), selector, title)
            if case .send(_, let target) = choice.kind { XCTAssertTrue(target === status, title) } else { XCTFail(title) }
            XCTAssertTrue(entry.isEnabled, title)
        }
        XCTAssertEqual(item("Tools", in: menu)?.submenu.map(titles),
                       ["Open Config File", "Configure Ting with Chatta", "Copy Agent Prompt", "Reload Config and Micro-apps"])
        XCTAssertNil(item("Needs Attention", in: menu), "no problem, no Needs Attention")

        // A chosen status item runs as it does from the menu bar.
        choose("Pause Ting", in: menu)
        XCTAssertTrue(model.isPaused)
        XCTAssertNil(status.openActions)

        // Paused: the panels cannot open; Pause Ting is checked. The same builder as the status menu.
        let paused = PanelActionMenu(kind: .launcha, actions: [], openSettings: {}, shared: status.panelMenuItems())
        for title in ["Open launcha", "Open Clipbawd", "Open My Schedule", "Open Chatta", "Open Emojja"] {
            XCTAssertEqual(item(title, in: paused.menu)?.isEnabled, false, title)
        }
        XCTAssertEqual(item("Pause Ting", in: paused.menu)?.state, .on)
        XCTAssertEqual(item("Pause Ting", in: paused.menu)?.isEnabled, true)
        model.isPaused = false

        // Clipbawd off: no item, as in the status menu.
        model.update { $0.clipbawd.enabled = false }
        let off = PanelActionMenu(kind: .launcha, actions: [], openSettings: {}, shared: status.panelMenuItems())
        XCTAssertNil(item("Open Clipbawd", in: off.menu))
        XCTAssertEqual(PanelActionMenu.keys(of: try XCTUnwrap(item("Settings…", in: off.menu))), "⌘,")
    }

    func testNeedsAttentionListsTheStatusMenusProblems() throws {
        let (model, status, _) = appModel(register: { _, _ in .failed("Taken by another app.") })
        model.update { $0.launcha.hotkey = Hotkey(string: "ctrl+option+f13") }
        XCTAssertNotNil(model.launchaHotkeyProblem)
        XCTAssertTrue(model.needsAttention)
        let menu = PanelActionMenu(kind: .selecta, actions: model.leader.panelActions(), openSettings: {},
                                   shared: status.panelMenuItems())
        let all = titles(menu.menu)
        let attention = try XCTUnwrap(item("Needs Attention", in: menu.menu))
        XCTAssertEqual(all.suffix(2), ["Needs Attention", "Tools"])
        let problems = try XCTUnwrap(attention.submenu)
        XCTAssertTrue(problems.items.contains { $0.title.contains("Taken by another app.") })
        XCTAssertFalse(problems.items.first?.isEnabled ?? true, "a problem is a note")
        let open = try XCTUnwrap(item("Open Settings…", in: problems))
        XCTAssertEqual(PanelActionMenu.choice(of: open)?.selector.map(NSStringFromSelector), "showSettings")
        let statusMenu = NSMenu()
        status.menuNeedsUpdate(statusMenu)
        XCTAssertEqual(statusMenu.items.first { $0.title == "Needs Attention" }?.submenu.map(titles), problems.items.map {
            $0.isSeparatorItem ? "—" : $0.title
        }, "the same problems as the status menu")
    }

    // MARK: Each panel's actions against its keys

    func testSelectaActionsDoWhatTheirKeysDo() throws {
        let controller = LeaderController(presentsWindow: false)
        var config = Config()
        config.items = [.url("n", "Project Notes", "https://example.com/notes"),
                        Item(key: "g", label: "Demo group", action: .group([.url("d", "Docs", "https://example.com/docs")]))]
        controller.configure(config)
        var ran: [String] = []
        controller.onRun = { ran.append($0.key) }
        let panel = controller.makePanel()
        func open() {
            controller.leaderPressed(at: Double(ran.count * 10 + 1))
            controller.leaderReleased()
        }
        open()
        XCTAssertEqual(menu(.selecta, controller.panelActions()).titles, ["Open", "—", "Settings…"])
        run("Open", menu(.selecta, controller.panelActions()))
        XCTAssertEqual(ran, ["n"])
        open()
        panel.sendEvent(try key(VirtualKey.returnKey, "\r"))
        XCTAssertEqual(ran, ["n", "n"], "↩ runs the same binding")

        open()
        controller.select("g")
        let group = menu(.selecta, controller.panelActions())
        XCTAssertEqual(group.titles, ["Open", "—", "Back", "—", "Settings…"])
        XCTAssertEqual(PanelActionMenu.keys(of: try XCTUnwrap(group.item(titled: "Back"))), "←")
        run("Back", group)
        XCTAssertEqual(controller.session.path, [])
        controller.select("g")
        panel.sendEvent(try key(VirtualKey.left, "\u{F702}", [.function, .numericPad]))
        XCTAssertEqual(controller.session.path, [], "← goes up as Back does")
        controller.close()
    }

    func testSelectaCalendarJumpsAndEventKeysFollowTheSelection() async throws {
        let now = Date()
        let service = QuietSchedule(now: now)
        // A minute before the meeting: selecta shows it as the next event.
        let glance = ScheduleGlance(events: try await service.load(from: now, to: now, calendarIDs: nil, meetingHosts: []).events,
                                    now: now.addingTimeInterval(1_740))
        let controller = LeaderController(presentsWindow: false)
        var config = Config()
        config.items = [.url("n", "Project Notes", "https://example.com/notes")]
        config.schedule.selectaPosition = .bottom
        controller.configure(config)
        controller.readScheduleGlance = { glance }
        var opened: [String] = []
        controller.onOpenScheduleEvent = { opened.append($0); return false }
        let panel = controller.makePanel()
        controller.leaderPressed(at: 1)
        controller.leaderReleased()
        XCTAssertFalse(controller.session.scheduleRows.isEmpty)
        let onBinding = menu(.selecta, controller.panelActions())
        XCTAssertEqual(onBinding.titles, ["Open", "—", "Jump to Bindings", "Jump to Calendar", "—", "Settings…"])
        XCTAssertEqual(PanelActionMenu.keys(of: try XCTUnwrap(onBinding.item(titled: "Jump to Calendar"))), "⌘↓")
        run("Jump to Calendar", onBinding)
        let event = try XCTUnwrap(controller.session.selectedScheduleRow?.event.id)
        let onEvent = menu(.selecta, controller.panelActions())
        XCTAssertFalse(onEvent.titles.contains("Open"), "an event has its own keys")
        let openEvent = try XCTUnwrap(onEvent.item(titled: "Open Event"))
        XCTAssertEqual(PanelActionMenu.keys(of: openEvent), controller.session.openScheduleShortcut.display, "the configured key")
        XCTAssertEqual(onEvent.item(titled: "Jump to Bindings").flatMap(PanelActionMenu.keys(of:)), "⌘↑")
        run("Open Event", onEvent)
        XCTAssertEqual(opened, [event])
        run("Jump to Bindings", menu(.selecta, controller.panelActions()))
        XCTAssertEqual(controller.session.selectedItem?.key, "n")
        // ⌘↓ through the panel's key equivalents lands on the same event.
        XCTAssertTrue(panel.performKeyEquivalent(with: try key(VirtualKey.down, "\u{F701}", [.command, .function, .numericPad])))
        XCTAssertEqual(controller.session.selectedScheduleRow?.event.id, event)
        controller.close()
    }

    private func launchaModel() -> LaunchaModel {
        let home = dir!
        let report = home.appendingPathComponent("Demo report.txt")
        FileManager.default.createFile(atPath: report.path, contents: Data("demo".utf8))
        let notes = home.appendingPathComponent("Demo notes.txt")
        FileManager.default.createFile(atPath: notes.path, contents: Data("demo".utf8))
        let sites = (try? LowkeySite.decode(Data(#"{"sites":[{"alias":"demo","title":"Demo Home","startURL":"https://home.example.test"}]}"#.utf8))) ?? []
        let model = LaunchaModel(opener: ActionRunner(locateLowkey: { nil }),
            historyStore: LaunchaHistoryStore(url: home.appendingPathComponent("history.json")),
            consent: LaunchaConsentStore(url: home.appendingPathComponent("consent.json")),
            home: home, lowkeySites: { sites }, makeServices: { policy in
                .init(index: LaunchaAppIndex(home: home, protectedFolders: policy, roots: []),
                      spotlight: LaunchaSpotlight(home: home, protectedFolders: policy, debounce: .zero) { _ in [report] })
            })
        model.quicklinks = [Quicklink(name: "Demo Notes", link: notes.absoluteString),
                            Quicklink(name: "Demo Site", link: "https://example.com/demo")]
        return model
    }

    func testLaunchaActionsDoWhatTheirKeysDoAndRecordingKeepsCommandShiftK() async throws {
        try XCTSkipUnless(KeyTranslator.latin(40) == "k", "⌘K is read by the Latin layout")
        let model = launchaModel()
        let controller = LaunchaController(model: model, presentsWindow: false)
        var menus = 0
        controller.onShowActions = { menus += 1 }
        let panel = controller.makePanel()
        controller.open()
        defer { controller.close() }
        model.query = "demo"
        try await waitUntil("the file result") { model.rows.contains(where: \.isFile) }
        func select(_ name: String) throws { model.select(try XCTUnwrap(model.rows.first { $0.name == name }).id) }

        try select("Demo Notes")
        let notes = menu(.launcha, controller.panelActions())
        XCTAssertEqual(notes.titles, ["Open", "Show in Finder", "Set Global Shortcut…", "—", "Jump to Files", "—", "Settings…"])
        XCTAssertEqual(["Show in Finder", "Set Global Shortcut…", "Jump to Files"].map { notes.item(titled: $0).flatMap(PanelActionMenu.keys(of:)) },
                       ["⌘↩", "⌘⇧K", "⌘↓"])
        XCTAssertTrue(["Open", "Show in Finder", "Set Global Shortcut…", "Jump to Files"].allSatisfy { notes.item(titled: $0)?.isEnabled == true })
        run("Jump to Files", notes)
        XCTAssertEqual(model.selectedRow?.name, "Demo report.txt")
        try select("Demo Notes")
        panel.sendEvent(try key(VirtualKey.down, "\u{F701}", [.command, .function, .numericPad]))
        XCTAssertEqual(model.selectedRow?.name, "Demo report.txt", "⌘↓ jumps as Jump to Files does")
        XCTAssertEqual(menu(.launcha, controller.panelActions()).item(titled: "Set Global Shortcut…")?.isEnabled, false,
                       "a file takes no global shortcut")

        try select("Demo Home")
        let site = menu(.launcha, controller.panelActions())
        XCTAssertEqual(site.item(titled: "Set Global Shortcut…")?.isEnabled, false, "a lowkey site takes no global shortcut")
        XCTAssertEqual(site.item(titled: "Show in Finder")?.isEnabled, false)

        // Set Global Shortcut… and ⇧⌘K start the same recorder for the selected row.
        try select("Demo Notes")
        run("Set Global Shortcut…", menu(.launcha, controller.panelActions()))
        XCTAssertEqual(controller.chrome.shortcutEditor?.row.name, "Demo Notes")
        controller.chrome.shortcutEditor?.cancel()
        XCTAssertNil(controller.chrome.shortcutEditor)
        XCTAssertTrue(panel.performKeyEquivalent(with: try commandK(.init([.command, .shift]))))
        XCTAssertEqual(controller.chrome.shortcutEditor?.row.name, "Demo Notes")
        XCTAssertEqual(menus, 0, "⇧⌘K records, it does not open the menu")
        // While it records, ⌘K is a shortcut to record, not the menu.
        _ = panel.performKeyEquivalent(with: try commandK())
        XCTAssertEqual(menus, 0)
        controller.chrome.shortcutEditor?.cancel()
        XCTAssertTrue(panel.performKeyEquivalent(with: try commandK()))
        XCTAssertEqual(menus, 1)
    }

    private func commandK(_ flags: NSEvent.ModifierFlags) throws -> NSEvent { try commandK(repeat: false, flags) }

    func testClipbawdActionsDoWhatTheirKeysDo() throws {
        let (history, pasteboard) = clipHistory(["alpha", "beta", "gamma"])
        let controller = ClipbawdController(history: history, presentsWindow: false)
        var toasts: [String] = []
        controller.onToast = { toasts.append($0) }
        let panel = controller.makePanel()
        controller.open()
        let first = menu(.clipbawd, controller.panelActions())
        XCTAssertEqual(first.titles, ["Paste", "Paste as Plain Text", "Copy", "Remove from History", "—", "Settings…"])
        XCTAssertEqual(first.item(titled: "Remove from History").flatMap(PanelActionMenu.keys(of:)), "⇧⌘⌫")
        XCTAssertEqual(first.item(titled: "Paste as Plain Text").flatMap(PanelActionMenu.keys(of:)), "⇧↩")
        XCTAssertTrue(panel.performKeyEquivalent(with: try key(VirtualKey.delete, "\u{7f}", [.command, .shift])))
        XCTAssertEqual(history.history.search("").map(\.title), ["beta", "alpha"], "⇧⌘⌫ removes the selected item")
        run("Remove from History", menu(.clipbawd, controller.panelActions()))
        XCTAssertEqual(history.history.search("").map(\.title), ["alpha"], "Remove from History removes the next one, once")

        run("Copy", menu(.clipbawd, controller.panelActions()))
        XCTAssertEqual(pasteboard.string(forType: .string), "alpha")
        XCTAssertFalse(controller.isOpen, "Copy closes, as ⌘↩ does")
        controller.open()
        pasteboard.clearContents()
        XCTAssertTrue(panel.performKeyEquivalent(with: try key(VirtualKey.returnKey, "\r", .command)))
        XCTAssertEqual(pasteboard.string(forType: .string), "alpha")
        XCTAssertEqual(toasts, ["Copied alpha", "Copied alpha"])

        controller.open()
        run("Remove from History", menu(.clipbawd, controller.panelActions()))
        let empty = menu(.clipbawd, controller.panelActions())
        XCTAssertTrue(["Paste", "Paste as Plain Text", "Copy", "Remove from History"].allSatisfy { empty.item(titled: $0)?.isEnabled == false },
                      "nothing to act on")
        XCTAssertEqual(empty.item(titled: "Settings…")?.isEnabled, true)
    }

    func testEmojjaGroupsAndForgetDoWhatTheirKeysDo() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("io.bobuk.ting.tests." + UUID().uuidString))
        addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
        let controller = EmojjaController(presentsWindow: false, pasteboard: pasteboard,
                                          catalog: EmojjaCatalog(data: "|One\na|a||\nb|b||\n|Two\nc|c||\n|Three\nd|d||"))
        let panel = controller.makePanel()
        controller.open()
        let state = controller.state
        XCTAssertEqual(state.position?.section, 0)
        let groups = menu(.emojja, controller.panelActions())
        XCTAssertEqual(groups.titles, ["Paste", "Paste and Keep Open", "Copy", "Forget as Recently Used", "—",
                                       "Previous Group", "Next Group", "—", "Settings…"])
        XCTAssertEqual(["Previous Group", "Next Group"].map { groups.item(titled: $0).flatMap(PanelActionMenu.keys(of:)) }, ["⌘←", "⌘→"])
        XCTAssertEqual(groups.item(titled: "Forget as Recently Used")?.isEnabled, false, "nothing used yet")
        panel.sendEvent(try key(VirtualKey.right, "\u{F703}", [.command, .function, .numericPad]))
        XCTAssertEqual(state.position?.section, 1, "⌘→")
        run("Next Group", menu(.emojja, controller.panelActions()))
        XCTAssertEqual(state.position?.section, 2, "Next Group")
        panel.sendEvent(try key(VirtualKey.left, "\u{F702}", [.command, .function, .numericPad]))
        XCTAssertEqual(state.position?.section, 1, "⌘←")
        run("Previous Group", menu(.emojja, controller.panelActions()))
        XCTAssertEqual(state.position?.section, 0, "Previous Group")

        run("Copy", menu(.emojja, controller.panelActions()))
        XCTAssertEqual(pasteboard.string(forType: .string), "a")
        XCTAssertEqual(state.recent, ["a"])
        controller.open()
        XCTAssertEqual(state.selected?.character, "a")
        XCTAssertEqual(menu(.emojja, controller.panelActions()).item(titled: "Forget as Recently Used")?.isEnabled, true)
        XCTAssertTrue(panel.performKeyEquivalent(with: try key(VirtualKey.delete, "\u{7f}", [.command, .shift])))
        XCTAssertEqual(state.recent, [], "⇧⌘⌫ forgets")
        XCTAssertTrue(panel.performKeyEquivalent(with: try key(VirtualKey.returnKey, "\r", .command)))
        XCTAssertEqual(state.recent, ["a"], "⌘↩ copies, as Copy does")
        controller.open()
        run("Forget as Recently Used", menu(.emojja, controller.panelActions()))
        XCTAssertEqual(state.recent, [], "Forget as Recently Used forgets once")
        controller.close()
    }

    func testMyScheduleActionsDoWhatTheirKeysDo() async throws {
        let service = QuietSchedule()
        let model = ScheduleModel(service: service)
        await model.refresh()
        var opened: [URL] = []
        let controller = ScheduleController(model: model, presentsWindow: false, canOpenAppURL: { _ in false },
                                            openURL: { opened.append($0); return true })
        let panel = controller.makePanel()
        controller.open()
        try await waitUntil("the refresh on open") { await service.loads >= 2 }
        try await waitUntil("the first refresh") { !model.isLoading }
        XCTAssertEqual(model.selectedEvent?.id, "sync")
        let sync = menu(.schedule, controller.panelActions())
        XCTAssertEqual(sync.titles, ["Join Meeting", "—", "Refresh", "Hide Event Titles", "—", "Settings…"])
        XCTAssertEqual(sync.item(titled: "Hide Event Titles").flatMap(PanelActionMenu.keys(of:)), "H")
        XCTAssertEqual(sync.item(titled: "Refresh").flatMap(PanelActionMenu.keys(of:)), "⌘R")
        run("Join Meeting", sync)
        XCTAssertEqual(opened.map(\.host), ["meet.google.com"])
        XCTAssertFalse(controller.isOpen)
        controller.open()
        model.selectEvent("sync")
        panel.sendEvent(try key(VirtualKey.returnKey, "\r"))
        XCTAssertEqual(opened.count, 2, "↩ joins as Join Meeting does")

        controller.open()
        model.selectEvent("lunch")
        XCTAssertEqual(menu(.schedule, controller.panelActions()).item(titled: "Join Meeting")?.isEnabled, false,
                       "an event without a meeting")

        try await waitUntil("the panel's refreshes") { !model.isLoading }
        let loads = await service.loads
        run("Refresh", menu(.schedule, controller.panelActions()))
        try await waitUntil("Refresh") { await service.loads == loads + 1 }
        if KeyTranslator.latin(15) == "r" {
            XCTAssertTrue(panel.performKeyEquivalent(with: try key(15, "r", .command)))
            try await waitUntil("⌘R") { await service.loads == loads + 2 }
        }
        controller.close()
    }

    func testSwitchWindowActionsDoWhatTheirKeysDo() async throws {
        let source = FakeOpenWindows(SampleWindows.all)
        let controller = WindowSwitchController(source: source, access: AccessibilityAccess(check: { true }), presentsWindow: false)
        let panel = controller.makePanel()
        controller.open()
        try await waitUntil("the windows") { !controller.state.isLoading && !controller.state.rows.isEmpty }
        let start = try XCTUnwrap(controller.state.selection)
        XCTAssertGreaterThan(controller.state.rows.count, start + 2, "room to move twice without wrapping")
        let list = menu(.windowSwitch, controller.panelActions())
        XCTAssertEqual(list.titles, ["Switch to Window", "—", "Previous Window", "Next Window", "—", "Settings…"])
        XCTAssertEqual(["Previous Window", "Next Window"].map { list.item(titled: $0).flatMap(PanelActionMenu.keys(of:)) }, ["↑", "↓"])
        panel.sendEvent(try key(VirtualKey.down, "\u{F701}", [.function, .numericPad]))
        XCTAssertEqual(controller.state.selection, start + 1, "↓")
        run("Next Window", menu(.windowSwitch, controller.panelActions()))
        XCTAssertEqual(controller.state.selection, start + 2, "Next Window")
        panel.sendEvent(try key(VirtualKey.up, "\u{F700}", [.function, .numericPad]))
        XCTAssertEqual(controller.state.selection, start + 1, "↑")
        run("Previous Window", menu(.windowSwitch, controller.panelActions()))
        XCTAssertEqual(controller.state.selection, start, "Previous Window")

        let window = try XCTUnwrap(controller.state.selected)
        run("Switch to Window", menu(.windowSwitch, controller.panelActions()))
        XCTAssertFalse(controller.isOpen, "switching closes, as ↩ does")
        try await waitUntil("the switch") { source.switched == [window] }

        let empty = WindowSwitchController(source: FakeOpenWindows([]), access: AccessibilityAccess(check: { true }), presentsWindow: false)
        empty.open()
        try await waitUntil("the empty list") { !empty.state.isLoading }
        let nothing = menu(.windowSwitch, empty.panelActions())
        XCTAssertTrue(["Switch to Window", "Previous Window", "Next Window"].allSatisfy { nothing.item(titled: $0)?.isEnabled == false })
        empty.close()
    }

    func testChattaShowsItsSendKeyAndKeepsHistoryAndNewChatInTheMenu() throws {
        let suite = try XCTUnwrap(UserDefaults(suiteName: "io.bobuk.ting.tests.panel-menu." + UUID().uuidString))
        let theme = ThemeStore(defaults: suite, keys: ThemeStore.tingKeys, defaultAppearance: .dark, defaultPreset: .amber,
                               appliesToApplication: false)
        var shown = 0
        let controller = ChattaController(theme: theme, configURL: dir.appendingPathComponent("config.json"),
                                          microAppsFolderURL: { self.dir.appendingPathComponent("micro") }, presentsWindow: false,
                                          showActions: { shown += 1 }, installedAgents: { [] })
        XCTAssertEqual(controller.panelActions().footerHints.map { "\($0.keys) \($0.action)" }, ["⌘↩ send", "esc stop"])
        let idle = menu(.chatta, controller.panelActions())
        XCTAssertEqual(idle.titles, ["Send", "Previous Prompt", "New Chat", "—", "Settings…"])
        XCTAssertEqual(idle.item(titled: "Send")?.isEnabled, false, "nothing to send")
        XCTAssertEqual(idle.item(titled: "Previous Prompt")?.isEnabled, false, "no prompt sent yet")
        XCTAssertEqual(idle.item(titled: "New Chat").flatMap(PanelActionMenu.keys(of:)), "⌘N")
        controller.session.draft = "Hello"
        XCTAssertEqual(menu(.chatta, controller.panelActions()).item(titled: "Send")?.isEnabled, true)
        var settings = ChattaSettings()
        settings.sendKey = .return
        controller.configure(settings)
        XCTAssertEqual(controller.panelActions().footerHints.map { "\($0.keys) \($0.action)" }, ["↩ send", "esc stop"],
                       "the configured send key")
        XCTAssertEqual(menu(.chatta, controller.panelActions()).item(titled: "Send").flatMap(PanelActionMenu.keys(of:)), "↩")
        controller.showActions()
        XCTAssertEqual(shown, 1, "the gear and ⌘K call the menu")
        var opened = 0
        run("Settings…", menu(.chatta, controller.panelActions(), settings: { opened += 1 }))
        XCTAssertEqual(opened, 1)
    }

    // MARK: The gear

    /// The center of the gear that SwiftUI laid out in this window, on the screen.
    private func gearCenter(_ window: NSWindow, file: StaticString = #filePath, line: UInt = #line) throws -> NSPoint {
        let gear = try XCTUnwrap(PanelActionMenu.gear(in: window), file: file, line: line)
        let rect = window.convertToScreen(gear.convert(gear.bounds, to: nil))
        XCTAssertGreaterThan(rect.width, 20, "laid out", file: file, line: line)
        XCTAssertTrue(window.frame.contains(rect), "\(rect) in \(window.frame)", file: file, line: line)
        return NSPoint(x: rect.midX, y: rect.midY)
    }

    private func click(_ type: NSEvent.EventType = .leftMouseUp, at point: NSPoint = .zero, in window: NSWindow? = nil) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1,
                                         pressure: type == .leftMouseDown ? 1 : 0))
    }

    /// Every panel opens the menu at the gear it shows.
    func testCommandKOpensTheMenuAtTheGearOfEveryFooter() async throws {
        try XCTSkipUnless(KeyTranslator.latin(40) == "k", "⌘K is read by the Latin layout")
        let (model, _, spy) = appModel(clips: ["alpha", "beta"])
        for kind in PanelKind.allCases where kind != .chatta {
            let opened = try await open(kind, in: model)
            let panel = try XCTUnwrap(opened)
            panel.contentView?.layoutSubtreeIfNeeded()
            _ = try gearCenter(panel)
            XCTAssertTrue(panel.performKeyEquivalent(with: try commandK()), "\(kind)")
            let gear = try XCTUnwrap(spy.gears.last ?? nil, "\(kind)")
            XCTAssertTrue(gear === PanelActionMenu.gear(in: panel), "\(kind)")
            spy.list?.close()
        }
    }

    func testChattaOpensTheMenuAtItsGear() throws {
        let suite = try XCTUnwrap(UserDefaults(suiteName: "io.bobuk.ting.tests.panel-menu." + UUID().uuidString))
        let theme = ThemeStore(defaults: suite, keys: ThemeStore.tingKeys, defaultAppearance: .dark, defaultPreset: .amber,
                               appliesToApplication: false)
        let controller = ChattaController(theme: theme, configURL: dir.appendingPathComponent("config.json"),
                                          microAppsFolderURL: { self.dir.appendingPathComponent("micro") }, presentsWindow: false,
                                          showActions: {}, installedAgents: { [] })
        let window = controller.prepareWindow()
        window.contentView?.layoutSubtreeIfNeeded()
        let (_, status, spy) = appModel()
        _ = try gearCenter(window)
        XCTAssertNotNil(status.toggleActions(.chatta, actions: controller.panelActions(), in: window) {})
        XCTAssertTrue(try XCTUnwrap(spy.gears.last ?? nil) === PanelActionMenu.gear(in: window))
        XCTAssertFalse(window.isVisible)
    }

    func testTheListIsWholeOnTheScreenWhereverTheGearIs() {
        let area = NSRect(x: 8, y: 8, width: 1496, height: 932)
        func frame(_ x: CGFloat, _ y: CGFloat, _ height: CGFloat, above: Bool) -> NSRect {
            PanelActionsWindow.frame(size: NSSize(width: 290, height: height), gear: NSRect(x: x, y: y, width: 22, height: 22),
                                     in: area, above: above)
        }
        XCTAssertEqual(frame(1000, 600, 420, above: false), NSRect(x: 732, y: 174, width: 290, height: 420))
        XCTAssertEqual(frame(1000, 300, 420, above: true), NSRect(x: 732, y: 328, width: 290, height: 420))
        for x in stride(from: CGFloat(8), through: 1482, by: 134) {
            for y in stride(from: CGFloat(8), through: 918, by: 20) {
                for height in [CGFloat(200), 420, 700, 1500] {
                    for above in [true, false] {
                        let shown = frame(x, y, height, above: above)
                        XCTAssertTrue(area.contains(shown), "\(shown)")
                        XCTAssertEqual(shown.height, min(height, 932))
                    }
                }
            }
        }
    }

    // MARK: The list's own window

    /// The panel of `kind` ordered in, clear and outside every display, with the real list shown there too.
    private func showPanel(_ kind: PanelKind, in model: AppModel, _ status: StatusItemController,
                           area: NSRect = NSRect(x: -30_000, y: -30_000, width: 1440, height: 1200)) async throws -> NSWindow {
        let opened: NSWindow? = try await open(kind, in: model)
        let window = opened ?? model.chatta.prepareWindow()
        window.setFrameAutosaveName("")
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.setFrameOrigin(NSPoint(x: area.midX, y: area.midY))
        window.orderFrontRegardless()
        addTeardownBlock { @MainActor in window.orderOut(nil) }
        status.presentActions = { list, gear in
            list.area = area
            if let gear { list.show(at: gear) } else { XCTFail("\(kind): no gear") }
        }
        return window
    }

    func testTheListNeverOutlivesItsPanelOrItsFocus() async throws {
        let (model, status, _) = appModel(clips: ["alpha"])
        for kind in PanelKind.allCases {
            func shown() async throws -> (NSWindow, PanelActionsWindow, NSWindow) {
                let panel = try await showPanel(kind, in: model, status)
                try XCTUnwrap(gear(kind, in: model), "\(kind)")()
                let list = try XCTUnwrap(status.openActions, "\(kind)")
                let window = try XCTUnwrap(list.window, "\(kind)")
                XCTAssertTrue(window.isVisible, "\(kind)")
                XCTAssertFalse(window.canBecomeKey, "\(kind): the panel keeps the keyboard")
                XCTAssertTrue(panel.childWindows?.contains(window) == true, "\(kind)")
                return (panel, list, window)
            }
            func assertGone(_ list: PanelActionsWindow, _ window: NSWindow, _ message: String) {
                XCTAssertFalse(list.isOpen, "\(kind): \(message)")
                XCTAssertNil(status.openActions, "\(kind): \(message)")
                XCTAssertFalse(window.isVisible, "\(kind): \(message)")
            }

            // Focus goes elsewhere: a click in another app, or a switch to it.
            var (panel, list, window) = try await shown()
            panel.resignKey()
            assertGone(list, window, "focus loss")
            XCTAssertEqual(panel.isVisible && isOpen(kind, in: model), kind == .chatta, "\(kind): only Chatta stays open")

            // The panel goes away without ever having had the keyboard.
            (panel, list, window) = try await shown()
            panel.orderOut(nil)
            assertGone(list, window, "the panel hid")
            (panel as? BobukPanel)?.dismiss()

            // Sleep and wake.
            (panel, list, window) = try await shown()
            model.repairAfterWake()
            assertGone(list, window, "wake")
        }
    }

    func testAClickInAnotherTingWindowClosesTheListAndGoesOn() async throws {
        let (model, status, _) = appModel()
        let panel = try await showPanel(.chatta, in: model, status)
        model.chatta.showActions()
        let list = try XCTUnwrap(status.openActions)
        XCTAssertFalse(list.takes(try click(.leftMouseDown, in: list.window)), "a row takes its own click")
        XCTAssertTrue(list.isOpen)
        let other = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 50, height: 50), styleMask: .borderless,
                             backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        other.alphaValue = 0
        other.orderFrontRegardless()
        defer { other.orderOut(nil) }
        XCTAssertFalse(list.takes(try click(.leftMouseDown, in: other)), "one click: it is not lost")
        XCTAssertFalse(list.isOpen)
        XCTAssertTrue(panel.isVisible)
    }

    func testRepeatedCommandKInChattaNeverQueuesLists() async throws {
        let (model, status, _) = appModel()
        let panel = try await showPanel(.chatta, in: model, status)
        for press in 1...7 {
            model.chatta.showActions()
            XCTAssertEqual(status.openActions != nil, press % 2 == 1, "press \(press)")
            XCTAssertEqual(panel.childWindows?.count ?? 0, press % 2, "press \(press)")
        }
        XCTAssertTrue(try XCTUnwrap(status.openActions).takes(try key(VirtualKey.escape, "\u{1b}")))
        XCTAssertNil(status.openActions, "one Esc is enough")
        XCTAssertEqual(panel.childWindows?.count ?? 0, 0)
    }

    /// Clicks given to the list's real window: Tools opens in place, its first row goes back, and an
    /// action runs once, with the list gone.
    func testClicksOnTheRowsOpenGoBackAndRunOnce() async throws {
        let (model, status, _) = appModel()
        let panel = try await showPanel(.launcha, in: model, status)
        var ran: [Bool] = []
        let actions = [PanelMenuAction(PanelAction(.open, title: "Demo", keys: "↩", label: "demo")) { ran.append(status.openActions == nil) }]
        let list = try XCTUnwrap(status.toggleActions(.launcha, actions: actions, in: panel) {})
        let window = try XCTUnwrap(list.window)
        func clickRow(top: Bool) throws {
            window.contentView?.layoutSubtreeIfNeeded()
            let point = NSPoint(x: window.frame.width / 2, y: top ? window.frame.height - 18 : 18)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { window.sendEvent(try click(type, at: point, in: window)) }
        }
        try clickRow(top: false)
        XCTAssertEqual(list.state.parent.map(PanelActionMenu.title(of:)), "Tools")
        XCTAssertTrue(list.isOpen)
        try await waitUntil("the submenu's rows") {
            try? clickRow(top: true)
            return list.state.parent == nil
        }
        XCTAssertEqual(list.state.selected.map(PanelActionMenu.title(of:)), "Tools")
        XCTAssertEqual(ran, [])
        try await waitUntil("the first row") {
            if ran.isEmpty { try? clickRow(top: true) }
            return !ran.isEmpty
        }
        XCTAssertEqual(ran, [true])
        let first = try XCTUnwrap(list.actions.menu.items.first)
        list.activate(first)
        XCTAssertEqual(ran, [true], "a closed list runs nothing more")
        XCTAssertTrue(model.launcha.isOpen)
    }

    /// The real list on a small screen: below a high gear, above a low one, whole both times without
    /// scrolling; only a screen lower than the list cuts it.
    func testTheListOpensWhereItFitsAndScrollsOnlyWhenTallerThanTheScreen() async throws {
        let (model, status, _) = appModel()
        func scroll(_ view: NSView?) -> NSScrollView? {
            guard let view else { return nil }
            return view as? NSScrollView ?? view.subviews.lazy.compactMap { scroll($0) }.first
        }
        for (height, gearAtBottom, fits) in [(CGFloat(700), false, true), (700, true, true), (200, true, false)] {
            let name = "height \(height), gear at the bottom \(gearAtBottom)"
            let area = NSRect(x: -30_000, y: -30_000, width: 1000, height: height)
            let panel = try await showPanel(.launcha, in: model, status, area: area)
            panel.contentView?.layoutSubtreeIfNeeded()
            let marker = try XCTUnwrap(PanelActionMenu.gear(in: panel))
            func gear() -> NSRect { panel.convertToScreen(marker.convert(marker.bounds, to: nil)) }
            let target = gearAtBottom ? area.minY + 20 : area.maxY - 60
            panel.setFrameOrigin(NSPoint(x: area.midX - panel.frame.width / 2, y: panel.frame.minY + target - gear().minY))
            model.launcha.onShowActions?()
            let list = try XCTUnwrap(status.openActions, name)
            let window = try XCTUnwrap(list.window, name)
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertTrue(area.insetBy(dx: 8, dy: 8).contains(window.frame), "\(name): \(window.frame)")
            let scrollView = try XCTUnwrap(scroll(window.contentView), name)
            let rows = try XCTUnwrap(scrollView.documentView, name).frame.height
            if fits {
                XCTAssertLessThanOrEqual(rows, scrollView.contentView.bounds.height + 0.5, "\(name): nothing to scroll")
                if gearAtBottom {
                    XCTAssertEqual(window.frame.minY, gear().maxY + 6, accuracy: 0.5, name)
                } else {
                    XCTAssertEqual(window.frame.maxY, gear().minY - 6, accuracy: 0.5, name)
                }
            } else {
                XCTAssertEqual(window.frame.height, height - 16, accuracy: 0.5, name)
                XCTAssertGreaterThan(rows, scrollView.contentView.bounds.height, "\(name): the rest scrolls")
            }
            list.close()
            model.launcha.close()
            panel.orderOut(nil)
        }
    }

    /// launcha with larger text, with the explanation of folder access open, and with both: the
    /// production panel fitted to its card, clear and outside every display. SwiftUI takes clicks
    /// only in a window that is ordered in.
    func testTheMenuOverLaunchaWithLargerTextAndTheFolderExplanation() async throws {
        try XCTSkipUnless(KeyTranslator.latin(40) == "k", "⌘K is read by the Latin layout")
        let previousScale = PanelTextScale.ting.value
        defer { PanelTextScale.ting.value = previousScale }
        let (_, status, spy) = appModel()
        for (scale, explains) in [(CGFloat(1), false), (1.5, false), (1, true), (1.5, true), (2, true)] {
            let name = "scale \(scale), explanation \(explains)"
            PanelTextScale.ting.value = scale
            let model = launchaModel()
            let controller = LaunchaController(model: model, presentsWindow: false)
            let panel = controller.makePanel()
            controller.onShowActions = {
                status.toggleActions(.launcha, actions: controller.panelActions(), in: panel) {}
            }
            controller.open()
            defer { controller.close() }
            controller.place(panel, in: NSRect(x: -30_000, y: -30_000, width: 1440, height: 1200))
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            defer { panel.orderOut(nil) }
            model.query = "demo"
            try await waitUntil("the file result") { model.rows.contains(where: \.isFile) }
            model.isExplainingConsent = explains
            let content = try XCTUnwrap(panel.contentView)
            try await waitUntil("the fitted window") {
                content.layoutSubtreeIfNeeded()
                return controller.pendingFit == nil
            }
            let gear = try XCTUnwrap(PanelActionMenu.gear(in: panel))
            let center = try gearCenter(panel)
            // The footer is whole: the gear stands on the card's bottom padding, above the shadow's margin.
            XCTAssertEqual(gear.convert(gear.bounds, to: nil).minY, LaunchaController.cardMargin + 16, accuracy: 1.5, name)

            // The keyboard and a click on the live button, given to the window itself: the menu at the gear.
            XCTAssertTrue(panel.performKeyEquivalent(with: try commandK()), name)
            XCTAssertTrue(try XCTUnwrap(spy.gears.last ?? nil) === gear, name)
            spy.list?.close()
            let presented = spy.presented.count
            let inWindow = panel.convertPoint(fromScreen: center)
            panel.sendEvent(try click(.leftMouseDown, at: inWindow, in: panel))
            panel.sendEvent(try click(at: inWindow, in: panel))
            XCTAssertEqual(spy.presented.count, presented + 1, "\(name): the gear takes the click")
            XCTAssertTrue(try XCTUnwrap(spy.gears.last ?? nil) === gear, name)
            XCTAssertTrue(controller.isOpen, name)
            XCTAssertEqual(model.isExplainingConsent, explains, name)

            // A click in the list goes to its row; one in the panel, on the gear too, closes only the list.
            let list = try XCTUnwrap(status.openActions, name)
            XCTAssertFalse(list.takes(try click(.leftMouseDown)), name)
            XCTAssertTrue(list.isOpen, name)
            XCTAssertTrue(list.takes(try click(.leftMouseDown, at: inWindow, in: panel)), name)
            XCTAssertNil(status.openActions, name)
            XCTAssertTrue(controller.isOpen, name)

            // A click outside, another app and a wake take the panel's focus: one signal closes both.
            controller.onShowActions?()
            XCTAssertNotNil(status.openActions, name)
            panel.resignKey()
            XCTAssertNil(status.openActions, name)
            XCTAssertFalse(controller.isOpen, name)
        }
    }
}
