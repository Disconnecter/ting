@testable import TingRuntime
import AppKit
import BobukTestSupport
import XCTest
import TingCore
import TingWidga
@testable import Ting

/// What each feature does in a Ting whose app was replaced (#137) while macOS still calls it trusted.
/// Every system call is a fake: no Accessibility, no events, no hotkeys, a private pasteboard and a
/// temporary config.
@MainActor
final class AppReplacementFeatureTests: XCTestCase {
    private var temp: TemporaryDirectory!
    private var pasteboard: NSPasteboard!
    /// The toasts of the last `model(_:)`; nothing comes on screen.
    private var toasts = OffscreenToasts()
    private let target = MicroAppTarget(pid: 4242, bundleID: "com.example.Editor", name: "Editor")

    override func setUp() async throws {
        _ = NSApplication.shared
        temp = try TemporaryDirectory()
        pasteboard = NSPasteboard(name: NSPasteboard.Name("io.bobuk.ting.tests." + UUID().uuidString))
        put("old")
    }

    override func tearDown() async throws {
        pasteboard.releaseGlobally()
        temp.remove()
    }

    private func put(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private var clipboard: String? { pasteboard.string(forType: .string) }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out: \(what)") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func model(_ harness: ReplacementHarness, windowManager: WindowManaging? = nil, openWindows: OpenWindowsSource? = nil,
                       layouts: WindowLayoutService? = nil, flow: MicroAppFlowController? = nil) -> AppModel {
        toasts = OffscreenToasts()
        return AppModel(presentsWindows: false, store: ConfigStore(url: temp.url.appendingPathComponent("config.json")),
                 windowManager: windowManager, openWindows: openWindows, accessibilityCheck: { true }, layoutService: layouts,
                 toastPresenter: toasts, microAppFlow: flow, replacement: harness.monitor)
    }

    // MARK: Window commands

    func testATrustedButReplacedTingExplainsAWindowCommandAndTouchesNothing() async {
        let harness = ReplacementHarness()
        let ax = FakeAX()
        let model = model(harness, windowManager: WindowManager(gate: harness.disk.gate, api: ax.api, isTrusted: { true },
                                                                frontmostPID: { FakeAX.pid }))
        harness.disk.replace()
        await model.runWindowCommand(.leftHalf).value
        XCTAssertEqual(toasts.entries.map(\.message), [AppReplacementText.error])
        XCTAssertEqual(ax.reads + ax.sets, [])
        XCTAssertFalse(model.accessibility.isOpen, "the permission is not asked for again")
    }

    func testAReplacementIsReportedBeforeAMissingPermission() async {
        let disk = FakeAppOnDisk()
        let manager = WindowManager(gate: disk.gate, api: FakeAX().api, isTrusted: { false }, frontmostPID: { FakeAX.pid })
        disk.replace()
        do {
            try await manager.run(.leftHalf, gap: 0, respectStageManager: false)
            XCTFail("expected an error")
        } catch { XCTAssertEqual(error as? WindowManagementError, .restartRequired) }
    }

    /// The replacement comes at every possible Accessibility call: no change is made after it.
    func testAReplacementDuringAWindowCommandStopsItsNextChange() {
        let displays = [WindowDisplay(frame: CGRect(x: 0, y: 0, width: 1000, height: 800),
                                      visibleFrame: CGRect(x: 0, y: 0, width: 1000, height: 800))]
        let lastCheckedCall = 8 // focused window, position, size, enhanced UI, then three changes and the read back
        for moment in 1..<lastCheckedCall - 1 {
            let disk = FakeAppOnDisk(), ax = FakeAX()
            let worker = WindowAccessibilityWorker(gate: disk.gate, api: ax.api)
            var calls = 0, setsAtReplacement = 0
            ax.onCall = {
                calls += 1
                if calls == moment { disk.replace(); setsAtReplacement = ax.sets.count }
            }
            XCTAssertThrowsError(try worker.run(.leftHalf, gap: 0, pid: FakeAX.pid, displays: displays), "call \(moment)") {
                XCTAssertEqual($0 as? WindowManagementError, .restartRequired)
            }
            XCTAssertEqual(ax.sets.count, setsAtReplacement, "call \(moment)")
        }
    }

    /// Only the files tell: a refusal by an unchanged Ting is a refusal.
    func testAnAccessibilityErrorAloneIsNoReplacement() {
        let disk = FakeAppOnDisk(), ax = FakeAX()
        ax.answers[kAXFocusedWindowAttribute] = .error(.apiDisabled)
        let worker = WindowAccessibilityWorker(gate: disk.gate, api: ax.api)
        XCTAssertThrowsError(try worker.run(.leftHalf, gap: 0, pid: FakeAX.pid, displays: [])) {
            XCTAssertEqual($0 as? WindowManagementError, .accessDenied)
        }
        XCTAssertFalse(disk.gate.check())
        ax.onCall = { disk.replace() }
        XCTAssertThrowsError(try worker.run(.leftHalf, gap: 0, pid: FakeAX.pid, displays: [])) {
            XCTAssertEqual($0 as? WindowManagementError, .restartRequired)
        }
    }

    // MARK: Keys and pasted text

    @MainActor private final class Posts {
        var keys: [UInt16] = []
        var onPost: () -> Void = {}
        var onFrontmost: () -> Void = {}
    }

    private func keyboard(_ disk: FakeAppOnDisk, _ posts: Posts, trusted: Bool = true) -> MicroAppKeyboard {
        MicroAppKeyboard(pasteboard: pasteboard, gate: disk.gate, system: MicroAppKeyboardSystem(
            isTrusted: { trusted }, isSecureInput: { false },
            frontmostPID: { [target] in posts.onFrontmost(); return target.pid }, hasKeyWindow: { false },
            post: { key, _, _ in posts.keys.append(key); posts.onPost() }))
    }

    private let copyKey = Hotkey(string: "cmd+c")!, pasteKey = Hotkey(string: "cmd+v")!

    private func assertRestart(_ what: String, line: UInt = #line, _ work: () async throws -> Void) async {
        do {
            try await work()
            XCTFail("\(what): expected an error", line: line)
        } catch { XCTAssertEqual(error as? MicroAppInputError, .restartRequired, what, line: line) }
    }

    func testAnUnchangedTingSendsKeysAndPastes() async throws {
        let posts = Posts(), keyboard = keyboard(FakeAppOnDisk(), posts)
        try await keyboard.send(.keys([copyKey, pasteKey]), to: target)
        XCTAssertEqual(posts.keys.count, 2)
        var pasted: String?
        posts.onPost = { pasted = self.clipboard }
        try await keyboard.send(.paste("text", keepOnClipboard: false), to: target)
        XCTAssertEqual(posts.keys.count, 3)
        XCTAssertEqual(pasted, "text")
        XCTAssertEqual(clipboard, "old")
    }

    func testATrustedButReplacedTingPostsNothing() async {
        let disk = FakeAppOnDisk(), posts = Posts(), keyboard = keyboard(disk, posts), target = target
        disk.replace()
        let count = pasteboard.changeCount
        await assertRestart("keys") { try await keyboard.send(.keys([pasteKey]), to: target) }
        await assertRestart("paste") { try await keyboard.send(.paste("x", keepOnClipboard: true), to: target) }
        await assertRestart("panel paste") { try await keyboard.pasteKeepingPanel("x", in: target) }
        await assertRestart("Clipbawd paste") { try await keyboard.pressPaste(in: target) }
        let copied = await keyboard.copySelection(from: target)
        XCTAssertNil(copied)
        await assertRestart("no permission either") {
            try await self.keyboard(disk, posts, trusted: false).send(.keys([pasteKey]), to: target)
        }
        XCTAssertEqual(posts.keys, [])
        XCTAssertEqual(pasteboard.changeCount, count, "the clipboard is not touched")
    }

    func testAReplacementWhileTheTargetIsPreparedPostsNothing() async {
        let actions: [(String, @MainActor (MicroAppKeyboard) async throws -> Void)] = [
            ("keys", { [target, pasteKey] in try await $0.send(.keys([pasteKey]), to: target) }),
            ("paste", { [target] in try await $0.send(.paste("x", keepOnClipboard: false), to: target) }),
            ("panel paste", { [target] in try await $0.pasteKeepingPanel("x", in: target) }),
            ("Clipbawd paste", { [target] in try await $0.pressPaste(in: target) }),
        ]
        for (name, action) in actions {
            let disk = FakeAppOnDisk(), posts = Posts(), keyboard = keyboard(disk, posts)
            posts.onFrontmost = { disk.replace() }
            await assertRestart(name) { try await action(keyboard) }
            XCTAssertEqual(posts.keys, [], name)
            XCTAssertEqual(clipboard, "old", name)
        }
    }

    func testAReplacementBetweenTwoKeysStopsTheSecond() async {
        let disk = FakeAppOnDisk(), posts = Posts(), keyboard = keyboard(disk, posts), target = target
        posts.onPost = { disk.replace() }
        await assertRestart("keys") { try await keyboard.send(.keys([copyKey, pasteKey]), to: target) }
        XCTAssertEqual(posts.keys.count, 1)
    }

    /// The text is on the clipboard already when the last check before ⌘V finds the replacement.
    func testAReplacementRightBeforeThePasteKeyPutsTheClipboardBack() async {
        let disk = FakeAppOnDisk(), posts = Posts(), keyboard = keyboard(disk, posts), target = target
        // Looks: the permission, settle, before the clipboard changes, before the key.
        disk.replace(afterLooks: 4)
        await assertRestart("paste") { try await keyboard.send(.paste("x", keepOnClipboard: false), to: target) }
        XCTAssertEqual(posts.keys, [])
        XCTAssertEqual(clipboard, "old")
    }

    /// The scenario of #137: a micro-app with `keys: cmd+v` in a trusted but replaced Ting.
    func testAMicroAppWithKeysShowsTheRestartError() async throws {
        let harness = ReplacementHarness(), posts = Posts()
        var asked = 0
        let flow = self.flow(harness.disk, posts)
        flow.onAccessibilityNeeded = { asked += 1 }
        let catalog = MicroAppCatalog.load([("paste.yaml", "format: ting.microapp/2\ndescription: Test.\ninput: none\nsteps:\n  - keys: cmd+v\n")],
                                           libraries: MicroAppLibraries([]))
        XCTAssertEqual(catalog.issues, [])
        flow.setCatalog(catalog)
        harness.disk.replace()
        flow.start(id: "paste")
        if case .approval = flow.session.state { flow.handle(.commandEnter) }
        try await wait("the error panel") { if case .result = flow.session.state { true } else { false } }
        guard case .result(let content) = flow.session.state else { return XCTFail("expected the error panel") }
        XCTAssertTrue(content.isError)
        XCTAssertTrue(content.text.contains(AppReplacementText.error), content.text)
        XCTAssertEqual(posts.keys, [])
        XCTAssertEqual(asked, 0)
        flow.close()
    }

    private func flow(_ disk: FakeAppOnDisk, _ posts: Posts) -> MicroAppFlowController {
        let target = target
        return MicroAppFlowController(approvals: MicroAppApprovalStore(url: temp.url.appendingPathComponent("approvals.json")),
                                      values: MicroAppValueStore(url: temp.url.appendingPathComponent("values.json")),
                                      runner: MicroAppRunner(), pasteboard: pasteboard, presentsWindow: false,
                                      contextReader: contextReader(disk), keyboard: keyboard(disk, posts), frontmost: { target })
    }

    // MARK: Micro-app context

    private func contextReader(_ disk: FakeAppOnDisk, onRead: @escaping () -> Void = {}) -> MicroAppContextReader {
        let reader = MicroAppContextReader(gate: disk.gate, copySelection: { _ in nil })
        reader.isTrusted = { true }
        reader.selectedText = { _ in onRead(); return "selected" }
        reader.window = { _ in onRead(); return ("Title", "/tmp/a.txt") }
        reader.runningApps = { [] }
        return reader
    }

    func testAccessibilityContextNeedsTheRestartAndOtherContextDoesNot() async throws {
        let disk = FakeAppOnDisk()
        let context = try await contextReader(disk).read([.selection, .window], target: target)
        XCTAssertEqual(context[MicroAppContextField(source: .selection, name: "text")!], "selected")
        XCTAssertEqual(context[MicroAppContextField(source: .window, name: "title")!], "Title")
        for source in [MicroAppContextSource.selection, .window] {
            // Replaced while the app answers: an empty answer would look like no selection.
            let during = FakeAppOnDisk()
            await assertRestart("during \(source)") {
                _ = try await self.contextReader(during, onRead: { during.replace() }).read([source], target: self.target)
            }
        }
        disk.replace()
        var reads = 0
        for source in [MicroAppContextSource.selection, .window] {
            await assertRestart("\(source)") {
                _ = try await self.contextReader(disk, onRead: { reads += 1 }).read([source], target: self.target)
            }
        }
        XCTAssertEqual(reads, 0)
        let app = try await contextReader(disk).read([.app, .finder], target: target)
        XCTAssertEqual(app[MicroAppContextField(source: .app, name: "name")!], "Editor")
    }

    // MARK: Layouts

    @MainActor private final class Layouts: WindowLayoutSystem {
        var isTrusted = true
        var onRead: () -> Void = {}
        var onPlace: () -> Void = {}
        private(set) var reads = 0
        private(set) var placed: [Int] = []
        private let display = LayoutScreen(uuid: "A", name: "A", frame: WindowRect(originX: 0, originY: 0, width: 1000, height: 800),
                                           visibleFrame: WindowRect(originX: 0, originY: 0, width: 1000, height: 800), isMain: true)
        func screens() -> [LayoutScreen] { [display] }
        func runningApps() -> [LayoutApp] { [LayoutApp(pid: 10, bundleID: "com.example.notes", name: "Notes", isHidden: false)] }
        func installedName(bundleID: String) -> String? { nil }
        func launch(bundleID: String) async -> Bool { false }
        func unhide(pid: Int32) {}
        func liveWindows(of apps: [LayoutApp]) async -> [Int32: [LiveLayoutWindow]] {
            reads += 1
            onRead()
            return [10: (0..<2).map { LiveLayoutWindow(id: $0, info: LiveWindowInfo(index: $0, title: "\($0)"), element: nil) }]
        }
        func capturedWindows(of apps: [LayoutApp]) async -> [Int32: [CapturedWindow]] {
            reads += 1
            onRead()
            return [10: (0..<2).map { CapturedWindow(index: $0, title: "\($0)", frame: WindowRect(originX: 0, originY: 0, width: 500, height: 800)) }]
        }
        func place(_ window: LiveLayoutWindow, pid: Int32, frame: WindowRect, visibleFrame: WindowRect) async -> Bool {
            placed.append(window.id)
            onPlace()
            return true
        }
    }

    func testSavingALayoutNeedsTheRestart() async throws {
        for duringRead in [false, true] {
            let harness = ReplacementHarness(), system = Layouts()
            let model = model(harness, layouts: WindowLayoutService(system: system, gate: harness.disk.gate))
            try await model.saveLayout(named: "good")
            if duringRead { system.onRead = { harness.disk.replace() } } else { harness.disk.replace() }
            do {
                try await model.saveLayout(named: "work")
                XCTFail("expected an error")
            } catch { XCTAssertEqual(error.localizedDescription, AppReplacementText.error) }
            XCTAssertEqual(model.config.windowManagement.layouts.map(\.name), ["good"])
            XCTAssertEqual(system.reads, duringRead ? 2 : 1)
            XCTAssertFalse(model.accessibility.isOpen)
        }
    }

    func testApplyingALayoutNeedsTheRestart() async throws {
        let setups: [(String, Int, (Layouts, FakeAppOnDisk) -> Void)] = [
            ("before", 0, { $1.replace() }),
            ("while windows are read", 0, { system, disk in system.onRead = { disk.replace() } }),
            ("between two windows", 1, { system, disk in system.onPlace = { disk.replace() } }),
        ]
        for (name, placed, setUp) in setups {
            let harness = ReplacementHarness(), system = Layouts()
            let service = WindowLayoutService(system: system, gate: harness.disk.gate)
            let model = model(harness, layouts: service)
            let layout = try await service.capture(name: "work")
            setUp(system, harness.disk)
            let problems = await service.restore(layout)
            XCTAssertNil(problems, name)
            XCTAssertEqual(system.placed.count, placed, name)
            XCTAssertEqual(toasts.entries.map(\.message), [AppReplacementText.error], name)
            XCTAssertFalse(model.accessibility.isOpen, name)
        }
    }

    // MARK: Switch Window

    private let window = OpenWindow(pid: 104, bundleID: nil, appName: "Editor", title: "Note", index: 0)

    func testSwitchWindowAsksToRestartInsteadOfListing() async throws {
        let harness = ReplacementHarness()
        let source = FakeOpenWindows([window])
        let model = model(harness, openWindows: source)
        harness.disk.replace()
        harness.monitor.poll()
        model.windowSwitch.open()
        XCTAssertTrue(model.windowSwitch.state.needsRestart)
        XCTAssertFalse(model.windowSwitch.state.needsAccess)
        XCTAssertEqual(model.windowSwitch.state.rows, [])
        model.windowSwitch.restart()
        XCTAssertFalse(model.windowSwitch.isOpen)
        XCTAssertEqual(harness.events.last, "quit")
    }

    func testAChosenWindowIsNotSwitchedToAndSaysWhy() async throws {
        for duringSwitch in [false, true] {
            let harness = ReplacementHarness()
            let disk = harness.disk, window = window
            let raised = Raised()
            let source = SystemOpenWindows(
                runningApps: { [WindowSwitchTarget(pid: 104, bundleID: nil, name: "Editor")] },
                readScreen: { WindowSwitchScreen(frontToBack: [104], withWindows: [104]) },
                readApp: { app, _ in
                    (WindowSwitchApp(pid: app.pid, bundleID: nil, name: app.name, windows: [.init(title: window.title)]),
                     [AXElementBox(element: AXUIElementCreateApplication(app.pid))])
                },
                bringForward: { _ in disk.replace(); return false },
                activate: { raised.pids.append($0) }, gate: disk.gate)
            let model = model(harness, openWindows: source)
            model.windowSwitch.open()
            try await wait("rows") { model.windowSwitch.state.rows.count == 1 && !model.windowSwitch.state.isLoading }
            if !duringSwitch { disk.replace() }
            await model.windowSwitch.choose()?.value
            XCTAssertEqual(raised.pids, [], "during: \(duringSwitch)")
            XCTAssertEqual(toasts.entries.map(\.message), [AppReplacementText.error])
        }
    }

    @MainActor private final class Raised { var pids: [Int32] = [] }

    func testAReplacementWhileWindowsAreReadDropsTheIncompleteList() async throws {
        let harness = ReplacementHarness(), disk = harness.disk
        let source = SystemOpenWindows(
            runningApps: { [WindowSwitchTarget(pid: 104, bundleID: nil, name: "Editor")] },
            readScreen: { WindowSwitchScreen(frontToBack: [104], withWindows: [104]) },
            readApp: { app, _ in
                disk.replace()
                return (WindowSwitchApp(pid: app.pid, bundleID: nil, name: app.name, windows: [], answered: false), [])
            },
            bringForward: { _ in true }, activate: { _ in }, gate: disk.gate)
        let model = model(harness, openWindows: source)
        model.windowSwitch.open()
        try await wait("the restart notice") { model.windowSwitch.state.needsRestart }
        XCTAssertEqual(model.windowSwitch.state.rows, [])
        model.windowSwitch.close()
    }

    // MARK: Dock badges

    func testDockBadgesStopReadingTheDockWithOneSteadyState() async {
        let disk = FakeAppOnDisk()
        let badges = DockBadges(gate: disk.gate)
        disk.replace()
        for _ in 0..<3 {
            do {
                _ = try await badges.read(["com.apple.mail"])
                XCTFail("expected no reading")
            } catch {
                // The resident reports only changes of a block's state, so the same state is one report,
                // and not the state that asks for Accessibility.
                XCTAssertEqual((error as? WidgetError)?.category, .dockUnavailable)
            }
        }
    }

    // MARK: Clipboard privacy

    private func capture(_ checker: ClipPrivacyChecker, app: String) async throws -> ClipCapture {
        let monitor = ClipboardMonitor(pasteboard: pasteboard, frontmost: { .init(pid: 77, bundleID: app, name: "Browser") },
                                       secureInput: { false }, privacy: checker)
        var captures: [ClipCapture] = []
        monitor.onCapture = { captures.append($0) }
        put("secret \(UUID())")
        monitor.poll()
        try await wait("the capture") { !captures.isEmpty }
        return captures[0]
    }

    func testACopyIsDiscardedWhenTheTitleCannotBeChecked() async throws {
        let firefox = "org.mozilla.firefox"
        let disk = FakeAppOnDisk()
        var reads = 0
        let checker = ClipPrivacyChecker(gate: disk.gate, isTrusted: { true }, windowTitle: { _ in reads += 1; return "Example" })
        let kept = try await capture(checker, app: firefox)
        XCTAssertFalse(kept.privateContext)
        // Without the permission nothing changes: such a copy was always kept.
        let untrusted = try await capture(ClipPrivacyChecker(gate: disk.gate, isTrusted: { false }, windowTitle: { _ in "" }), app: firefox)
        XCTAssertFalse(untrusted.privateContext)

        // Replaced during the read, whose empty title looks like an ordinary window.
        let during = FakeAppOnDisk()
        let racing = ClipPrivacyChecker(gate: during.gate, isTrusted: { true }, windowTitle: { _ in during.replace(); return "" })
        let raced = try await capture(racing, app: firefox)
        XCTAssertTrue(raced.privateContext)

        disk.replace()
        let discarded = try await capture(checker, app: firefox)
        XCTAssertTrue(discarded.privateContext)
        XCTAssertEqual(reads, 1)

        // Apps without a privacy check do not depend on Accessibility.
        let editor = try await capture(checker, app: "com.example.editor")
        XCTAssertFalse(editor.privateContext)

        let history = ClipbawdHistory(monitor: ClipboardMonitor(pasteboard: pasteboard,
            frontmost: { .init(pid: 77, bundleID: firefox, name: "Firefox") }, secureInput: { false }, privacy: checker), pasteboard: pasteboard)
        history.configure(ClipbawdSettings())
        defer { history.configure({ var off = ClipbawdSettings(); off.enabled = false; return off }()) }
        put("not kept")
        history.monitor.poll()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(history.history.entries.count, 0)
    }

    /// The AppleScript check of Chromium browsers does not use Accessibility: it still decides.
    func testTheScriptCheckStaysIndependent() async {
        let disk = FakeAppOnDisk()
        disk.replace()
        let checker = ClipPrivacyChecker(gate: disk.gate, isTrusted: { true }, windowTitle: { _ in "" })
        // An app that does not exist gives no permission to ask it: the copy is kept, as before.
        let isPrivate = await checker.isPrivate(.script("return \"normal\""), pid: 77, bundleID: "io.bobuk.ting.tests.no-such-app")
        XCTAssertFalse(isPrivate)
    }
}
