@testable import TingRuntime
import AppKit
import XCTest
import TingCore
import BobukUI
@testable import Ting

/// `microApps.keepPanelsFor`: a focus loss hides the flow and keeps it, the same micro-app hotkey or
/// launcha shows it again, and expiry or another start drops it. A temporary `TING_CONFIG` with its
/// micro-apps folder, fake hotkeys, an off-screen flow, a fake expiry clock and a fake execution keep
/// the tests away from the screen, the keyboard and the person's data.
@MainActor
final class MicroAppRetentionTests: XCTestCase {
    /// The expiry clock: `fire()` stands in for the passing of `keepPanelsFor`.
    @MainActor
    final class FakeExpiry {
        struct Timer {
            var delay: Duration
            var fire: @MainActor () -> Void
            var cancelled = false
        }

        private(set) var timers: [Timer] = []
        var pending: [Timer] { timers.filter { !$0.cancelled } }

        func schedule(_ delay: Duration, _ fire: @escaping @MainActor () -> Void) -> () -> Void {
            let index = timers.count
            timers.append(Timer(delay: delay, fire: fire))
            return { [weak self] in self?.timers[index].cancelled = true }
        }

        /// The time of every running timer passes.
        func fire() {
            for timer in pending { timer.fire() }
        }

        /// A timer that was cancelled still fires, as a late callback would.
        func fireStale(_ index: Int) {
            timers[index].fire()
        }
    }

    /// One run of the fake execution: it ends only when the test says so, or when it is cancelled.
    @MainActor
    final class FakeRun {
        let runner: MicroAppRunner
        let progress: @Sendable (MicroAppRunProgress) -> Void
        /// A run that keeps working after its cancellation, to send late updates.
        var ignoresCancellation = false
        private(set) var cancellations = 0
        private var end: CheckedContinuation<MicroAppRunResult, Never>?

        init(runner: MicroAppRunner, progress: @escaping @Sendable (MicroAppRunProgress) -> Void) {
            self.runner = runner
            self.progress = progress
        }

        func wait() async -> MicroAppRunResult {
            await withCheckedContinuation { end = $0 }
        }

        func cancel() {
            cancellations += 1
            guard !ignoresCancellation else { return }
            finish(.cancelled(MicroAppRunOutput()))
        }

        func finish(_ result: MicroAppRunResult) {
            end?.resume(returning: result)
            end = nil
        }

        func finish(stdout: String) {
            finish(.success(MicroAppRunOutput(stdout: stdout)))
        }

        /// Asks the person through the flow, as an `ask` or `choose` step does.
        func ask(_ request: MicroAppInteraction) async throws -> String {
            try await XCTUnwrap(runner.interact)(request)
        }
    }

    @MainActor
    final class FakeExecution {
        private(set) var runs: [FakeRun] = []
        var last: FakeRun? { runs.last }

        func run(_ runner: MicroAppRunner, progress: @escaping @Sendable (MicroAppRunProgress) -> Void) async -> MicroAppRunResult {
            let run = FakeRun(runner: runner, progress: progress)
            runs.append(run)
            return await withTaskCancellationHandler {
                await run.wait()
            } onCancel: {
                Task { @MainActor in run.cancel() }
            }
        }
    }

    private struct Fixture {
        let model: AppModel
        let flow: MicroAppFlowController
        let expiry: FakeExpiry
        let execution: FakeExecution
        let pasteboard: NSPasteboard
        let approvals: MicroAppApprovalStore
        let store: ConfigStore
        let keyboard: FakeKeyboard
    }

    private static let files = [
        "demo.yaml": "format: ting.microapp/2\ndescription: Demo.\ninput: none\nsteps:\n  - text: demo\noutput:\n  to: [panel]\n",
        "other.yaml": "format: ting.microapp/2\ndescription: Other.\ninput: none\nsteps:\n  - text: other\noutput:\n  to: [panel]\n",
        "copy.yaml": "format: ting.microapp/2\ndescription: Copy.\ninput: none\nsteps:\n  - text: copy\noutput:\n  to: [clipboard]\n",
        "toast.yaml": "format: ting.microapp/2\nrunning_panel: toast\ndescription: Toast.\ninput: none\nsteps:\n  - text: toast\noutput:\n  to: [panel]\n",
        "form.yaml": """
        format: ting.microapp/2
        description: Form.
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

        """,
        "slow.yaml": """
        format: ting.microapp/2
        description: Slow.
        input: none
        steps:
          - command: printf partial; sleep 5
        output:
          to: [panel]

        """,
    ]

    /// `keepPanelsFor` in seconds; `fake: false` runs the real runner.
    private func fixture(keep: Int = 30, fake: Bool = true, approve: Bool = true) throws -> Fixture {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ting-retention-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        // The temporary TING_CONFIG: AppModel reads `$TING_CONFIG.micro/` as its micro-apps folder.
        let store = ConfigStore(url: dir.appendingPathComponent("config.json"))
        var config = Config.sample
        config.microApps.keepPanelsFor = keep
        try store.write(config)
        let folder = MicroAppStore.folderURL(configURL: store.url)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, text) in Self.files {
            try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let approvals = MicroAppApprovalStore(url: dir.appendingPathComponent("approvals.json"))
        let pasteboard = NSPasteboard(name: .init("io.bobuk.ting.tests." + UUID().uuidString))
        addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
        pasteboard.setString("unchanged", forType: .string)
        var runner = MicroAppRunner()
        runner.path = { "/usr/bin:/bin" }
        runner.environment = [:]
        runner.timeLimit = 1
        let keyboard = FakeKeyboard()
        let flow = MicroAppFlowController(approvals: approvals,
            values: MicroAppValueStore(url: dir.appendingPathComponent("values.json")),
            runner: runner, pasteboard: pasteboard, presentsWindow: false, keyboard: keyboard, frontmost: { nil },
            linkNotice: MicroAppLinkNoticeStore(url: dir.appendingPathComponent("links.json")))
        addTeardownBlock { @MainActor in flow.close() }
        let expiry = FakeExpiry()
        flow.scheduleExpiry = { expiry.schedule($0, $1) }
        let execution = FakeExecution()
        if fake {
            flow.execute = { runner, _, _, _, _, progress in await execution.run(runner, progress: progress) }
        }
        // Fake hotkeys: `start` wires launcha and the flow and never registers a real hotkey.
        let model = AppModel(presentsWindows: false, store: store, hotkeys: HotkeyService(register: { _, _ in .active }),
                             toastPresenter: NoToasts(), microAppFlow: flow)
        model.start()
        addTeardownBlock { @MainActor in withExtendedLifetime(model) {} }
        XCTAssertEqual(flow.keepPanelsFor, .seconds(keep))
        if approve {
            for entry in model.microApps {
                XCTAssertEqual(entry.issues, [], entry.file)
                try approvals.approve(id: try XCTUnwrap(entry.app?.id), hash: entry.contentHash)
            }
        }
        return Fixture(model: model, flow: flow, expiry: expiry, execution: execution, pasteboard: pasteboard,
                       approvals: approvals, store: store, keyboard: keyboard)
    }

    @MainActor
    final class NoToasts: ToastPresenting {
        private(set) var messages: [String] = []
        var isVisible: Bool { false }
        var entries: [ToastEntry] { [] }
        @discardableResult
        func show(_ message: String, kind: ToastKind, indicator: ToastIndicator?, duration: TimeInterval?,
                  onClick: (@MainActor () -> Void)?) -> ToastStack.Admission {
            messages.append(message)
            return .dropped
        }
        func hide() {}
    }

    /// Ends as soon as `condition` holds: the limit only bounds a failure on a busy machine.
    private func waitUntil(_ what: String = "condition", _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(20)
        while !condition(), Date() < end { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), "timed out waiting for \(what)")
    }

    /// The fake execution of the open run has started.
    private func started(_ f: Fixture, count: Int = 1) async throws -> FakeRun {
        try await waitUntil("run \(count)") { f.execution.runs.count == count }
        return try XCTUnwrap(f.execution.last)
    }

    private func state(_ f: Fixture) -> String {
        switch f.flow.session.state {
        case .closed: "closed"
        case .approval: "approval"
        case .form: "form"
        case .working: "working"
        case .interaction: "interaction"
        case .result: "result"
        }
    }

    private func result(_ f: Fixture) -> MicroAppPanelContent? {
        if case .result(let content) = f.flow.session.state { content } else { nil }
    }

    // MARK: Hiding and restoring

    func testWorkingRunHidesAndUpdatesQuietlyThenTheMicroAppHotkeyRestoresIt() async throws {
        let f = try fixture()
        f.model.setMicroHotkey(Hotkey(string: "cmd+f15")!, for: "demo")
        f.model.hotkeyPressed(.micro(0), at: 1)
        let run = try await started(f)
        XCTAssertEqual(state(f), "working")
        let shown = f.flow.presentations

        f.flow.dismiss(.resignedKey)
        XCTAssertTrue(f.flow.isRetained)
        XCTAssertEqual(f.expiry.pending.map(\.delay), [.seconds(30)])

        // Output and the end come while hidden: the session takes them, nothing is shown.
        run.progress(MicroAppRunProgress(index: 0, count: 1, kind: .text, liveOutput: "half"))
        try await waitUntil("hidden output") { f.flow.session.progress?.liveOutput == "half" }
        run.finish(stdout: "done")
        try await waitUntil("hidden result") { result(f) != nil }
        XCTAssertEqual(result(f)?.text, "done")
        XCTAssertTrue(f.flow.isRetained)
        XCTAssertEqual(f.flow.presentations, shown)

        // The same hotkey shows the result; the run did not start again and the expiry is gone.
        f.model.hotkeyPressed(.micro(0), at: 2)
        XCTAssertFalse(f.flow.isRetained)
        XCTAssertEqual(f.flow.presentations, shown + 1)
        XCTAssertEqual(result(f)?.text, "done")
        XCTAssertEqual(f.execution.runs.count, 1)
        XCTAssertTrue(f.expiry.pending.isEmpty)
        // A press on the shown flow closes it, as before.
        f.model.hotkeyPressed(.micro(0), at: 3)
        XCTAssertEqual(state(f), "closed")
    }

    func testLaunchaHotkeyDoubleTapAndOpenActionRestoreInsteadOfOpeningLauncha() async throws {
        let f = try fixture()
        f.model.launchaModel.onStartMicro?(.id("demo"))
        _ = try await started(f)
        let routes: [(String, () -> Void)] = [
            ("hotkey", { f.model.hotkeyPressed(.launcha, at: 10) }),
            ("double tap", { f.model.leader.onDoubleTap?() }),
            ("open action", { f.model.openLauncha() }),
        ]
        for (index, (name, route)) in routes.enumerated() {
            f.model.hotkeyReleased(.launcha)
            f.flow.dismiss(.resignedKey)
            XCTAssertTrue(f.flow.isRetained, name)
            let shown = f.flow.presentations
            route()
            XCTAssertFalse(f.flow.isRetained, name)
            XCTAssertFalse(f.model.launcha.isOpen, name)
            XCTAssertEqual(f.flow.presentations, shown + 1, name)
            XCTAssertEqual(state(f), "working", name)
            XCTAssertEqual(f.execution.runs.count, 1, name)
            XCTAssertEqual(f.expiry.timers.count, index + 1, name)
            XCTAssertTrue(f.expiry.pending.isEmpty, name)
        }
        // With nothing kept, launcha opens as before.
        f.flow.close()
        f.model.openLauncha()
        XCTAssertTrue(f.model.launcha.isOpen)
    }

    func testLaunchaHotkeyAndDoubleTapToggleARunningFlowWithoutLauncha() async throws {
        let f = try fixture()
        f.model.update { $0.leader = Hotkey(string: "cmd+f13") }
        XCTAssertFalse(f.model.config.leaders.isEmpty)
        f.flow.start(id: "demo")
        _ = try await started(f)
        XCTAssertTrue(f.flow.isOnScreen)
        var time: TimeInterval = 100
        func hotkey() {
            f.model.hotkeyPressed(.launcha, at: time)
            f.model.hotkeyReleased(.launcha)
            time += 10
        }
        func doubleTap(selectaTookFocus: Bool) {
            f.model.hotkeyPressed(.leader, at: time)
            f.model.hotkeyReleased(.leader)
            // A slow double tap: selecta showed and hid the panel before the second tap.
            if selectaTookFocus { f.flow.dismiss(.resignedKey) }
            f.model.hotkeyPressed(.leader, at: time + 0.1)
            f.model.hotkeyReleased(.leader)
            time += 10
        }
        let routes: [(String, () -> Void)] = [
            ("hotkey", hotkey),
            ("quick double tap", { doubleTap(selectaTookFocus: false) }),
            ("slow double tap", { doubleTap(selectaTookFocus: true) }),
        ]
        for (name, route) in routes {
            route()
            XCTAssertTrue(f.flow.isRetained, name)
            XCTAssertFalse(f.flow.isOnScreen, name)
            XCTAssertFalse(f.model.launcha.isOpen, name)
            route()
            XCTAssertFalse(f.flow.isRetained, name)
            XCTAssertTrue(f.flow.isOnScreen, name)
            XCTAssertFalse(f.model.launcha.isOpen, name)
            XCTAssertEqual(state(f), "working", name)
        }
        XCTAssertEqual(f.execution.runs.count, 1)
        // Esc closes the flow: launcha opens.
        f.flow.dismiss(.escape)
        hotkey()
        XCTAssertTrue(f.model.launcha.isOpen)
    }

    // MARK: launcha gestures

    /// The ways to ask for launcha. A double tap differs in what its first tap does to the flow panel.
    private enum Gesture: String, CaseIterable {
        case hotkey
        /// The second tap comes before the flow panel has lost focus.
        case doubleTap
        /// selecta is key but still invisible (`showDelay`), so the first tap already took the focus.
        case doubleTapDuringShowDelay
        /// selecta showed before the second tap.
        case slowDoubleTap
    }

    /// The clock of the simulated presses: every gesture is a fresh one.
    private var pressTime: TimeInterval = 100

    /// A fixture whose leader has a (never registered) hotkey, so its double tap works.
    private func gestureFixture(keep: Int = 30, approve: Bool = true) throws -> Fixture {
        let f = try fixture(keep: keep, approve: approve)
        f.model.update { $0.leader = Hotkey(string: "cmd+f13") }
        XCTAssertFalse(f.model.config.leaders.isEmpty)
        return f
    }

    /// Feeds the hotkey callbacks of `gesture`; `between` runs between the taps of a double tap.
    private func perform(_ gesture: Gesture, _ f: Fixture, between: () async throws -> Void = {}) async throws {
        defer { pressTime += 10 }
        guard gesture != .hotkey else {
            f.model.hotkeyPressed(.launcha, at: pressTime)
            f.model.hotkeyReleased(.launcha)
            return
        }
        f.model.hotkeyPressed(.leader, at: pressTime)
        f.model.hotkeyReleased(.leader)
        XCTAssertTrue(f.model.leader.isOpen, gesture.rawValue)
        XCTAssertFalse(f.model.leader.session.isVisible, gesture.rawValue)
        if gesture == .slowDoubleTap { f.model.leader.session.isVisible = true }
        // The panel's own callback, as AppKit calls it when selecta becomes key. A hidden panel gets none.
        if gesture != .doubleTap, f.flow.isOnScreen { f.flow.flowPanel?.dismiss(.resignedKey) }
        try await between()
        f.model.hotkeyPressed(.leader, at: pressTime + 0.1)
        f.model.hotkeyReleased(.leader)
        XCTAssertFalse(f.model.leader.isOpen, gesture.rawValue)
    }

    /// A fresh `gesture` with no flow panel opens launcha; closes it again.
    private func assertOpensLauncha(_ gesture: Gesture, _ f: Fixture, _ note: String = "", line: UInt = #line) async throws {
        try await perform(gesture, f)
        XCTAssertTrue(f.model.launcha.isOpen, "\(gesture) \(note)", line: line)
        f.model.launcha.close()
    }

    /// `gesture` hides the shown panel and keeps its flow; the next one brings it back in the same state.
    private func assertHidesAndRestores(_ gesture: Gesture, _ f: Fixture, line: UInt = #line) async throws {
        let before = state(f)
        let note = "\(gesture) \(before)"
        XCTAssertTrue(f.flow.isOnScreen, note, line: line)
        try await perform(gesture, f)
        XCTAssertTrue(f.flow.isRetained, note, line: line)
        XCTAssertFalse(f.flow.isOnScreen, note, line: line)
        XCTAssertFalse(f.model.launcha.isOpen, note, line: line)
        XCTAssertEqual(f.expiry.pending.count, 1, note, line: line)
        try await perform(gesture, f)
        XCTAssertFalse(f.flow.isRetained, note, line: line)
        XCTAssertTrue(f.flow.isOnScreen, note, line: line)
        XCTAssertFalse(f.model.launcha.isOpen, note, line: line)
        XCTAssertTrue(f.expiry.pending.isEmpty, note, line: line)
        XCTAssertEqual(state(f), before, note, line: line)
    }

    func testEveryLaunchaGestureRefusesAnApprovalWithoutOpeningLauncha() async throws {
        let f = try gestureFixture(approve: false)
        for gesture in Gesture.allCases {
            f.flow.start(id: "demo")
            XCTAssertEqual(state(f), "approval", gesture.rawValue)
            XCTAssertTrue(f.flow.isOnScreen, gesture.rawValue)
            try await perform(gesture, f)
            XCTAssertEqual(state(f), "closed", gesture.rawValue)
            XCTAssertFalse(f.flow.isRetained, gesture.rawValue)
            XCTAssertFalse(f.flow.isOnScreen, gesture.rawValue)
            XCTAssertFalse(f.model.launcha.isOpen, gesture.rawValue)
            f.approvals.load()
            XCTAssertTrue(f.approvals.approvals.approvals.isEmpty, gesture.rawValue)
            // The refused panel used up only its own gesture.
            try await assertOpensLauncha(gesture, f, "after a refusal")
        }
        // Nothing was ever kept or run.
        XCTAssertTrue(f.expiry.timers.isEmpty)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(f.execution.runs.isEmpty)
    }

    func testADoubleTapBegunOnAPanelIsUsedUpWhenTheRunEndsBetweenTheTaps() async throws {
        let f = try gestureFixture()
        for (index, gesture) in Gesture.allCases.filter({ $0 != .hotkey }).enumerated() {
            f.flow.start(id: "copy")
            let run = try await started(f, count: index + 1)
            XCTAssertTrue(f.flow.isOnScreen, gesture.rawValue)
            try await perform(gesture, f) {
                run.finish(stdout: "copied \(index)")
                try await waitUntil("closed") { state(f) == "closed" }
            }
            XCTAssertEqual(f.pasteboard.string(forType: .string), "copied \(index)")
            XCTAssertEqual(state(f), "closed", gesture.rawValue)
            XCTAssertFalse(f.flow.isRetained, gesture.rawValue)
            XCTAssertFalse(f.model.launcha.isOpen, gesture.rawValue)
            XCTAssertTrue(f.expiry.pending.isEmpty, gesture.rawValue)
            try await assertOpensLauncha(gesture, f, "after the run ended")
        }
        XCTAssertEqual(f.execution.runs.count, 3)
    }

    func testEveryLaunchaGestureHidesAndRestoresEachPanelOfOneRun() async throws {
        let f = try gestureFixture()
        for (index, gesture) in Gesture.allCases.enumerated() {
            f.flow.start(id: "form")
            let form = try XCTUnwrap(f.flow.session.form)
            form.setText("typed", at: 0)
            try await assertHidesAndRestores(gesture, f)
            XCTAssertTrue(f.flow.session.form === form, gesture.rawValue)
            XCTAssertEqual(form.form.fields[0].value, "typed", gesture.rawValue)
            f.flow.handle(.enter)

            let run = try await started(f, count: index + 1)
            run.progress(MicroAppRunProgress(index: 0, count: 1, kind: .text, liveOutput: "half"))
            try await waitUntil("output") { f.flow.session.progress?.liveOutput == "half" }
            try await assertHidesAndRestores(gesture, f)
            XCTAssertEqual(f.flow.session.progress?.liveOutput, "half", gesture.rawValue)

            let ask = Task { try await run.ask(.ask(prompt: "Name", defaultValue: "", placeholder: "", multiline: false, required: true)) }
            try await waitUntil("question") { f.flow.session.interaction != nil }
            f.flow.session.interaction?.text = "answer"
            try await assertHidesAndRestores(gesture, f)
            XCTAssertEqual(f.flow.session.interaction?.text, "answer", gesture.rawValue)
            f.flow.handle(.enter)
            let answer = try await ask.value
            XCTAssertEqual(answer, "answer", gesture.rawValue)

            run.finish(stdout: "done")
            try await waitUntil("result") { result(f) != nil }
            try await assertHidesAndRestores(gesture, f)
            XCTAssertEqual(result(f)?.text, "done", gesture.rawValue)
            XCTAssertEqual(run.cancellations, 0, gesture.rawValue)
            XCTAssertEqual(f.execution.runs.count, index + 1, gesture.rawValue)

            // Esc on the restored panel ends the flow; so does the end of its time while hidden.
            f.flow.dismiss(.escape)
            try await assertOpensLauncha(gesture, f, "after Esc")
            f.flow.start(id: "form")
            try await perform(gesture, f)
            XCTAssertTrue(f.flow.isRetained, gesture.rawValue)
            f.expiry.fire()
            XCTAssertEqual(state(f), "closed", gesture.rawValue)
            try await assertOpensLauncha(gesture, f, "after expiry")
        }
    }

    func testLaunchaOpensOverALiveRunWithNeitherAShownNorAKeptPanel() async throws {
        let f = try gestureFixture()
        let keys = MicroAppKeyboardAction.keys([try XCTUnwrap(Hotkey(string: "cmd+a"))])
        let cases: [(name: String, id: String, delay: Duration, action: MicroAppKeyboardAction?)] = [
            ("before runningPanelDelay", "demo", .seconds(60), nil),
            ("running_panel: toast", "toast", .zero, nil),
            ("after keys", "demo", .zero, keys),
            ("after paste", "demo", .zero, .paste("text", keepOnClipboard: false)),
        ]
        for (index, item) in cases.enumerated() {
            f.flow.runningPanelDelay = item.delay
            f.flow.start(id: item.id)
            let run = try await started(f, count: index + 1)
            if let action = item.action {
                XCTAssertTrue(f.flow.isOnScreen, item.name)
                try await XCTUnwrap(run.runner.keyboard)(action)
                XCTAssertEqual(f.keyboard.sent.last?.action, action, item.name)
            }
            for gesture in Gesture.allCases {
                XCTAssertEqual(state(f), "working", item.name)
                XCTAssertFalse(f.flow.isOnScreen, item.name)
                XCTAssertFalse(f.flow.isRetained, item.name)
                try await assertOpensLauncha(gesture, f, item.name)
            }
            // The run went on, and its result still shows.
            XCTAssertEqual(run.cancellations, 0, item.name)
            run.finish(stdout: item.name)
            try await waitUntil("result") { result(f) != nil }
            XCTAssertEqual(result(f)?.text, item.name)
            XCTAssertTrue(f.flow.isOnScreen, item.name)
            f.flow.close()
        }
        XCTAssertEqual(f.execution.runs.count, cases.count)
        XCTAssertTrue(f.expiry.timers.isEmpty)
    }

    func testZeroKeepsEveryLaunchaGestureOpeningLauncha() async throws {
        let f = try gestureFixture(keep: 0)
        for (index, gesture) in Gesture.allCases.enumerated() {
            f.flow.start(id: "demo")
            let run = try await started(f, count: index + 1)
            try await assertOpensLauncha(gesture, f, "over a run")
            XCTAssertEqual(state(f), "working", gesture.rawValue)
            XCTAssertEqual(run.cancellations, 0, gesture.rawValue)
            f.flow.close()
        }
        let unapproved = try gestureFixture(keep: 0, approve: false)
        for gesture in Gesture.allCases {
            unapproved.flow.start(id: "demo")
            XCTAssertEqual(state(unapproved), "approval", gesture.rawValue)
            try await assertOpensLauncha(gesture, unapproved, "over an approval")
        }
        XCTAssertTrue(unapproved.execution.runs.isEmpty)
        XCTAssertTrue(f.expiry.timers.isEmpty)
        XCTAssertTrue(unapproved.expiry.timers.isEmpty)
    }

    func testOpenLaunchaFromTheMenuOrASelectaBindingOnlyRestores() async throws {
        let f = try gestureFixture()
        let binding = Item.open("l", "launcha", .launcha)
        let routes: [(String, () -> Void)] = [
            ("menu", { f.model.openLauncha() }),
            ("selecta binding", { f.model.leader.onRun?(binding) }),
        ]
        f.flow.start(id: "demo")
        _ = try await started(f)
        for (index, (name, route)) in routes.enumerated() {
            // A shown panel is not toggled: launcha opens.
            route()
            try await waitUntil("launcha from the \(name)") { f.model.launcha.isOpen }
            XCTAssertTrue(f.flow.isOnScreen, name)
            XCTAssertEqual(f.expiry.timers.count, index, name)
            f.model.launcha.close()
            // A kept one comes back.
            f.flow.dismiss(.resignedKey)
            XCTAssertTrue(f.flow.isRetained, name)
            route()
            try await waitUntil("the kept panel from the \(name)") { f.flow.isOnScreen }
            XCTAssertFalse(f.model.launcha.isOpen, name)
        }
        XCTAssertEqual(f.execution.runs.count, 1)
    }

    func testFormQuestionAndChoiceKeepWhatWasTyped() async throws {
        let f = try fixture()
        f.flow.start(id: "form")
        let form = try XCTUnwrap(f.flow.session.form)
        form.setText("typed", at: 0)
        f.flow.dismiss(.resignedKey)
        XCTAssertTrue(f.flow.isRetained)
        XCTAssertEqual(state(f), "form")
        f.flow.toggle(id: "form")
        XCTAssertTrue(f.flow.session.form === form)
        XCTAssertEqual(form.form.fields[0].value, "typed")
        f.flow.handle(.enter)
        let run = try await started(f)

        // A question asked while the panel is hidden waits quietly with its typed answer.
        let ask = Task { try await run.ask(.ask(prompt: "Name", defaultValue: "", placeholder: "", multiline: false, required: true)) }
        try await waitUntil("question") { f.flow.session.interaction != nil }
        f.flow.session.interaction?.text = "half"
        f.flow.dismiss(.resignedKey)
        f.flow.toggle(id: "form")
        XCTAssertEqual(f.flow.session.interaction?.text, "half")
        f.flow.session.interaction?.text = "answer"
        f.flow.handle(.enter)
        let answer = try await ask.value
        XCTAssertEqual(answer, "answer")

        f.flow.dismiss(.resignedKey)
        let shown = f.flow.presentations
        let choices = [MicroAppInteraction.Choice(id: 0, title: "One", value: "1"), .init(id: 1, title: "Two", value: "2")]
        let choose = Task { try await run.ask(.choose(prompt: "Pick", choices: choices)) }
        try await waitUntil("hidden choice") { f.flow.session.interaction?.isChoice == true }
        XCTAssertEqual(state(f), "interaction")
        XCTAssertEqual(f.flow.presentations, shown)
        f.flow.toggle(id: "form")
        XCTAssertEqual(f.flow.presentations, shown + 1)
        XCTAssertTrue(f.flow.flowPanel?.choosing == true)
        f.flow.handle(.down)
        f.flow.dismiss(.resignedKey)
        f.flow.toggle(id: "form")
        XCTAssertEqual(f.flow.session.interaction?.selectedChoice?.value, "2")
        f.flow.handle(.enter)
        let picked = try await choose.value
        XCTAssertEqual(picked, "2")
        run.finish(stdout: "typed answer 2")
        try await waitUntil("result") { result(f) != nil }
        XCTAssertEqual(f.execution.runs.count, 1)
    }

    func testRepeatedHidingStartsAFreshIntervalAndAStaleTimerDoesNothing() async throws {
        let f = try fixture()
        f.flow.start(id: "demo")
        let run = try await started(f)
        run.finish(stdout: "kept")
        try await waitUntil("result") { result(f) != nil }
        for round in 1...3 {
            f.flow.dismiss(.resignedKey)
            // A second focus loss of a hidden flow does not extend it.
            f.flow.dismiss(.resignedKey)
            XCTAssertEqual(f.expiry.timers.count, round)
            XCTAssertEqual(f.expiry.pending.count, 1)
            XCTAssertTrue(f.flow.restore())
            XCTAssertTrue(f.expiry.pending.isEmpty)
        }
        f.flow.dismiss(.resignedKey)
        // The timers of the earlier hidings fire late: the kept flow stays.
        for index in 0..<3 { f.expiry.fireStale(index) }
        XCTAssertTrue(f.flow.isRetained)
        XCTAssertEqual(result(f)?.text, "kept")
        XCTAssertTrue(f.flow.restore())
        // The last timer fires after the return: nothing closes.
        f.expiry.fireStale(3)
        XCTAssertEqual(result(f)?.text, "kept")
        XCTAssertFalse(f.flow.restore())
    }

    // MARK: Expiry and replacement

    func testExpiryCancelsTheRunAndReleasesTheQuestionOnce() async throws {
        let f = try fixture()
        f.flow.start(id: "demo")
        let run = try await started(f)
        var failures = 0
        let ask = Task {
            do { return try await run.ask(.ask(prompt: "Name", defaultValue: "", placeholder: "", multiline: false, required: false)) }
            catch { failures += 1; throw error }
        }
        try await waitUntil("question") { f.flow.session.interaction != nil }
        f.flow.dismiss(.resignedKey)
        f.expiry.fire()
        XCTAssertEqual(state(f), "closed")
        XCTAssertFalse(f.flow.isRetained)
        do { _ = try await ask.value; XCTFail("the question was answered") } catch {}
        XCTAssertEqual(failures, 1)
        try await waitUntil("cancelled run") { run.cancellations == 1 }
        // A late answer and a later expiry change nothing.
        f.flow.submitAnswer()
        f.expiry.fireStale(0)
        XCTAssertEqual(failures, 1)
        XCTAssertEqual(state(f), "closed")
        // launcha opens again: nothing is kept.
        f.model.openLauncha()
        XCTAssertTrue(f.model.launcha.isOpen)
    }

    func testAnotherStartReplacesTheKeptFlowAndItsLateUpdatesAreDropped() async throws {
        let f = try fixture()
        f.flow.start(id: "demo")
        let old = try await started(f)
        old.ignoresCancellation = true
        var failures = 0
        let ask = Task {
            do { return try await old.ask(.ask(prompt: "Old", defaultValue: "", placeholder: "", multiline: false, required: false)) }
            catch { failures += 1; throw error }
        }
        try await waitUntil("question") { f.flow.session.interaction != nil }
        f.flow.dismiss(.resignedKey)
        XCTAssertTrue(f.flow.isRetained)

        f.flow.toggle(id: "other")
        XCTAssertFalse(f.flow.isRetained)
        XCTAssertTrue(f.expiry.pending.isEmpty)
        let new = try await started(f, count: 2)
        do { _ = try await ask.value; XCTFail("the old question was answered") } catch {}
        XCTAssertEqual(failures, 1)
        XCTAssertEqual(old.cancellations, 1)

        // The stopped run keeps sending: its output, question and end never reach the new flow.
        old.progress(MicroAppRunProgress(index: 0, count: 1, kind: .text, liveOutput: "old"))
        let late = Task { try await old.ask(.ask(prompt: "Late", defaultValue: "", placeholder: "", multiline: false, required: false)) }
        do { _ = try await late.value; XCTFail("a stopped run asked") } catch {}
        old.finish(stdout: "old")
        new.progress(MicroAppRunProgress(index: 0, count: 1, kind: .text, liveOutput: "new"))
        try await waitUntil("new output") { f.flow.session.progress?.liveOutput == "new" }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(state(f), "working")
        XCTAssertNil(f.flow.session.interaction)
        f.expiry.fireStale(0)
        XCTAssertEqual(state(f), "working")
        new.finish(stdout: "new")
        try await waitUntil("new result") { result(f) != nil }
        XCTAssertEqual(result(f)?.text, "new")
        XCTAssertEqual(f.execution.runs.count, 2)
    }

    func testTimeoutStopsAHiddenRunAndKeepsItsPartialOutput() async throws {
        let f = try fixture(fake: false)
        f.flow.start(id: "slow")
        try await waitUntil("working") { state(f) == "working" }
        f.flow.dismiss(.resignedKey)
        let shown = f.flow.presentations
        try await waitUntil("timeout") { result(f) != nil }
        let content = try XCTUnwrap(result(f))
        XCTAssertTrue(content.isError)
        XCTAssertTrue(content.text.contains("partial"), content.text)
        XCTAssertTrue(content.notes.contains { $0.contains(MicroAppResultPlan.timeoutNote(seconds: 1)) }, "\(content.notes)")
        XCTAssertTrue(f.flow.isRetained)
        XCTAssertEqual(f.flow.presentations, shown)
        f.model.openLauncha()
        XCTAssertEqual(f.flow.presentations, shown + 1)
        XCTAssertEqual(result(f), content)
    }

    func testResultDeliveryWithoutAPanelIsUnchangedAndDropsTheKeptFlow() async throws {
        let f = try fixture()
        f.flow.start(id: "copy")
        let run = try await started(f)
        f.flow.dismiss(.resignedKey)
        XCTAssertTrue(f.flow.isRetained)
        run.finish(stdout: "copied text")
        try await waitUntil("closed") { state(f) == "closed" }
        XCTAssertEqual(f.pasteboard.string(forType: .string), "copied text")
        XCTAssertFalse(f.flow.isRetained)
        XCTAssertTrue(f.expiry.pending.isEmpty)
    }

    // MARK: Explicit close, approval and zero

    func testEscCommandWAndCloseButtonCloseWithoutKeeping() async throws {
        let f = try fixture()
        let closes: [(String, () -> Void)] = [
            ("Esc", { f.flow.dismiss(.escape) }),
            ("⌘W", { f.flow.dismiss(.commandW) }),
            ("close button", { f.flow.close() }),
        ]
        for (name, close) in closes {
            f.flow.start(id: "demo")
            let run = try await started(f, count: f.execution.runs.count + 1)
            run.finish(stdout: "shown")
            try await waitUntil("result") { result(f) != nil }
            close()
            XCTAssertEqual(state(f), "closed", name)
            XCTAssertFalse(f.flow.isRetained, name)
            XCTAssertFalse(f.flow.restore(), name)
            f.model.openLauncha()
            XCTAssertTrue(f.model.launcha.isOpen, name)
            f.model.launcha.close()
        }
        XCTAssertTrue(f.expiry.timers.isEmpty)
    }

    func testApprovalAlwaysClosesWithRefusalOnFocusLoss() throws {
        let f = try fixture(approve: false)
        f.flow.start(id: "demo")
        XCTAssertEqual(state(f), "approval")
        f.flow.dismiss(.resignedKey)
        XCTAssertEqual(state(f), "closed")
        XCTAssertFalse(f.flow.isRetained)
        f.approvals.load()
        XCTAssertTrue(f.approvals.approvals.approvals.isEmpty)
        XCTAssertTrue(f.execution.runs.isEmpty)
    }

    func testZeroClosesPanelsAndAWorkingRunPresentsItsResultAsBefore() async throws {
        let f = try fixture(keep: 0)
        f.flow.start(id: "form")
        f.flow.dismiss(.resignedKey)
        XCTAssertEqual(state(f), "closed")

        f.flow.start(id: "demo")
        let run = try await started(f)
        let ask = Task { try await run.ask(.ask(prompt: "Name", defaultValue: "", placeholder: "", multiline: false, required: false)) }
        try await waitUntil("question") { f.flow.session.interaction != nil }
        f.flow.dismiss(.resignedKey)
        XCTAssertEqual(state(f), "closed")
        do { _ = try await ask.value; XCTFail("the question was answered") } catch {}

        f.flow.start(id: "demo")
        let working = try await started(f, count: 2)
        f.flow.dismiss(.resignedKey)
        XCTAssertEqual(state(f), "working")
        XCTAssertFalse(f.flow.isRetained)
        let shown = f.flow.presentations
        working.finish(stdout: "back")
        try await waitUntil("result") { result(f) != nil }
        XCTAssertEqual(f.flow.presentations, shown + 1)
        f.flow.dismiss(.resignedKey)
        XCTAssertEqual(state(f), "closed")
        XCTAssertTrue(f.expiry.timers.isEmpty)
        f.model.openLauncha()
        XCTAssertTrue(f.model.launcha.isOpen)
    }

    func testSettingsBindingSavesAndConfiguresTheFlow() throws {
        let f = try fixture(keep: 0)
        let binding = f.model.binding(\.microApps.keepPanelsFor)
        for value in [45, 180, 0] {
            binding.wrappedValue = value
            XCTAssertEqual(try ConfigStore(url: f.store.url).load().get().microApps.keepPanelsFor, value)
            XCTAssertEqual(f.flow.keepPanelsFor, .seconds(value))
            XCTAssertEqual(binding.wrappedValue, value)
        }
    }
}
