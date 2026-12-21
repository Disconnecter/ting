import AppKit
import SwiftUI
import XCTest
import TingCore
import BobukUI
@testable import Ting

/// The one footer of launcha, Clipbawd, Emojja, My Schedule, the leader menu and the micro-app panels:
/// what each shows, what a click does, and how it lays out and draws. Temporary files, isolated
/// pasteboards and spy callbacks only; no panel is shown on a display, no hotkey is registered, no key is sent.
@MainActor
final class PanelFooterTests: XCTestCase {
    private var root: URL!
    private var previousScale: CGFloat = 1

    override func setUp() async throws {
        _ = NSApplication.shared
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ting-footer-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        previousScale = PanelTextScale.ting.value
        PanelTextScale.ting.value = 1
    }

    override func tearDown() async throws {
        PanelTextScale.ting.value = previousScale
        try? FileManager.default.removeItem(at: root)
    }

    /// Records what the footer called, in order.
    private final class Spy {
        var log: [String] = []
        func record(_ name: String) -> () -> Void { { [unowned self] in self.log.append(name) } }
    }

    private func texts(_ commands: [PanelFooterCommand]) -> [String] { commands.map(\.text) }

    /// Every action of a panel, the footer's and the menu's, as commands with their own handlers.
    private func every(_ actions: [PanelMenuAction]) -> [PanelFooterCommand] {
        actions.map { PanelFooterCommand($0.action.keys, $0.action.label, spoken: $0.action.spoken, perform: $0.perform) }
    }

    /// The menu-only actions that can act now, as `keys word`.
    private func secondary(_ actions: [PanelMenuAction]) -> [String] {
        actions.filter { $0.action.role == .secondary && $0.action.isEnabled }.map { "\($0.action.keys) \($0.action.label)" }
    }

    /// A clipboard history on an isolated pasteboard, with these texts copied in order.
    private func clipHistory(_ texts: [String] = []) -> (ClipbawdHistory, NSPasteboard) {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("io.bobuk.ting.tests." + UUID().uuidString))
        addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
        let monitor = ClipboardMonitor(pasteboard: pasteboard, frontmost: { nil }, secureInput: { false })
        let history = ClipbawdHistory(monitor: monitor, pasteboard: pasteboard)
        history.configure(ClipbawdSettings())
        addTeardownBlock { @MainActor in history.monitor.stop() }
        for text in texts {
            history.record(ClipCapture(types: [ClipboardTypes.plainText], text: text,
                                       representations: [ClipRepresentation(type: ClipboardTypes.plainText, data: Data(text.utf8))]))
        }
        return (history, pasteboard)
    }

    /// Clicks every command once and expects exactly one call of its own handler.
    private func assertEachCallsOnce(_ commands: [PanelFooterCommand], _ spy: Spy, _ expected: [String],
                                     file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(commands.count, expected.count, file: file, line: line)
        for (command, name) in zip(commands, expected) {
            spy.log = []
            command.perform()
            XCTAssertEqual(spy.log, [name], "\(command.text)", file: file, line: line)
        }
    }

    private func assertFooterStyle(_ commands: [PanelFooterCommand], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(Set(commands.map(\.id)).count, commands.count, "one target per key/action pair", file: file, line: line)
        for command in commands {
            XCTAssertEqual(command.action, command.action.lowercased(), file: file, line: line)
            XCTAssertFalse(command.keys.isEmpty, file: file, line: line)
            XCTAssertFalse(command.keys.contains("↑↓"), "no plain arrow navigation hints (#98)", file: file, line: line)
        }
    }

    // MARK: launcha

    private func launchaModel() -> LaunchaModel {
        let home = root!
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

    private func waitUntil(_ message: String, _ condition: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(15)
        while !condition() {
            guard ContinuousClock.now < end else { return XCTFail("Timed out waiting for \(message)") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testLaunchaFooterKeepsOpenAndPullUpAndItsActionsFollowTheSelectedRow() async throws {
        let model = launchaModel()
        model.open()
        defer { model.close() }
        let spy = Spy()
        func actions() -> [PanelMenuAction] {
            LaunchaView.actions(model: model, onActivate: { spy.log.append("activate reveal=\($0)") },
                                onEditShortcut: { spy.log.append("shortcut \($0.name)") },
                                onDismiss: spy.record("dismiss"))
        }
        func commands() -> [PanelFooterCommand] {
            LaunchaView.footerCommands(model: model, onActivate: { spy.log.append("activate reveal=\($0)") },
                                       onEditShortcut: { spy.log.append("shortcut \($0.name)") },
                                       onDismiss: spy.record("dismiss"))
        }
        XCTAssertEqual(texts(commands()), ["↩ open", "esc pull up"])
        XCTAssertEqual(secondary(actions()), [], "nothing typed: no reveal, files or shortcut")

        model.query = "demo"
        try await waitUntil("the file result") { model.rows.contains(where: \.isFile) }
        func select(_ name: String) throws {
            model.select(try XCTUnwrap(model.rows.first { $0.name == name }).id)
        }
        try select("Demo Notes")
        XCTAssertEqual(texts(commands()), ["↩ open", "esc pull up"], "⌘↩, ⌘↓ and ⌘⇧K moved to the actions menu (#99)")
        XCTAssertEqual(secondary(actions()), ["⌘↩ reveal", "⌘⇧K shortcut", "⌘↓ files"])
        assertFooterStyle(commands())
        assertFooterStyle(every(actions()))
        try select("Demo Site")
        XCTAssertEqual(secondary(actions()), ["⌘⇧K shortcut", "⌘↓ files"], "a web link has no file to reveal")
        try select("Demo Home")
        XCTAssertEqual(secondary(actions()), ["⌘↓ files"], "a lowkey site takes no global shortcut")

        try select("Demo Notes")
        assertEachCallsOnce(every(actions()).filter { $0.keys != "⌘↓" }, spy,
                            ["activate reveal=false", "activate reveal=true", "shortcut Demo Notes", "dismiss"])
        assertEachCallsOnce(commands(), spy, ["activate reveal=false", "dismiss"])
        // ⌘↓ moves to the first file, as the key does.
        spy.log = []
        try XCTUnwrap(every(actions()).first { $0.keys == "⌘↓" }).perform()
        XCTAssertEqual(model.selectedRow?.name, "Demo report.txt")
        XCTAssertEqual(secondary(actions()), ["⌘↩ reveal", "⌘↓ files"], "a file has no global shortcut")
        XCTAssertEqual(spy.log, [])
    }

    // MARK: Clipbawd

    func testClipbawdNamesBothPasteModesAndKeepsTheSessionNoteOutOfTheCommands() {
        let spy = Spy()
        let state = ClipbawdState(history: clipHistory(["alpha"]).0)
        func actions(plain: Bool) -> [PanelMenuAction] {
            state.pastePlainText = plain
            return ClipbawdView.actions(state: state, onChoose: { id, paste in spy.log.append("choose \(id.map(String.init) ?? "selected") paste=\(paste)") },
                                        onPasteAlternate: spy.record("alternate"), onRemove: spy.record("remove"),
                                        onDismiss: spy.record("dismiss"))
        }
        XCTAssertEqual(texts(actions(plain: false).footerCommands), ["↩ paste", "esc close"])
        XCTAssertEqual(texts(actions(plain: true).footerCommands), ["↩ plain", "esc close"])
        XCTAssertEqual(texts(every(actions(plain: false))), ["↩ paste", "⇧↩ plain", "⌘↩ copy", "⇧⌘⌫ remove", "esc close"])
        XCTAssertEqual(texts(every(actions(plain: true))), ["↩ plain", "⇧↩ rich", "⌘↩ copy", "⇧⌘⌫ remove", "esc close"])
        for plain in [false, true] {
            assertFooterStyle(every(actions(plain: plain)))
            assertEachCallsOnce(every(actions(plain: plain)), spy,
                                ["choose selected paste=true", "alternate", "choose selected paste=false", "remove", "dismiss"])
            assertEachCallsOnce(actions(plain: plain).footerCommands, spy, ["choose selected paste=true", "dismiss"])
        }
        XCTAssertEqual(ClipbawdView.footerNote, "this session only", "lowercase, not MonoLabel's capitals")
        XCTAssertFalse(every(actions(plain: false)).contains { $0.text.contains(ClipbawdView.footerNote) }, "the note is not a target")
    }

    func testClipbawdActionsReachTheController() throws {
        let (history, pasteboard) = clipHistory(["alpha", "beta", "gamma"])
        let controller = ClipbawdController(history: history, presentsWindow: false)
        var toasts: [String] = []
        controller.onToast = { toasts.append($0) }
        // The closures `ClipbawdController` gives the view and the menu, without pasting into another app.
        func commands() -> [PanelFooterCommand] { every(controller.panelActions()) }
        controller.open()
        XCTAssertEqual(controller.state.selected?.title, "gamma")
        try XCTUnwrap(commands().first { $0.keys == "⇧⌘⌫" }).perform()
        XCTAssertEqual(controller.state.results.map(\.title), ["beta", "alpha"], "removes the selected item once")
        try XCTUnwrap(commands().first { $0.keys == "⌘↩" }).perform()
        XCTAssertEqual(pasteboard.string(forType: .string), "beta")
        XCTAssertEqual(toasts, ["Copied beta"])
        XCTAssertFalse(controller.isOpen)
        controller.open()
        try XCTUnwrap(controller.panelActions().footerCommands.first { $0.keys == "esc" }).perform()
        XCTAssertFalse(controller.isOpen)
    }

    // MARK: Emojja

    func testEmojjaGivesEachGroupDirectionItsOwnTarget() throws {
        let state = EmojjaState(catalog: EmojjaCatalog(data: "|One\na|a||\nb|b||\n|Two\nc|c||\n|Three\nd|d||"))
        let spy = Spy()
        let actions = EmojjaView.actions(state: state, onChoose: { spy.log.append("choose \($0 == nil ? "selected" : "position")") },
                                         onPasteKeepOpen: spy.record("paste, stay"), onCopy: spy.record("copy"),
                                         onForget: spy.record("forget"), onDismiss: spy.record("dismiss"))
        XCTAssertEqual(texts(actions.footerCommands), ["↩ paste", "esc close"], "the rest is in the actions menu (#99)")
        let commands = every(actions)
        XCTAssertEqual(texts(commands), ["↩ paste", "⌥↩ paste, stay", "⌘↩ copy", "⇧⌘⌫ forget", "⌘← group", "⌘→ group", "esc close"])
        assertFooterStyle(commands)
        let previous = try XCTUnwrap(commands.first { $0.keys == "⌘←" })
        let next = try XCTUnwrap(commands.first { $0.keys == "⌘→" })
        XCTAssertEqual(previous.spoken, "previous group")
        XCTAssertEqual(next.spoken, "next group")
        XCTAssertEqual(state.position?.section, 0)
        next.perform()
        XCTAssertEqual(state.position, EmojjaGrid.Position(section: 1, index: 0))
        next.perform()
        XCTAssertEqual(state.position?.section, 2)
        previous.perform()
        XCTAssertEqual(state.position?.section, 1, "one group back per click")
        XCTAssertTrue(state.revealsTitle, "a click jumps as ⌘← and ⌘→ do")
        assertEachCallsOnce(commands.filter { !$0.keys.hasPrefix("⌘←") && !$0.keys.hasPrefix("⌘→") }, spy,
                            ["choose selected", "paste, stay", "copy", "forget", "dismiss"])
        assertEachCallsOnce(actions.footerCommands, spy, ["choose selected", "dismiss"])
    }

    // MARK: My Schedule

    #if DEBUG
    func testMyScheduleCommands() {
        let spy = Spy()
        let model = ScheduleModel(service: MockScheduleService(startedAt: Date(timeIntervalSince1970: 43_200)))
        let actions = ScheduleView.actions(model: model, onJoinSelected: spy.record("join"), onRefresh: spy.record("refresh"),
                                           onClose: spy.record("close"))
        XCTAssertEqual(texts(actions.footerCommands), ["↩ join", "esc close"])
        XCTAssertEqual(texts(every(actions)), ["↩ join", "⌘R refresh", "esc close"])
        assertFooterStyle(every(actions))
        assertEachCallsOnce(every(actions), spy, ["join", "refresh", "close"])
        assertEachCallsOnce(ScheduleView.footerCommands(model: model, onJoinSelected: spy.record("join"), onRefresh: spy.record("refresh"),
                                                        onClose: spy.record("close")), spy, ["join", "close"])
    }
    #endif

    func testWidgetApprovalPanelCommands() {
        let spy = Spy()
        let commands = WidgetApprovalView.footerCommands(onApprove: spy.record("approve"), onCancel: spy.record("cancel"))
        XCTAssertEqual(texts(commands), ["⌘↩ approve and show", "esc cancel"])
        assertFooterStyle(commands)
        assertEachCallsOnce(commands, spy, ["approve", "cancel"])
    }

    // MARK: Leader menu

    private func leader(_ items: [Item]) -> LeaderController {
        let controller = LeaderController(presentsWindow: false)
        var config = Config()
        config.items = items
        controller.configure(config)
        controller.session.leader = "f13"
        return controller
    }

    private func leaderCommands(_ controller: LeaderController) -> [PanelFooterCommand] {
        LeaderMenuView.footerCommands(session: controller.session, onCommand: { controller.perform($0) })
    }

    func testLeaderFooterRunsTheSelectedBindingGoesBackAndCloses() throws {
        let docs = Item.url("d", "Docs", "https://example.com/docs")
        let controller = leader([.url("n", "Project Notes", "https://example.com/notes"),
                                 Item(key: "g", label: "Demo group", action: .group([docs]))])
        var ran: [Item] = []
        controller.onRun = { ran.append($0) }
        controller.leaderPressed(at: 1)
        controller.leaderReleased()
        XCTAssertEqual(texts(leaderCommands(controller)), ["↩ open", "esc close"])
        assertFooterStyle(leaderCommands(controller))
        try XCTUnwrap(leaderCommands(controller).first { $0.keys == "↩" }).perform()
        XCTAssertEqual(ran.map(\.key), ["n"], "↩ open runs the selected binding once")
        XCTAssertFalse(controller.isOpen)

        controller.leaderPressed(at: 10)
        controller.leaderReleased()
        controller.select("g")
        XCTAssertEqual(controller.session.path, ["g"])
        XCTAssertEqual(texts(leaderCommands(controller)), ["↩ open", "esc close"], "← back is in the actions menu (#99)")
        XCTAssertEqual(texts(every(controller.panelActions())), ["↩ open", "← back", "esc close"], "a group adds ← back")
        try XCTUnwrap(every(controller.panelActions()).first { $0.keys == "←" }).perform()
        XCTAssertEqual(controller.session.path, [])
        XCTAssertTrue(controller.isOpen)
        controller.select("g")
        try XCTUnwrap(leaderCommands(controller).first { $0.keys == "esc" }).perform()
        XCTAssertFalse(controller.isOpen, "esc closes from a group too")
        XCTAssertEqual(ran.map(\.key), ["n"])
    }

    func testLeaderOpenFollowsAReturnBindingLikeTheKey() throws {
        let controller = leader([.url("n", "Project Notes", "https://example.com/notes"),
                                 .url("return", "Inbox", "https://example.com/inbox")])
        var ran: [String] = []
        controller.onRun = { ran.append($0.key) }
        controller.leaderPressed(at: 1)
        controller.leaderReleased()
        XCTAssertEqual(controller.session.selectedItem?.key, "n")
        try XCTUnwrap(leaderCommands(controller).first { $0.keys == "↩" }).perform()
        XCTAssertEqual(ran, ["return"])
    }

    #if DEBUG
    func testLeaderCalendarCommandsUseTheSelectedEventAndTheSectionJumps() async throws {
        let now = Date(timeIntervalSince1970: 43_200)
        let data = try await MockScheduleService(startedAt: now).load(from: now.addingTimeInterval(-600),
                                                                      to: now.addingTimeInterval(3_600), calendarIDs: nil)
        let glance = ScheduleGlance(events: data.events, now: now)
        for position in SelectaSchedulePosition.allCases {
            let controller = LeaderController(presentsWindow: false)
            var config = Config()
            config.items = [.url("n", "Project Notes", "https://example.com/notes")]
            config.schedule.selectaPosition = position
            controller.configure(config)
            controller.readScheduleGlance = { glance }
            var joined: [String] = []
            var opened: [String] = []
            controller.onJoinMeeting = { joined.append($0.eventID); return false }
            controller.onOpenScheduleEvent = { opened.append($0); return false }
            controller.leaderPressed(at: 1)
            controller.leaderReleased()
            let rows = controller.session.scheduleRows
            XCTAssertFalse(rows.isEmpty)
            let firstItem = try XCTUnwrap(controller.session.selectionIndex(forItemKey: "n"))
            controller.session.selection = firstItem
            let toItems = position == .top ? "⌘↓ bindings" : "⌘↑ bindings"
            let toCalendar = position == .top ? "⌘↑ calendar" : "⌘↓ calendar"
            XCTAssertEqual(texts(leaderCommands(controller)), ["↩ open", "esc close"], "the jumps are in the actions menu (#99)")
            XCTAssertEqual(Set(texts(every(controller.panelActions()))), ["↩ open", toItems, toCalendar, "esc close"])

            try XCTUnwrap(every(controller.panelActions()).first { $0.text == toCalendar }).perform()
            let event = try XCTUnwrap(controller.session.selectedScheduleRow, "\(position): the calendar jump selects its first event")
            XCTAssertEqual(event.event.id, rows.first?.event.id)
            let session = controller.session
            let join = session.joinScheduleShortcut.display
            let open = session.openScheduleShortcut.display
            let expected = (glance.join(for: event.event.id) != nil ? ["\(join) join"] : []) + ["\(open) open"]
            XCTAssertEqual(texts(leaderCommands(controller)), expected + ["esc close"],
                           "the event's own shortcuts replace ↩ open and stay in the footer")
            assertFooterStyle(leaderCommands(controller))
            try XCTUnwrap(leaderCommands(controller).first { $0.action == "open" }).perform()
            XCTAssertEqual(opened, [event.event.id])
            if let joinCommand = leaderCommands(controller).first(where: { $0.action == "join" }) {
                joinCommand.perform()
                XCTAssertEqual(joined, [event.event.id])
            }
            try XCTUnwrap(every(controller.panelActions()).first { $0.text == toItems }).perform()
            XCTAssertEqual(controller.session.selectedItem?.key, "n")
            XCTAssertTrue(controller.isOpen)
            controller.close()
        }
    }
    #endif

    // MARK: Micro-app panels

    private func microApp() -> MicroApp {
        MicroApp(id: "demo-words", name: "Demo words", description: "Counts words.", input: .none, command: "wc -w",
                 output: .init(targets: [.panel], style: .text))
    }

    private func dnsLookup() throws -> MicroApp {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/micro-apps/examples/dns-lookup.yaml")
        return try XCTUnwrap(MicroAppCatalog.load([("dns-lookup.yaml", try String(contentsOf: url, encoding: .utf8))]).apps.first)
    }

    /// The states of a micro-app run, each with its footer and the keys its commands send.
    private func microStates() throws -> [(name: String, session: MicroAppFlowSession, texts: [String], keys: [MicroAppFlowPanel.Key?])] {
        let app = microApp()
        let dns = try dnsLookup()
        func session(_ setup: (MicroAppFlowSession) -> Void) -> MicroAppFlowSession {
            let session = MicroAppFlowSession()
            setup(session)
            return session
        }
        let content = MicroAppPanelContent(title: "Demo words", text: "42 words. See [the demo](https://example.com/demo).",
                                           style: .markdown, isError: false)
        let choices: [MicroAppInteraction.Choice] = [.init(id: 0, title: "Example", value: "a", copy: "https://example.com"),
                                                     .init(id: 1, title: "Demo", value: "b")]
        return [
            ("approval", session { $0.state = .approval(app, file: "demo-words.yaml") },
             ["⌘↩ approve and run", "esc cancel"], [.commandEnter, .escape]),
            ("form", session {
                $0.state = .form(dns)
                $0.form = MicroAppFormModel(app: dns, form: MicroAppForm.start(dns, remembered: MicroAppRememberedValues()))
            }, ["↩ run", "tab next", "⌘O options", "esc cancel"], [.enter, nil, .toggleOptional, .escape]),
            ("interaction choose with copy", session {
                $0.interaction = MicroAppInteractionModel(.choose(prompt: "Pick", choices: choices))
                $0.state = .interaction(app)
            }, ["↩ continue", "⌘↩ copy", "esc cancel"], [.enter, .commandEnter, .escape]),
            ("interaction choose without copy", session {
                let model = MicroAppInteractionModel(.choose(prompt: "Pick", choices: choices))
                model.move(1)
                $0.interaction = model
                $0.state = .interaction(app)
            }, ["↩ continue", "esc cancel"], [.enter, .escape]),
            ("interaction multiline ask", session {
                $0.interaction = MicroAppInteractionModel(.ask(prompt: "Note", defaultValue: "", placeholder: "",
                                                               multiline: true, required: false))
                $0.state = .interaction(app)
            }, ["⌘↩ continue", "esc cancel"], [.commandEnter, .escape]),
            ("working", session {
                $0.state = .working(app)
                $0.progress = MicroAppRunProgress(index: 1, count: 2, kind: .command, liveOutput: "counting…")
            }, ["esc stop"], [.escape]),
            ("result", session { $0.state = .result(content) },
             ["↩ copy all and close", "⌘C copy", "esc close"], [.enter, nil, .escape]),
            ("pending link", session {
                $0.state = .result(content)
                $0.pendingLink = URL(string: "https://example.com/demo")
            }, ["↩ open link", "esc cancel"], [.enter, .escape]),
        ]
    }

    func testMicroAppCommandsSendTheirKeysInEveryState() throws {
        for state in try microStates() {
            var sent: [MicroAppFlowPanel.Key] = []
            let commands = MicroAppFlowView.footerCommands(session: state.session, onKey: { sent.append($0) })
            XCTAssertEqual(texts(commands), state.texts, state.name)
            assertFooterStyle(commands)
            for (command, key) in zip(commands, state.keys) {
                guard let key else { continue }
                sent = []
                command.perform()
                XCTAssertEqual(sent, [key], "\(state.name): \(command.text)")
            }
        }
        // Tab moves to the next field without a key press.
        let form = try XCTUnwrap(try microStates().first { $0.name == "form" }?.session)
        let model = try XCTUnwrap(form.form)
        model.toggleOptional()
        let focus = model.focus
        try XCTUnwrap(MicroAppFlowView.footerCommands(session: form, onKey: { _ in XCTFail("Tab is not a panel key") })
            .first { $0.keys == "tab" }).perform()
        XCTAssertNotEqual(model.focus, focus)
    }

    func testMicroAppFooterClicksGoThroughTheControllerKeys() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("io.bobuk.ting.tests." + UUID().uuidString))
        addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
        var opened: [URL] = []
        let flow = MicroAppFlowController(approvals: MicroAppApprovalStore(url: root.appendingPathComponent("approvals.json")),
                                          values: MicroAppValueStore(url: root.appendingPathComponent("values.json")),
                                          pasteboard: pasteboard, presentsWindow: false,
                                          linkNotice: MicroAppLinkNoticeStore(url: root.appendingPathComponent("notice.json")),
                                          linkOpener: { opened.append($0) })
        addTeardownBlock { @MainActor in flow.close() }
        func click(_ keys: String) throws {
            try XCTUnwrap(MicroAppFlowView.footerCommands(session: flow.session, onKey: { flow.handle($0) })
                .first { $0.keys == keys }).perform()
        }
        let content = MicroAppPanelContent(title: "Demo words", text: "42 words", style: .text, isError: false)
        let link = try XCTUnwrap(URL(string: "https://example.com/demo"))
        flow.session.state = .result(content)
        flow.clickLink(link)
        XCTAssertEqual(flow.session.pendingLink, link, "the first link shows the warning")
        try click("esc")
        XCTAssertNil(flow.session.pendingLink)
        XCTAssertTrue(flow.isOpen, "esc cancels the link, not the result")
        flow.clickLink(link)
        try click("↩")
        XCTAssertEqual(opened, [link])
        XCTAssertTrue(flow.isOpen)
        try click("↩")
        XCTAssertEqual(pasteboard.string(forType: .string), "42 words")
        XCTAssertFalse(flow.isOpen, "↩ copies all and closes, once")
    }

    // MARK: Layout

    /// The six panel types at one text scale: their footers and the width the footer gets.
    private struct PanelFooterCase {
        var name: String
        var commands: [PanelFooterCommand]
        var note: String?
        var settings: PanelFooterSettings?
        /// The card's width inside its padding.
        var width: CGFloat
        /// Emojja and the micro-app panels keep the standard text size (`textScale` is for selecta,
        /// launcha, Clipbawd and My Schedule).
        var followsTextScale = true
    }

    private func cases(scale: CGFloat) async throws -> [PanelFooterCase] {
        let model = launchaModel()
        model.open()
        model.query = "demo"
        try await waitUntil("the file result") { model.rows.contains(where: \.isFile) }
        model.select(try XCTUnwrap(model.rows.first { $0.name == "Demo Notes" }).id)
        let launcha = LaunchaView.footerCommands(model: model, onActivate: { _ in }, onEditShortcut: { _ in }, onDismiss: {})
        model.close()
        let settings = PanelFooterSettings.actions {}
        let clip = ClipbawdState(history: clipHistory().0)
        func clipCommands(plain: Bool) -> [PanelFooterCommand] {
            clip.pastePlainText = plain
            return ClipbawdView.footerCommands(state: clip, onChoose: { _, _ in }, onPasteAlternate: {}, onRemove: {}, onDismiss: {})
        }
        var result = [
            PanelFooterCase(name: "launcha", commands: launcha, settings: settings, width: LaunchaController.cardWidth * scale - 40),
            PanelFooterCase(name: "Clipbawd", commands: clipCommands(plain: false),
                            note: ClipbawdView.footerNote, settings: settings, width: (ClipbawdPanel.width - 40) * scale - 40),
            PanelFooterCase(name: "Clipbawd plain", commands: clipCommands(plain: true),
                            note: ClipbawdView.footerNote, settings: settings, width: (ClipbawdPanel.width - 40) * scale - 40),
            PanelFooterCase(name: "Emojja", commands: EmojjaView.footerCommands(state: EmojjaState(), onChoose: { _ in },
                                                                               onPasteKeepOpen: {}, onCopy: {}, onForget: {}, onDismiss: {}),
                            settings: settings, width: EmojjaLayout.contentWidth, followsTextScale: false),
        ]
        #if DEBUG
        let schedule = ScheduleModel(service: MockScheduleService(startedAt: Date(timeIntervalSince1970: 43_200)))
        result.append(PanelFooterCase(name: "My Schedule",
                                      commands: ScheduleView.footerCommands(model: schedule, onJoinSelected: {}, onRefresh: {}, onClose: {}),
                                      settings: settings, width: SchedulePanelSize.minimumWidth(textScale: scale) - 40))
        #endif
        let leader = self.leader([.url("n", "Project Notes", "https://example.com/notes"),
                                  Item(key: "g", label: "Demo group", action: .group([.url("d", "Docs", "https://example.com/docs")]))])
        leader.leaderPressed(at: 1)
        leader.leaderReleased()
        result.append(PanelFooterCase(name: "leader menu", commands: leaderCommands(leader), settings: settings,
                                      width: LeaderController.width * scale - 40))
        leader.select("g")
        result.append(PanelFooterCase(name: "leader menu group", commands: leaderCommands(leader), settings: settings,
                                      width: LeaderController.width * scale - 40))
        leader.close()
        result.append(PanelFooterCase(name: "widget approval",
                                      commands: WidgetApprovalView.footerCommands(onApprove: {}, onCancel: {}),
                                      width: WidgetApprovalView.width - 40, followsTextScale: false))
        for state in try microStates() {
            result.append(PanelFooterCase(name: "micro-app \(state.name)",
                                          commands: MicroAppFlowView.footerCommands(session: state.session, onKey: { _ in }),
                                          width: CGFloat(MicroAppPanelLayout.defaultCardWidth) - 40, followsTextScale: false))
        }
        return result
    }

    private func host<V: View>(_ view: V, scale: CGFloat) -> (NSHostingView<AnyView>, NSWindow) {
        let hosting = NSHostingView(rootView: AnyView(view.environment(\.panelTextScale, scale)))
        let size = hosting.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.setFrameSize(size)
        hosting.layoutSubtreeIfNeeded()
        return (hosting, window)
    }

    /// The measured size of each target and of the note, placed by the footer's own layout.
    private func targetFrames(_ item: PanelFooterCase, scale: CGFloat) -> (frames: [CGRect], available: CGFloat) {
        let sizes = item.commands.map { command -> CGSize in
            let target = NSHostingView(rootView: PanelFooterButton(command: command).environment(\.panelTextScale, scale))
            let label = NSHostingView(rootView: PanelFooterLabel(keys: command.keys, action: command.action)
                .environment(\.panelTextScale, scale))
            // No clipping: the target is its whole label and the plate's padding.
            XCTAssertEqual(target.fittingSize.width, label.fittingSize.width + 2 * PanelFooter.platePadding * scale, accuracy: 0.5,
                           "\(item.name): \(command.text)")
            return target.fittingSize
        }
        var available = item.width + PanelFooter.platePadding * scale
        if let note = item.note {
            let label = NSHostingView(rootView: PanelFooterLabel(keys: note, action: "").environment(\.panelTextScale, scale))
            available -= label.fittingSize.width + 8 * scale
        }
        if item.settings != nil { available -= (PanelFooter.targetHeight + 8) * scale }
        let frames = PanelFooterFlow.frames(sizes: sizes, width: available,
                                            spacing: (PickerMetrics.footerSpacing - 2 * PanelFooter.platePadding) * scale,
                                            lineSpacing: PickerMetrics.footerLineSpacing * scale)
        return (frames, available)
    }

    func testEveryPanelFooterHasOneRowOfTheSameHeightWithoutClippingOrOverlap() async throws {
        for scale in [CGFloat(1), 1.5, 2] {
            var heights: [String: CGFloat] = [:]
            for item in try await cases(scale: scale) {
                let used = item.followsTextScale ? scale : 1
                let (frames, available) = targetFrames(item, scale: used)
                XCTAssertTrue(frames.allSatisfy { $0.minY == 0 }, "\(item.name) at \(scale): one row")
                XCTAssertLessThanOrEqual(frames.map(\.maxX).max() ?? 0, available + 0.5, "\(item.name) at \(scale): fits")
                for (a, b) in zip(frames, frames.dropFirst()) {
                    XCTAssertLessThanOrEqual(a.maxX, b.minX, "\(item.name) at \(scale): targets overlap")
                }
                for frame in frames {
                    XCTAssertEqual(frame.height, PanelFooter.targetHeight * used, accuracy: 0.5, "\(item.name): target height")
                }
                // The footer as the panel draws it, at the card's inner width.
                let (hosting, window) = host(PanelFooter(commands: item.commands, note: item.note, settings: item.settings)
                    .frame(width: item.width), scale: used)
                defer { window.close() }
                XCTAssertEqual(hosting.fittingSize.height, PanelFooter.height(scale: used), accuracy: 0.5,
                               "\(item.name) at \(scale)")
                XCTAssertFalse(window.isVisible)
                if item.followsTextScale { heights[item.name] = hosting.fittingSize.height }
            }
            XCTAssertEqual(Set(heights.values.map { ($0 * 2).rounded() }).count, 1, "equal footers at \(scale): \(heights)")
        }
    }

    #if DEBUG
    func testLeaderCalendarFooterWrapsWholeTargetsInTheNarrowMenu() async throws {
        // 340 points hold the bindings, but not the event's own shortcuts next to both jumps: whole
        // targets move onto a second row of the same height, nothing is cut.
        let now = Date(timeIntervalSince1970: 43_200)
        let data = try await MockScheduleService(startedAt: now).load(from: now.addingTimeInterval(-600),
                                                                      to: now.addingTimeInterval(3_600), calendarIDs: nil)
        let controller = leader([.url("n", "Project Notes", "https://example.com/notes")])
        controller.readScheduleGlance = { ScheduleGlance(events: data.events, now: now) }
        controller.leaderPressed(at: 1)
        controller.leaderReleased()
        controller.session.selection = controller.session.selectionIndex(forScheduleEventID: controller.session.scheduleRows.first?.event.id)
        defer { controller.close() }
        let item = PanelFooterCase(name: "leader calendar", commands: leaderCommands(controller), settings: PanelFooterSettings {},
                                   width: LeaderController.width - 40)
        let (frames, available) = targetFrames(item, scale: 1)
        let rows = Set(frames.map(\.minY)).sorted()
        XCTAssertLessThanOrEqual(rows.count, 2)
        for row in rows {
            let line = frames.filter { $0.minY == row }
            XCTAssertLessThanOrEqual(line.map(\.maxX).max() ?? 0, available + 0.5)
            for (a, b) in zip(line, line.dropFirst()) { XCTAssertLessThanOrEqual(a.maxX, b.minX) }
        }
        let (hosting, window) = host(PanelFooter(commands: item.commands, settings: item.settings).frame(width: item.width), scale: 1)
        defer { window.close() }
        let expected = PanelFooter.height(scale: 1) + CGFloat(rows.count - 1) * (PanelFooter.targetHeight + PickerMetrics.footerLineSpacing)
        XCTAssertEqual(hosting.fittingSize.height, expected, accuracy: 0.5)
    }
    #endif

    // MARK: Drawing

    private func bitmap(_ hosting: NSView) throws -> NSBitmapImageRep {
        let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        return rep
    }

    /// The color at a point of the view, in points from its top left.
    private func color(_ rep: NSBitmapImageRep, _ view: NSView, x: CGFloat, y: CGFloat) throws -> NSColor {
        let factor = CGFloat(rep.pixelsWide) / view.bounds.width
        return try XCTUnwrap(rep.colorAt(x: Int(x * factor), y: Int(y * factor))?.usingColorSpace(.sRGB))
    }

    private func distance(_ a: NSColor, _ b: NSColor) -> CGFloat {
        max(abs(a.redComponent - b.redComponent), abs(a.greenComponent - b.greenComponent), abs(a.blueComponent - b.blueComponent))
    }

    func testHoverDrawsTheGearPlateBehindTheWholeTargetAtEveryScale() throws {
        let previous = NSApp.appearance
        defer { NSApp.appearance = previous }
        NSApp.appearance = NSAppearance(named: .darkAqua)
        let commands = [PanelFooterCommand("⌘↩", "copy") {}, PanelFooterCommand("esc", "close") {}]
        let margin: CGFloat = 20
        for scale in [CGFloat(1), 1.5] {
            func render(_ hover: PanelFooterTarget?) throws -> (NSBitmapImageRep, NSView, NSWindow) {
                let (hosting, window) = host(PanelFooter(commands: commands, settings: PanelFooterSettings {})
                    .frame(width: 300).padding(margin).background(Color(nsColor: TingPickerStyle.palette.surface))
                    .environment(\.panelFooterHover, hover), scale: scale)
                return (try bitmap(hosting), hosting, window)
            }
            let (plain, view, w1) = try render(nil)
            let (hint, _, w2) = try render(.command("⌘↩ copy"))
            let (gear, _, w3) = try render(.settings)
            defer { [w1, w2, w3].forEach { $0.close() } }
            // The row starts below the rule: margin, gap, 1-point rule, gap.
            let top = margin + 2 * PanelFooter.ruleSpacing + 1
            let height = PanelFooter.targetHeight * scale
            // Two points inside the plate's top-left corner, beside the text.
            let hintCorner = (x: margin - PanelFooter.platePadding * scale + 2, y: top + 2)
            let gearCorner = (x: margin + 300 - height + 2, y: top + 2)
            let surface = try color(plain, view, x: hintCorner.x, y: hintCorner.y)
            let hintPlate = try color(hint, view, x: hintCorner.x, y: hintCorner.y)
            let gearPlate = try color(gear, view, x: gearCorner.x, y: gearCorner.y)
            XCTAssertGreaterThan(distance(surface, hintPlate), 0.02, "a hovered target shows a plate at \(scale)")
            XCTAssertLessThan(distance(hintPlate, gearPlate), 0.01, "the target's plate is the gear's at \(scale)")
            XCTAssertLessThan(distance(surface, try color(plain, view, x: gearCorner.x, y: gearCorner.y)), 0.01)
            // The plate reaches the bottom of the row: the whole target is one hit area.
            XCTAssertLessThan(distance(hintPlate, try color(hint, view, x: hintCorner.x, y: top + height - 3)), 0.01)
            // Only the hovered target changes.
            let other = (x: hintCorner.x + 150 * scale / 1.5, y: top + height / 2)
            XCTAssertLessThan(distance(try color(plain, view, x: other.x, y: other.y), try color(hint, view, x: other.x, y: other.y)), 0.01)
        }
    }

    /// Tells the hosting view's own tracking area that the pointer came to or left a point of the
    /// window: SwiftUI hovers the view there, without a window on screen or a real pointer.
    private func pointer(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) throws {
        let hosting = try XCTUnwrap(window.contentView)
        hosting.updateTrackingAreas()
        XCTAssertFalse(hosting.trackingAreas.isEmpty)
        for area in hosting.trackingAreas {
            let event = try XCTUnwrap(NSEvent.enterExitEvent(with: type, location: point, modifierFlags: [],
                                                             timestamp: ProcessInfo.processInfo.systemUptime,
                                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                             // How AppKit names the area to SwiftUI.
                                                             trackingNumber: unsafeBitCast(area, to: Int.self), userData: nil))
            let owner = area.owner as? NSResponder
            if type == .mouseEntered { owner?.mouseEntered(with: event) } else { owner?.mouseExited(with: event) }
        }
    }

    /// The menu lights the gear in a layer above the live button: the same picture as under the
    /// pointer, once, whether the pointer is there or not, and the button keeps its hover after it.
    func testTheOpenMenuLightsTheGearAndLeavesTheButtonsHover() async throws {
        let previous = NSApp.appearance
        defer { NSApp.appearance = previous }
        NSApp.appearance = NSAppearance(named: .darkAqua)
        for scale in [CGFloat(1), 1.5, 2] {
            func footer(_ hover: PanelFooterTarget? = nil) -> (NSHostingView<AnyView>, NSWindow) {
                host(PanelFooter(commands: [PanelFooterCommand("esc", "close") {}], settings: PanelFooterSettings {})
                    .frame(width: 300).padding(20).background(Color(nsColor: TingPickerStyle.palette.surface))
                    .environment(\.panelFooterHover, hover), scale: scale)
            }
            func picture(_ view: NSView) throws -> Data {
                view.layoutSubtreeIfNeeded()
                let rep = try bitmap(view)
                return Data(bytes: try XCTUnwrap(rep.bitmapData), count: rep.bytesPerRow * rep.pixelsHigh)
            }
            func waitFor(_ expected: Data, _ message: String, in view: NSView) async throws {
                try await waitUntil("\(message) at \(scale)") { (try? picture(view)) == expected }
            }
            let (preview, previewWindow) = footer(.settings)
            let (view, window) = footer()
            defer { [previewWindow, window].forEach { $0.close() } }
            let hovered = try picture(preview)
            let plain = try picture(view)
            XCTAssertNotEqual(hovered, plain)
            let gear = try XCTUnwrap(PanelActionMenu.gear(in: window))
            let center = gear.convert(NSPoint(x: gear.bounds.midX, y: gear.bounds.midY), to: nil)

            // ⌘K, the pointer elsewhere: lit while the menu tracks, then plain.
            gear.isLit = true
            XCTAssertEqual(try picture(view), hovered, "lit before the menu blocks, at \(scale)")
            XCTAssertTrue(PanelActionMenu.gear(in: window) === gear)
            gear.isLit = false
            XCTAssertEqual(try picture(view), plain, "the menu closed at \(scale)")

            // A click: the pointer rests on the gear before, during and after the menu.
            try pointer(.mouseEntered, at: center, in: window)
            try await waitFor(hovered, "the button's own hover", in: view)
            gear.isLit = true
            XCTAssertEqual(try picture(view), hovered, "one plate, not two, at \(scale)")
            gear.isLit = false
            XCTAssertEqual(try picture(view), hovered, "a pointer that did not move keeps the hover at \(scale)")

            // The pointer leaves while the menu tracks: nothing stays lit.
            gear.isLit = true
            _ = try picture(view)
            try pointer(.mouseExited, at: NSPoint(x: -10, y: -10), in: window)
            XCTAssertEqual(try picture(view), hovered, "the menu still holds the light at \(scale)")
            gear.isLit = false
            try await waitFor(plain, "the plain gear", in: view)
            XCTAssertFalse(window.isVisible)
        }
    }

    /// The lit layer takes no click from the button under it.
    func testTheLitGearStillTakesClicks() throws {
        let spy = Spy()
        let (view, window) = host(PanelFooter(commands: [], settings: .actions(spy.record("actions"))).frame(width: 300), scale: 1)
        defer { window.close() }
        // SwiftUI takes clicks only in a window that is ordered in: this one is clear and outside every display.
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.orderFrontRegardless()
        let gear = try XCTUnwrap(PanelActionMenu.gear(in: window))
        let center = gear.convert(NSPoint(x: gear.bounds.midX, y: gear.bounds.midY), to: nil)
        XCTAssertNil(gear.hitTest(gear.convert(center, from: nil)))
        for lit in [false, true] {
            gear.isLit = lit
            view.layoutSubtreeIfNeeded()
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: center, modifierFlags: [],
                                                                  timestamp: ProcessInfo.processInfo.systemUptime,
                                                                  windowNumber: window.windowNumber, context: nil,
                                                                  eventNumber: 0, clickCount: 1,
                                                                  pressure: type == .leftMouseDown ? 1 : 0)))
            }
        }
        XCTAssertEqual(spy.log, ["actions", "actions"])
    }

    /// launcha's footer below the open explanation of folder access: whole, in one row and lit like
    /// any other, with larger text too.
    func testLaunchaFooterStaysWholeUnderTheFolderExplanationWithLargerText() async throws {
        let model = launchaModel()
        model.quicklinks = (0..<40).map { Quicklink(name: "Demo \($0)", link: "https://example.com/\($0)") }
        model.open()
        defer { model.close() }
        model.query = "demo"
        model.isExplainingConsent = true
        XCTAssertGreaterThan(model.rows.count, 20)
        for scale in [CGFloat(1), 1.5, 2] {
            PanelTextScale.ting.value = scale
            let chrome = LaunchaChrome()
            chrome.maxListHeight = 420 * scale
            chrome.maxCardHeight = 600 * scale
            var measured: CGFloat = 0
            let hosting = NSHostingView(rootView: LaunchaView(model: model, chrome: chrome, onActivate: { _ in }, onDismiss: {},
                                                              onShowActions: {}, onCardHeight: { measured = $0 }))
            hosting.sizingOptions = []
            let size = NSSize(width: 520 * scale, height: 640 * scale)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            XCTAssertEqual(measured, 600 * scale, accuracy: 1, "the list gives way at \(scale)")
            let gear = try XCTUnwrap(PanelActionMenu.gear(in: window))
            let rect = gear.convert(gear.bounds, to: nil)
            XCTAssertEqual(rect.height, PanelFooter.targetHeight * scale, accuracy: 0.5)
            XCTAssertEqual(size.height - rect.minY, LaunchaController.cardTop + measured - 16, accuracy: 1.5, "whole at \(scale)")
            let before = try bitmap(hosting)
            gear.isLit = true
            hosting.layoutSubtreeIfNeeded()
            let lit = try bitmap(hosting)
            // Two points inside the plate's top-left corner.
            let corner = (x: rect.minX + 2, y: size.height - rect.maxY + 2)
            XCTAssertGreaterThan(distance(try color(before, hosting, x: corner.x, y: corner.y),
                                          try color(lit, hosting, x: corner.x, y: corner.y)), 0.02, "lit at \(scale)")
        }
    }

    func testFooterRendersInsideEveryPanelWithoutWideningIt() async throws {
        let previous = NSApp.appearance
        defer { NSApp.appearance = previous }
        NSApp.appearance = NSAppearance(named: .darkAqua)
        // launcha with every command of a file result, and the narrowest My Schedule, at both sizes.
        let model = launchaModel()
        model.open()
        defer { model.close() }
        model.query = "demo"
        try await waitUntil("the file result") { model.rows.contains(where: \.isFile) }
        model.select(try XCTUnwrap(model.rows.first { $0.name == "Demo Notes" }).id)
        #if DEBUG
        let startedAt = Date(timeIntervalSince1970: 43_200)
        let schedule = ScheduleModel(service: MockScheduleService(startedAt: startedAt))
        await schedule.refresh(at: startedAt)
        #endif
        for scale in [CGFloat(1), 1.5] {
            PanelTextScale.ting.value = scale
            let chrome = LaunchaChrome()
            var (hosting, window) = host(LaunchaView(model: model, chrome: chrome, onActivate: { _ in }, onDismiss: {},
                                                      onShowActions: {}), scale: scale)
            XCTAssertEqual(hosting.fittingSize.width, LaunchaController.cardWidth * scale, accuracy: 0.5)
            window.close()
            #if DEBUG
            schedule.maxCardWidth = SchedulePanelSize.minimumWidth(textScale: scale)
            (hosting, window) = host(ScheduleView(model: schedule, onRefresh: {}, onRequestAccess: {}, onOpenPrivacy: {},
                                                  onSelect: { _ in }, onJoin: { _ in }, onJoinSelected: {}, onClose: {},
                                                  onShowActions: {}), scale: scale)
            XCTAssertEqual(hosting.fittingSize.width, SchedulePanelSize.minimumWidth(textScale: scale), accuracy: 0.5)
            window.close()
            #endif
            let session = LeaderSession()
            session.leader = "f13"
            session.items = [.url("n", "Project Notes", "https://example.com/notes")]
            (hosting, window) = host(LeaderMenuView(session: session, onSelect: { _ in }, onCommand: { _ in }, onDismiss: {},
                                                    onShowActions: {}), scale: scale)
            XCTAssertEqual(hosting.fittingSize.width, LeaderController.width * scale, accuracy: 0.5)
            XCTAssertFalse(window.isVisible)
            window.close()
        }
    }

    // MARK: Focus

    func testClicksRunTheirCommandOnceAndLeaveKeyboardFocusWhereItWas() throws {
        // A panel with a focused search field: a footer target is a plain, unfocusable button, so its
        // action runs without moving the first responder.
        let spy = Spy()
        let commands = every(ClipbawdView.actions(state: ClipbawdState(history: clipHistory().0),
                                                  onChoose: { _, paste in spy.log.append("choose \(paste)") },
                                                  onPasteAlternate: spy.record("alternate"), onRemove: spy.record("remove"),
                                                  onDismiss: spy.record("dismiss")))
        let hosting = NSHostingView(rootView: PanelFooter(commands: commands, note: ClipbawdView.footerNote,
                                                          settings: .actions(spy.record("actions")))
            .frame(width: 720))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 720, height: hosting.fittingSize.height + 30))
        hosting.frame = NSRect(x: 0, y: 30, width: 720, height: hosting.fittingSize.height)
        container.addSubview(field)
        container.addSubview(hosting)
        let window = NSWindow(contentRect: container.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = container
        hosting.layoutSubtreeIfNeeded()
        XCTAssertTrue(window.makeFirstResponder(field))
        let focused = window.firstResponder
        XCTAssertFalse(hosting.acceptsFirstResponder && window.firstResponder === hosting)
        for command in commands {
            spy.log = []
            command.perform()
            XCTAssertEqual(spy.log.count, 1, command.text)
            XCTAssertTrue(window.firstResponder === focused, "\(command.text) took the keyboard focus")
        }
        XCTAssertFalse(window.isVisible)
    }
}
