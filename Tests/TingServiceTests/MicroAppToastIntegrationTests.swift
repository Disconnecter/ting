@testable import TingRuntime
import AppKit
import XCTest
import TingCore
import BobukCore
@testable import BobukUI
@testable import Ting

/// The toasts of `AppModel` with a `running_panel: toast` micro-app: the ordinary notifications and
/// the run's capsule share one guarded path. A temporary config, an off-screen flow and a recording
/// presenter keep the tests away from the screen and the person's data.
@MainActor
final class MicroAppToastIntegrationTests: XCTestCase {
    /// Records what `AppModel` shows on BobukKit's own stack rules; `wait(_:)`, `activity()` and
    /// `click()` stand in for the timer, the person's input and the pointer.
    final class RecordingPresenter: ToastPresenting {
        struct Toast: Equatable {
            var message: String
            var kind: ToastKind = .confirmation
            var indicator: ToastIndicator?
            var duration: TimeInterval?
            var clickable: Bool
        }

        private(set) var shown: [Toast] = []
        private var stack = ToastStack()
        private var toasts: [ToastEntry.ID: Toast] = [:]
        private var actions: [ToastEntry.ID: @MainActor () -> Void] = [:]
        private var now: TimeInterval = 0

        var entries: [ToastEntry] { stack.entries }
        var isVisible: Bool { !stack.isEmpty }
        /// The newest toast on screen.
        var current: Toast? { stack.entries.last.flatMap { toasts[$0.id] } }

        @discardableResult
        func show(_ message: String, kind: ToastKind, indicator: ToastIndicator?, duration: TimeInterval?,
                  onClick: (@MainActor () -> Void)?) -> ToastStack.Admission {
            now += 1
            let toast = Toast(message: message, kind: kind, indicator: indicator, duration: duration, clickable: onClick != nil)
            shown.append(toast)
            let admission = stack.push(message, kind: kind, duration: duration, at: now)
            if case .added(let entry, _) = admission {
                toasts[entry.id] = toast
                actions[entry.id] = onClick
            }
            return admission
        }

        func hide() {
            stack.removeAll()
            actions = [:]
        }

        /// The person moves the pointer, clicks or presses a key: BobukKit reads all three as one last input.
        func activity() {
            now += 0.001
            stack.noteInput(at: now)
        }

        func wait(_ seconds: TimeInterval) {
            now += seconds
            stack.expire(at: now)
        }

        /// Like `ToastController`: the click hides only the newest toast, then runs its action.
        func click() {
            guard let id = stack.entries.last?.id, let action = actions[id] else { return }
            stack.remove(id: id)
            actions[id] = nil
            action()
        }
    }

    private static let missingLayout = WindowLayoutRules.Problem.notFound("missing").description

    private func makeModel(_ body: String, presenter: ToastPresenting,
                           notifier: MicroAppStepsRunnerTests.Recorder? = nil) throws -> (AppModel, MicroAppFlowController) {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ting-micro-toast-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let store = ConfigStore(url: dir.appendingPathComponent("config.json"))
        let folder = MicroAppStore.folderURL(configURL: store.url)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try ("format: ting.microapp/2\nrunning_panel: toast\ndescription: Demo.\ninput: none\n" + body)
            .write(to: folder.appendingPathComponent("demo.yaml"), atomically: true, encoding: .utf8)
        let approvals = MicroAppApprovalStore(url: dir.appendingPathComponent("approvals.json"))
        let pasteboard = NSPasteboard(name: .init("io.bobuk.ting.tests." + UUID().uuidString))
        addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
        var runner = MicroAppRunner()
        runner.path = { "/usr/bin:/bin" }
        runner.environment = [:]
        // Never the system sender.
        runner.notify = { title, message in notifier?.add("\(title): \(message)") }
        let flow = MicroAppFlowController(approvals: approvals,
            values: MicroAppValueStore(url: dir.appendingPathComponent("values.json")),
            runner: runner, pasteboard: pasteboard, presentsWindow: false,
            linkNotice: MicroAppLinkNoticeStore(url: dir.appendingPathComponent("links.json")))
        addTeardownBlock { @MainActor in flow.close() }
        // Fake hotkeys: `start` wires the toasts and the flow and never registers a real hotkey.
        let model = AppModel(presentsWindows: false, store: store, hotkeys: HotkeyService(register: { _, _ in .active }),
                             toastPresenter: presenter, microAppFlow: flow)
        model.start()
        // The model's hooks hold it weakly: keep it for the whole test.
        addTeardownBlock { @MainActor in withExtendedLifetime(model) {} }
        let entry = try XCTUnwrap(model.microApps.first { $0.file == "demo.yaml" })
        XCTAssertEqual(entry.issues, [])
        try approvals.approve(id: "demo", hash: entry.contentHash)
        return (model, flow)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(20)
        while !condition(), Date() < end { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "timed out")
    }

    private func isWorking(_ flow: MicroAppFlowController) -> Bool {
        if case .working = flow.session.state { true } else { false }
    }

    private let running = RecordingPresenter.Toast(message: "demo", indicator: .progress, duration: nil, clickable: true)
    private let done = RecordingPresenter.Toast(message: "demo", indicator: .success, duration: 3, clickable: false)
    private var notFound: RecordingPresenter.Toast {
        RecordingPresenter.Toast(message: Self.missingLayout, kind: .warning, indicator: nil, duration: 6, clickable: false)
    }

    private func copied(_ seconds: TimeInterval) -> RecordingPresenter.Toast {
        RecordingPresenter.Toast(message: MicroAppResultPlan.copiedNote, indicator: nil, duration: seconds, clickable: false)
    }

    private let toClipboard = "\noutput:\n  to: [clipboard]\n"

    func testSpinnerHoldsNotificationsBackAndTheCheckMarkDoesNot() async throws {
        let toasts = RecordingPresenter()
        let (model, flow) = try makeModel("command: sleep 0.3\n", presenter: toasts)
        model.restoreLayout(named: "missing")
        XCTAssertEqual(toasts.current, notFound)

        flow.start(id: "demo")
        try await waitUntil { toasts.current == running }
        XCTAssertEqual(toasts.shown, [notFound, running])
        // A notification while the spinner is on screen is dropped.
        model.restoreLayout(named: "missing")
        XCTAssertEqual(toasts.shown, [notFound, running])

        // Success with no output: the ✓ replaces the spinner in place and lets clicks through.
        try await waitUntil { flow.session.state == .closed }
        XCTAssertEqual(toasts.shown, [notFound, running, done])
        XCTAssertEqual(toasts.current, done)
        toasts.click()
        XCTAssertEqual(toasts.current, done)

        // The ✓ may stay up to 30 s: an error and a warning show next to it. The first warning has gone by then.
        toasts.activity()
        toasts.wait(2)
        XCTAssertEqual(toasts.entries.map(\.kind), [.warning, .confirmation])
        flow.onToast?("Broken", .error, nil)
        XCTAssertEqual(toasts.entries.map(\.kind), [.warning, .confirmation, .error])
        XCTAssertEqual(toasts.shown.count, 4)
    }

    func testAWarningShowsNextToTheCheckMark() async throws {
        let toasts = RecordingPresenter()
        let (model, flow) = try makeModel("command: sleep 0.1\n", presenter: toasts)
        flow.start(id: "demo")
        try await waitUntil { flow.session.state == .closed }
        model.restoreLayout(named: "missing")
        XCTAssertEqual(toasts.shown, [running, done, notFound])
        XCTAssertEqual(toasts.entries.map(\.kind), [.confirmation, .warning])
    }

    /// The end of a run used to clear the whole stack.
    func testAWarningAndAnErrorOnScreenOutliveEveryEndOfARun() async throws {
        let endings: [(name: String, body: String, keep: Int, final: [String])] = [
            ("✓", "command: sleep 0.1\n", 3, ["demo"]),
            ("✓ off", "command: sleep 0.1\n", 0, []),
            ("Copied", "command: sleep 0.1; printf result" + toClipboard, 3, [MicroAppResultPlan.copiedNote]),
            ("No output", "command: sleep 0.1" + toClipboard, 3, [MicroAppResultPlan.noOutputNote]),
            ("Copied off", "command: sleep 0.1; printf result" + toClipboard, 0, []),
            ("result panel", "command: sleep 0.1; printf result\noutput:\n  to: [panel]\n", 3, []),
            ("error panel", "command: sleep 0.1; exit 3\n", 3, []),
            ("cancelled", "command: sleep 30\n", 3, []),
        ]
        for ending in endings {
            let toasts = RecordingPresenter()
            let (model, flow) = try makeModel(ending.body, presenter: toasts)
            model.binding(\.microApps.keepToastsFor).wrappedValue = ending.keep
            flow.onToast?("Broken", .error, nil)
            model.restoreLayout(named: "missing")
            let before = toasts.entries.map(\.message)
            XCTAssertEqual(toasts.entries.map(\.kind), [.error, .warning], ending.name)
            flow.start(id: "demo")
            XCTAssertEqual(toasts.current, running, ending.name)
            if ending.name == "cancelled" { flow.close() }
            try await waitUntil { !self.isWorking(flow) }
            XCTAssertEqual(toasts.entries.map(\.message), before + ending.final, ending.name)
            XCTAssertEqual(toasts.entries.prefix(2).map(\.kind), [.error, .warning], ending.name)
            XCTAssertEqual(toasts.entries.prefix(2).map(\.duration), [6, 6], ending.name)
        }
    }

    func testALongRunEndsLikeAShortOneAndOnlyNotifySendsABanner() async throws {
        let notifyStep = "steps:\n  - command: sleep %\n  - notify: Long job is done\n    title: Demo\n"
        let cases: [(body: String, final: RecordingPresenter.Toast?, banners: [String])] = [
            ("command: sleep %\n", done, []),
            ("command: sleep %; printf result" + toClipboard, copied(3), []),
            ("command: sleep %" + toClipboard,
             RecordingPresenter.Toast(message: MicroAppResultPlan.noOutputNote, indicator: nil, duration: 3, clickable: false), []),
            (notifyStep, done, ["Demo: Long job is done"]),
        ]
        var runs: [(name: String, toasts: RecordingPresenter, notifier: MicroAppStepsRunnerTests.Recorder, flow: MicroAppFlowController,
                    final: RecordingPresenter.Toast?, banners: [String])] = []
        // 3.2 s: past the limit after which a success used to end with a banner. All at once, so it is one wait.
        for seconds in ["0.1", "3.2"] {
            for item in cases {
                let toasts = RecordingPresenter()
                let notifier = MicroAppStepsRunnerTests.Recorder()
                let body = item.body.replacingOccurrences(of: "%", with: seconds)
                let (_, flow) = try makeModel(body, presenter: toasts, notifier: notifier)
                flow.start(id: "demo")
                runs.append((body, toasts, notifier, flow, item.final, item.banners))
            }
        }
        for run in runs {
            try await waitUntil { run.flow.session.state == .closed }
            XCTAssertEqual(run.toasts.shown, [running] + [run.final].compactMap { $0 }, run.name)
            XCTAssertEqual(run.notifier.all, run.banners, run.name)
        }
    }

    func testTheFinalToastWaitsForActivityAndThenStaysForTheSetting() async throws {
        for (body, message) in [("command: sleep 0.1\n", "demo"),
                                ("command: sleep 0.1; printf result" + toClipboard, MicroAppResultPlan.copiedNote)] {
            let toasts = RecordingPresenter()
            let (model, flow) = try makeModel(body, presenter: toasts)
            model.binding(\.microApps.keepToastsFor).wrappedValue = 10
            flow.start(id: "demo")
            try await waitUntil { flow.session.state == .closed }
            // Nobody at the Mac: it stays.
            toasts.wait(3600)
            XCTAssertEqual(toasts.current?.message, message)
            toasts.activity()
            toasts.wait(6)
            // More activity does not extend it.
            toasts.activity()
            toasts.wait(3)
            XCTAssertEqual(toasts.current?.message, message)
            toasts.wait(1)
            XCTAssertFalse(toasts.isVisible, message)
        }
    }

    func testACopyMadeByHandShowsOneOrdinaryToastWhateverTheSetting() async throws {
        for keep in [0, 10] {
            let toasts = RecordingPresenter()
            let (model, flow) = try makeModel("command: printf result\noutput:\n  to: [panel]\n", presenter: toasts)
            model.binding(\.microApps.keepToastsFor).wrappedValue = keep
            flow.start(id: "demo")
            try await waitUntil { !self.isWorking(flow) }
            XCTAssertEqual(toasts.shown, [running])
            XCTAssertNil(flow.pasteboard.string(forType: .string))
            flow.handle(.enter)
            XCTAssertEqual(flow.session.state, .closed)
            XCTAssertEqual(flow.pasteboard.string(forType: .string), "result")
            XCTAssertEqual(toasts.shown, [running, copied(3)])
            XCTAssertEqual(toasts.entries.map(\.message), [MicroAppResultPlan.copiedNote])
        }
    }

    func testTheSettingIsSavedToTheConfigFile() throws {
        let (model, flow) = try makeModel("command: 'true'\n", presenter: RecordingPresenter())
        XCTAssertEqual(flow.keepToastsFor, 3)
        model.binding(\.microApps.keepToastsFor).wrappedValue = 12
        XCTAssertEqual(flow.keepToastsFor, 12)
        XCTAssertEqual(try ConfigCodec.decode(Data(contentsOf: model.store.url)).microApps.keepToastsFor, 12)
    }

    func testResultToastShowsAfterTheFlowClearsTheCapsule() async throws {
        let toasts = RecordingPresenter()
        let (_, flow) = try makeModel("steps:\n  - command: sleep 0.1; printf result\noutput:\n  to: [clipboard]\n", presenter: toasts)
        flow.start(id: "demo")
        try await waitUntil { toasts.current == running }
        try await waitUntil { flow.session.state == .closed }
        XCTAssertEqual(toasts.shown, [running, copied(3)])
        XCTAssertEqual(toasts.current, copied(3))
        XCTAssertEqual(flow.pasteboard.string(forType: .string), "result")
    }

    func testKeepToastsForSetsHowLongTheFinalToastsStay() async throws {
        for (body, message, indicator) in [("command: sleep 0.1\n", "demo", ToastIndicator?.some(.success)),
                                           ("command: sleep 0.1; printf result\noutput:\n  to: [clipboard]\n", MicroAppResultPlan.copiedNote, nil)] {
            let toasts = RecordingPresenter()
            let (model, flow) = try makeModel(body, presenter: toasts)
            model.binding(\.microApps.keepToastsFor).wrappedValue = 10
            flow.start(id: "demo")
            try await waitUntil { flow.session.state == .closed }
            let final = RecordingPresenter.Toast(message: message, indicator: indicator, duration: 10, clickable: false)
            XCTAssertEqual(toasts.shown, [running, final])

            // At 0 the spinner goes away and nothing follows.
            model.binding(\.microApps.keepToastsFor).wrappedValue = 0
            flow.start(id: "demo")
            try await waitUntil { flow.session.state == .closed }
            XCTAssertEqual(toasts.shown, [running, final, running])
            XCTAssertFalse(toasts.isVisible)
            // Other toasts keep their own time.
            model.restoreLayout(named: "missing")
            XCTAssertEqual(toasts.current, notFound)
        }
    }

    func testAWarningOutlivesARunThatEndsWithNoFinalToast() async throws {
        let toasts = RecordingPresenter()
        let (model, flow) = try makeModel("command: sleep 0.1\n", presenter: toasts)
        model.binding(\.microApps.keepToastsFor).wrappedValue = 0
        model.restoreLayout(named: "missing")
        flow.start(id: "demo")
        try await waitUntil { toasts.current == running }
        try await waitUntil { flow.session.state == .closed }
        XCTAssertEqual(toasts.entries.map(\.message), [Self.missingLayout])
        XCTAssertEqual(toasts.current, notFound)
    }

    func testToastModeOpensRunningOnlyOnAClick() async throws {
        let toasts = RecordingPresenter()
        let (model, flow) = try makeModel("command: printf 'one\\n'; sleep 30\noutput:\n  to: [panel]\n", presenter: toasts)
        // The config's Running delay is 0: a panel run would show its Running panel at once.
        XCTAssertEqual(model.config.microApps.runningPanelDelay, 0)
        flow.start(id: "demo")
        try await waitUntil { flow.session.progress?.liveOutput?.contains("one") == true }
        XCTAssertTrue(isWorking(flow))
        XCTAssertFalse(flow.workingCardShown)
        XCTAssertFalse(flow.flowPanel?.isVisible == true)
        XCTAssertEqual(toasts.current, running)

        toasts.click()
        XCTAssertTrue(flow.workingCardShown)
        XCTAssertTrue(isWorking(flow))
        XCTAssertEqual(flow.session.progress?.liveOutput?.contains("one"), true)
        XCTAssertFalse(toasts.isVisible)
        XCTAssertEqual(toasts.shown, [running])
        // With the capsule gone, notifications show again.
        model.restoreLayout(named: "missing")
        XCTAssertEqual(toasts.current, notFound)

        flow.handle(.escape)
        XCTAssertEqual(flow.session.state, .closed)
        // Closing the run never hides an ordinary toast.
        XCTAssertEqual(toasts.current, notFound)
    }

    /// The production presenter, BobukKit's `ToastController`, placed off every display: the capsule
    /// is a non-key, non-main HUD that takes the click.
    func testToastModeUsesTheNonKeyHUD() async throws {
        var environment = ToastEnvironment.live
        // The stack stands at -30 000 pt, outside every display: ordered in, so the click reaches it.
        environment.screenArea = { CGRect(x: -30_000, y: -30_000, width: 1440, height: 900) }
        let toast = ToastController(palette: .bobukAmber, theme: nil, mark: nil, environment: environment)
        addTeardownBlock { @MainActor in toast.hide() }
        let (_, flow) = try makeModel("command: sleep 30\n", presenter: toast)
        flow.start(id: "demo")
        try await waitUntil { toast.isVisible }
        let panel = try XCTUnwrap(toast.windows.first)
        XCTAssertEqual(panel.kind, .hud)
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertFalse(flow.workingCardShown)

        let center = CGPoint(x: panel.frame.width / 2, y: panel.frame.height / 2)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: center, modifierFlags: [], timestamp: 0,
                                                         windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
                                                         clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            panel.sendEvent(event)
        }
        XCTAssertFalse(toast.isVisible)
        XCTAssertTrue(flow.workingCardShown)
        XCTAssertTrue(isWorking(flow))
        flow.handle(.escape)
        XCTAssertEqual(flow.session.state, .closed)
    }
}
