@testable import TingRuntime
import AppKit
import XCTest
import TingCore
@testable import Ting

@MainActor
final class MicroAppInteractionFlowTests: XCTestCase {
    /// The banners a run asked for.
    private typealias Notifier = MicroAppStepsRunnerTests.Recorder

    private func flow(_ steps: String, runningPanelDelay: Duration = .zero, header: String = "",
                      output: String = "\noutput:\n  to: [panel, clipboard]\n",
                      keyboard: FakeKeyboard? = nil, notifier: Notifier? = nil,
                      configure: (MicroAppFlowController) -> Void = { _ in }) throws -> MicroAppFlowController {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ting-interaction-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let catalog = MicroAppCatalog.load([("dialog.yaml", "format: ting.microapp/2\n" + header + "description: Dialog.\ninput: none\nsteps:\n" + steps + output)])
        let entry = try XCTUnwrap(catalog.entries.first)
        XCTAssertEqual(entry.issues, [])
        let approvals = MicroAppApprovalStore(url: directory.appendingPathComponent("approvals.json"))
        try approvals.approve(id: "dialog", hash: entry.contentHash)
        let pasteboard = NSPasteboard(name: .init("io.bobuk.ting.tests." + UUID().uuidString))
        addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
        pasteboard.setString("unchanged", forType: .string)
        var runner = MicroAppRunner()
        runner.path = { "/usr/bin:/bin" }
        runner.environment = [:]
        // Never the system sender: a test that expects banners passes its recorder.
        runner.notify = { title, message in notifier?.add("\(title): \(message)") }
        let flow = MicroAppFlowController(approvals: approvals,
            values: MicroAppValueStore(url: directory.appendingPathComponent("values.json")),
            runner: runner, pasteboard: pasteboard, presentsWindow: false, keyboard: keyboard, frontmost: { nil })
        addTeardownBlock { @MainActor in flow.close() }
        flow.runningPanelDelay = runningPanelDelay
        flow.setCatalog(catalog)
        configure(flow)
        flow.start(id: "dialog")
        return flow
    }

    /// Polls end as soon as the condition holds: the limit only bounds a failure on a busy machine.
    private static let patience: TimeInterval = 20

    private func waitForQuestion(_ flow: MicroAppFlowController) async throws -> MicroAppInteractionModel {
        let end = Date().addingTimeInterval(Self.patience)
        while Date() < end {
            if case .interaction = flow.session.state, let model = flow.session.interaction { return model }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw XCTUnwrapFailure()
    }

    private struct XCTUnwrapFailure: Error {}

    func testAskThenChooseThenResultWithoutShowingAWindow() async throws {
        let flow = try flow("""
          - ask: Topic
            id: topic
          - text: |
              One
              Two
          - choose: Pick ${steps.topic}
          - text: ${steps.topic}|${input}
        """)
        let ask = try await waitForQuestion(flow)
        flow.handle(.enter)
        XCTAssertNotNil(ask.error)
        XCTAssertNotNil(flow.session.interaction)
        ask.text = "hello"
        flow.handle(.enter)
        let choose = try await waitForQuestion(flow)
        XCTAssertEqual(choose.request.prompt, "Pick hello")
        XCTAssertTrue(flow.flowPanel?.choosing == true)
        flow.handle(.down)
        flow.handle(.enter)
        try await waitUntil { !self.isWorking(flow) }
        guard case .result(let content) = flow.session.state else { return XCTFail("no result") }
        XCTAssertEqual(content.text, "hello|Two")
        XCTAssertNil(flow.session.interaction)
        XCTAssertFalse(try XCTUnwrap(flow.flowPanel).isVisible)
    }

    func testQuickStepsGoStraightToTheQuestionWithoutTheWorkingCard() async throws {
        let flow = try flow("  - text: |\n      One\n      Two\n  - choose: Pick\n  - text: done\n", runningPanelDelay: .milliseconds(100))
        guard case .working = flow.session.state else { return XCTFail("not working") }
        XCTAssertFalse(flow.workingCardShown)
        _ = try await waitForQuestion(flow)
        try await Task.sleep(for: flow.runningPanelDelay + .milliseconds(100))
        XCTAssertFalse(flow.workingCardShown)
        guard case .interaction = flow.session.state else { return XCTFail("the question is gone") }
        flow.handle(.enter)
        XCTAssertFalse(flow.workingCardShown)
    }

    func testZeroDelayShowsTheWorkingCardAtOnce() async throws {
        let flow = try flow("  - command: sleep 1\n")
        guard case .working = flow.session.state else { return XCTFail("not working") }
        XCTAssertTrue(flow.workingCardShown)
    }

    func testSlowStepShowsTheWorkingCardAfterTheGraceTime() async throws {
        let flow = try flow("  - command: sleep 1\n", runningPanelDelay: .milliseconds(100))
        XCTAssertFalse(flow.workingCardShown)
        try await Task.sleep(for: flow.runningPanelDelay + .milliseconds(200))
        guard case .working = flow.session.state else { return XCTFail("not working") }
        XCTAssertTrue(flow.workingCardShown)
        flow.close()
        XCTAssertFalse(flow.workingCardShown)
    }

    func testFocusLossAtZeroClosesTheQuestionAndKeepsNothing() async throws {
        let flow = try flow("  - ask: Topic\n  - text: ${input}\n")
        XCTAssertEqual(flow.keepPanelsFor, .zero)
        let ask = try await waitForQuestion(flow)
        ask.text = "half"
        flow.dismiss(.resignedKey)
        XCTAssertEqual(flow.session.state, .closed)
        XCTAssertNil(flow.session.interaction)
        XCTAssertFalse(flow.isRetained)
        XCTAssertFalse(flow.restore())
        // The same hotkey starts the micro-app again with a fresh question.
        flow.toggle(id: "dialog")
        let again = try await waitForQuestion(flow)
        XCTAssertEqual(again.text, "")
    }

    func testFocusLossWithKeepPanelsHidesTheQuestionAndTheHotkeyBringsItBack() async throws {
        let flow = try flow("  - ask: Topic\n  - text: ${input}\n") { $0.keepPanelsFor = .seconds(30) }
        let ask = try await waitForQuestion(flow)
        ask.text = "kept"
        flow.dismiss(.resignedKey)
        XCTAssertTrue(flow.isRetained)
        flow.toggle(id: "dialog")
        XCTAssertFalse(flow.isRetained)
        XCTAssertTrue(flow.session.interaction === ask)
        flow.handle(.enter)
        try await waitUntil { !self.isWorking(flow) }
        guard case .result(let content) = flow.session.state else { return XCTFail("no result") }
        XCTAssertEqual(content.text, "kept")
    }

    private let copyList = #"  - text: '[{"title": "Docs", "value": "open", "copy": "https://example.com"}, {"title": "Plain", "value": "plain"}]'"#

    func testRunningToastShowsAToastAndNoWorkingCard() async throws {
        var statuses: [MicroAppStatus?] = []
        let flow = try flow("  - command: sleep 0.2\n", header: "running_panel: toast\n", output: "\n") {
            $0.onStatus = { statuses.append($0) }
        }
        guard case .working = flow.session.state else { return XCTFail("not working") }
        XCTAssertFalse(flow.workingCardShown)
        XCTAssertEqual(statuses, [.running("dialog")])
        try await waitUntil { !self.isWorking(flow) }
        guard case .closed = flow.session.state else { return XCTFail("not closed") }
        XCTAssertEqual(statuses, [.running("dialog"), .done("dialog")])
    }

    func testClickOnTheRunningToastShowsTheWorkingCard() async throws {
        var statuses: [MicroAppStatus?] = []
        let flow = try flow("  - command: sleep 0.2\n", header: "running_panel: toast\n", output: "\n") {
            $0.onStatus = { statuses.append($0) }
        }
        XCTAssertTrue(flow.statusShown)
        flow.openStatus()
        XCTAssertTrue(flow.workingCardShown)
        XCTAssertFalse(flow.statusShown)
        XCTAssertEqual(statuses, [.running("dialog"), nil])
        flow.handle(.escape)
        guard case .closed = flow.session.state else { return XCTFail("not closed") }
    }

    /// A `running_panel: toast` flow that logs its capsule and toasts in order.
    private func toastFlow(_ steps: String, output: String = "\n") throws -> (MicroAppFlowController, () -> [String]) {
        var events: [String] = []
        let flow = try flow(steps, runningPanelDelay: .seconds(60), header: "running_panel: toast\n", output: output) {
            $0.onStatus = { status in
                switch status {
                case .running(let name): events.append("running \(name)")
                case .done(let name): events.append("done \(name)")
                case nil: events.append("hide")
                }
            }
            $0.onToast = { message, _, _ in events.append("toast \(message)") }
        }
        return (flow, { events })
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(Self.patience)
        while !condition(), Date() < end { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "timed out")
    }

    private func isWorking(_ flow: MicroAppFlowController) -> Bool {
        if case .working = flow.session.state { true } else { false }
    }

    func testClickOnTheRunningToastShowsTheLiveOutputAndEscStopsTheRun() async throws {
        let (flow, events) = try toastFlow("  - command: printf 'one\\n'; sleep 30\n", output: "\noutput:\n  to: [panel]\n")
        // The output arrives while only the capsule is on screen.
        try await waitUntil { flow.session.progress?.liveOutput?.contains("one") == true }
        XCTAssertTrue(flow.statusShown)
        XCTAssertFalse(flow.workingCardShown)
        XCTAssertFalse(flow.flowPanel?.isVisible == true)
        flow.openStatus()
        XCTAssertTrue(flow.workingCardShown)
        guard case .working = flow.session.state else { return XCTFail("not working") }
        XCTAssertEqual(flow.session.progress?.liveOutput?.contains("one"), true)
        XCTAssertEqual(events(), ["running dialog", "hide"])
        // A second click (a stale capsule) does nothing.
        flow.openStatus()
        XCTAssertEqual(events(), ["running dialog", "hide"])
        flow.handle(.escape)
        XCTAssertEqual(flow.session.state, .closed)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(flow.session.state, .closed)
        XCTAssertEqual(events(), ["running dialog", "hide"])
    }

    func testRunningToastGivesWayToAQuestionAndComesBackAfterTheAnswer() async throws {
        let (flow, events) = try toastFlow("  - command: sleep 0.1\n  - ask: Topic\n  - command: sleep 0.2\n")
        XCTAssertEqual(events(), ["running dialog"])
        let ask = try await waitForQuestion(flow)
        XCTAssertEqual(events(), ["running dialog", "hide"])
        XCTAssertFalse(flow.statusShown)
        ask.text = "hello"
        flow.handle(.enter)
        // The answer brings the capsule back, not the Running panel.
        XCTAssertEqual(events(), ["running dialog", "hide", "running dialog"])
        XCTAssertFalse(flow.workingCardShown)
        try await waitUntil { flow.session.state == .closed }
        XCTAssertEqual(events(), ["running dialog", "hide", "running dialog", "done dialog"])
    }

    func testRunningToastGivesWayToTheErrorPanel() async throws {
        let (flow, events) = try toastFlow("  - command: echo broken >&2; exit 3\n")
        try await waitUntil { !self.isWorking(flow) }
        guard case .result(let content) = flow.session.state else { return XCTFail("no error panel") }
        XCTAssertTrue(content.isError)
        XCTAssertEqual(events(), ["running dialog", "hide"])
        XCTAssertFalse(flow.statusShown)
    }

    func testRunningToastGivesWayToTheResultPanel() async throws {
        let (flow, events) = try toastFlow("  - text: result\n", output: "\noutput:\n  to: [panel]\n")
        try await waitUntil { !self.isWorking(flow) }
        guard case .result(let content) = flow.session.state else { return XCTFail("no result panel") }
        XCTAssertEqual(content.text, "result")
        XCTAssertEqual(events(), ["running dialog", "hide"])
    }

    func testRunningToastIsHiddenBeforeTheResultToast() async throws {
        let (flow, events) = try toastFlow("  - text: result\n", output: "\noutput:\n  to: [clipboard]\n")
        try await waitUntil { flow.session.state == .closed }
        XCTAssertEqual(events(), ["running dialog", "hide", "toast Copied"])
        XCTAssertEqual(flow.pasteboard.string(forType: .string), "result")
    }

    func testCopyChoiceCopiesTheOptionTextAndStopsTheRun() async throws {
        let flow = try flow(copyList + "\n  - choose: Pick\n  - text: should not run\n")
        var toasts: [String] = []
        flow.onToast = { message, kind, _ in toasts.append("\(message) \(kind)") }
        _ = try await waitForQuestion(flow)
        flow.handle(.commandEnter)
        XCTAssertEqual(flow.pasteboard.string(forType: .string), "https://example.com")
        XCTAssertEqual(flow.session.state, .closed)
        XCTAssertNil(flow.session.interaction)
        XCTAssertEqual(toasts, ["Copied confirmation"])
    }

    func testCommandReturnContinuesWhenTheOptionHasNoCopyText() async throws {
        let flow = try flow(copyList + "\n  - choose: Pick\n")
        _ = try await waitForQuestion(flow)
        flow.handle(.down)
        flow.handle(.commandEnter)
        try await waitUntil { !self.isWorking(flow) }
        guard case .result(let content) = flow.session.state else { return XCTFail("no result") }
        XCTAssertEqual(content.text, "plain")
        XCTAssertEqual(flow.pasteboard.string(forType: .string), "plain")
    }

    private let fruit = #"  - text: '[{"title": "Apple", "value": "a", "copy": "A"}, {"title": "Banana", "value": "b"}, {"title": "Cherry", "value": "c", "copy": "C"}]'"#
        + "\n  - choose: Pick\n    multiple: true\n"

    func testMarksStayWhileTheFilterChangesAndGoOnTogether() async throws {
        let flow = try flow(fruit)
        let model = try await waitForQuestion(flow)
        model.query = "cherry"
        flow.handle(.mark)
        model.query = "ban"
        XCTAssertEqual(model.marked, [2])
        flow.handle(.mark)
        model.query = ""
        XCTAssertEqual(model.selectedID, 0)
        XCTAssertEqual(model.marked, [1, 2])
        flow.handle(.enter)
        try await waitUntil { !self.isWorking(flow) }
        guard case .result(let content) = flow.session.state else { return XCTFail("no result") }
        // The order of the list, not of the marking; the selected but unmarked option is not in it.
        XCTAssertEqual(content.text, #"["b","c"]"#)
    }

    func testMarkTogglesAndMovesOnAndNoMarkMeansTheSelectedOption() async throws {
        let flow = try flow(fruit)
        let model = try await waitForQuestion(flow)
        flow.handle(.mark)
        XCTAssertEqual(model.marked, [0])
        XCTAssertEqual(model.selectedID, 1)
        flow.handle(.up)
        flow.handle(.mark)
        XCTAssertEqual(model.marked, [])
        flow.handle(.enter)
        try await waitUntil { !self.isWorking(flow) }
        guard case .result(let content) = flow.session.state else { return XCTFail("no result") }
        XCTAssertEqual(content.text, #"["b"]"#)
    }

    func testCopyTakesEveryMarkedOption() async throws {
        let flow = try flow(fruit)
        let model = try await waitForQuestion(flow)
        XCTAssertEqual(model.copyText, "A")
        for _ in 0..<3 { flow.handle(.mark) }
        flow.handle(.commandEnter)
        XCTAssertEqual(flow.pasteboard.string(forType: .string), "A\nC")
        XCTAssertEqual(flow.session.state, .closed)
    }

    func testSortColumnsOrderTheListAndASecondPressTurnsItAround() async throws {
        let list = """
          - text: |
              [{"title": "Beta", "value": "b", "sort": {"Name": "Beta", "Size": 1}},
               {"title": "Alphabet", "value": "l", "sort": {"Name": "Alphabet", "Size": 3}},
               {"title": "Bet", "value": "t", "sort": {"Name": "Bet", "Size": 2}}]
          - choose: Pick
            sort: [Name, Empty, Size]

        """
        let flow = try flow(list)
        let model = try await waitForQuestion(flow)
        func shown() -> String { model.filteredChoices.map(\.value).joined() }
        XCTAssertEqual(model.sortColumns, ["Name", "Size"])
        XCTAssertEqual(shown(), "ltb")
        flow.handle(.sort(1))
        XCTAssertEqual(shown(), "ltb")
        XCTAssertEqual(model.sort, .init(column: "Size", ascending: false))
        flow.handle(.sort(1))
        XCTAssertEqual(shown(), "btl")
        XCTAssertEqual(model.selectedChoice?.value, "b")
        flow.handle(.sort(5))
        XCTAssertEqual(shown(), "btl")
        // Typing keeps the order, and ↩ takes the best match.
        flow.handle(.sort(0))
        model.query = "bet"
        XCTAssertEqual(shown(), "ltb")
        XCTAssertNotEqual(model.selectedChoice?.value, "l")
        flow.close()
    }

    func testAPlainListHasNoMarks() async throws {
        let flow = try flow(copyList + "\n  - choose: Pick\n")
        let model = try await waitForQuestion(flow)
        flow.handle(.mark)
        XCTAssertEqual(model.marked, [])
        XCTAssertEqual(model.selectedID, 0)
    }

    func testEscapeCancelsAndDoesNotLeakAnOldAnswerIntoNewRun() async throws {
        let flow = try flow("  - ask: Answer\n  - text: should not run\n")
        _ = try await waitForQuestion(flow)
        flow.handle(.escape)
        XCTAssertEqual(flow.session.state, .closed)
        XCTAssertNil(flow.session.interaction)
        flow.start(id: "dialog")
        let next = try await waitForQuestion(flow)
        XCTAssertEqual(next.text, "")
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(flow.session.interaction === next)
        flow.close()
    }

    func testMultilineDefaultsAndChoiceFiltering() async throws {
        let flow = try flow("  - ask: Notes\n    multiline: true\n    default: Initial\n    required: false\n")
        let model = try await waitForQuestion(flow)
        XCTAssertEqual(model.text, "Initial")
        XCTAssertTrue(flow.flowPanel?.multilineInput == true)
        model.text = "line one\nline two"
        flow.handle(.commandEnter)
        let choices = MicroAppInteractionModel(.choose(prompt: "Pick", choices: [
            .init(id: 0, title: "Report", subtitle: "PDF", value: "path"),
            .init(id: 1, title: "Question", value: "q")]))
        XCTAssertEqual(choices.filteredChoices.map(\.value), ["path", "q"])
        choices.query = "pdf"
        XCTAssertEqual(choices.filteredChoices.map(\.value), ["path"])
        choices.query = "missing"
        XCTAssertNil(choices.selectedID)
        XCTAssertNil(choices.answer())
        choices.query = ""
        XCTAssertEqual(choices.filteredChoices.map(\.value), ["path", "q"])
        choices.move(1)
        XCTAssertEqual(choices.answer(), "q")
    }

    // MARK: Completion

    /// A flow that logs its capsule and toasts (with their kind, and their seconds when a setting gives them) in order.
    private func completionFlow(_ steps: String, header: String = "", output: String, keepToastsFor: TimeInterval = 3,
                                keyboard: FakeKeyboard? = nil, notifier: Notifier? = nil) throws -> (flow: MicroAppFlowController, events: () -> [String]) {
        var events: [String] = []
        let flow = try flow(steps, runningPanelDelay: .seconds(60), header: header, output: output, keyboard: keyboard, notifier: notifier) {
            $0.keepToastsFor = keepToastsFor
            $0.onStatus = { status in
                switch status {
                case .running(let name): events.append("running \(name)")
                case .done(let name): events.append("done \(name)")
                case nil: events.append("hide")
                }
            }
            $0.onToast = { message, kind, seconds in
                events.append("toast \(message) \(kind)" + (seconds.map { " \(Int($0)) s" } ?? ""))
            }
        }
        return (flow, { events })
    }

    private let toastMode = "running_panel: toast\n"
    private let toClipboard = "\noutput:\n  to: [clipboard]\n"

    /// Longer than the 3 s after which a success used to end with a banner. Real time: no clock is left to move.
    private static let longRun = "3.2"

    func testAShortAndALongSuccessEndWithTheSameConfirmationAndNoBanner() async throws {
        let notifier = Notifier()
        typealias Run = (name: String, expected: [String], clipboard: String, flow: MicroAppFlowController, events: () -> [String])
        var runs: [Run] = []
        // All at once, so the long ones cost one wait.
        for seconds in ["0.1", Self.longRun] {
            for header in ["", toastMode] {
                let capsule = header.isEmpty ? [] : ["running dialog", "hide"]
                let copied = try completionFlow("  - command: sleep \(seconds); printf result\n", header: header, output: toClipboard, notifier: notifier)
                runs.append(("copied \(seconds) \(header)", capsule + ["toast Copied confirmation 3 s"], "result", copied.flow, copied.events))
                let empty = try completionFlow("  - command: sleep \(seconds)\n", header: header, output: toClipboard, notifier: notifier)
                runs.append(("empty \(seconds) \(header)", capsule + ["toast No output confirmation 3 s"], "unchanged", empty.flow, empty.events))
            }
            let check = try completionFlow("  - command: sleep \(seconds)\n", header: toastMode, output: "\n", notifier: notifier)
            runs.append(("check \(seconds)", ["running dialog", "done dialog"], "unchanged", check.flow, check.events))
            // The default panel with no `output` ends silently.
            let silent = try completionFlow("  - command: sleep \(seconds)\n", output: "\n", notifier: notifier)
            runs.append(("silent \(seconds)", [], "unchanged", silent.flow, silent.events))
        }
        for run in runs {
            try await waitUntil { run.flow.session.state == .closed }
            XCTAssertEqual(run.events(), run.expected, run.name)
            XCTAssertEqual(run.flow.pasteboard.string(forType: .string), run.clipboard, run.name)
        }
        XCTAssertEqual(notifier.all, [])
    }

    func testOneNotifyStepSendsExactlyOneBannerInAShortAndALongRun() async throws {
        for (seconds, notifier) in [("0.1", Notifier()), (Self.longRun, Notifier())] {
            let run = try completionFlow("  - command: sleep \(seconds)\n  - notify: Long job is done\n    title: Demo\n",
                                         header: toastMode, output: "\n", notifier: notifier)
            try await waitUntil { run.flow.session.state == .closed }
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(notifier.all, ["Demo: Long job is done"], seconds)
            XCTAssertEqual(run.events(), ["running dialog", "done dialog"], seconds)
        }
    }

    func testKeepToastsForAtZeroEndsASuccessSilently() async throws {
        let notifier = Notifier()
        let copied = try completionFlow("  - command: printf result\n", header: toastMode, output: toClipboard, keepToastsFor: 0,
                                        notifier: notifier)
        try await waitUntil { copied.flow.session.state == .closed }
        XCTAssertEqual(copied.events(), ["running dialog", "hide"])
        XCTAssertEqual(copied.flow.pasteboard.string(forType: .string), "result")

        for output in ["\n", toClipboard] {
            let empty = try completionFlow("  - command: sleep 0.1\n", header: toastMode, output: output, keepToastsFor: 0)
            try await waitUntil { empty.flow.session.state == .closed }
            XCTAssertEqual(empty.events(), ["running dialog", "hide"])
        }
        XCTAssertEqual(notifier.all, [])
    }

    func testZeroKeepsTheCopiedToastOfACopyMadeByHand() async throws {
        // Return in a result panel.
        let result = try completionFlow("  - text: result\n", output: "\noutput:\n  to: [panel]\n", keepToastsFor: 0)
        try await waitUntil { !self.isWorking(result.flow) }
        guard case .result = result.flow.session.state else { return XCTFail("no result panel") }
        XCTAssertEqual(result.events(), [])
        XCTAssertEqual(result.flow.pasteboard.string(forType: .string), "unchanged")
        result.flow.handle(.enter)
        XCTAssertEqual(result.flow.session.state, .closed)
        XCTAssertEqual(result.flow.pasteboard.string(forType: .string), "result")

        // Command-Return on an option with `copy`.
        let choice = try completionFlow(copyList + "\n  - choose: Pick\n", output: "\n", keepToastsFor: 0)
        _ = try await waitForQuestion(choice.flow)
        choice.flow.handle(.commandEnter)
        XCTAssertEqual(choice.flow.pasteboard.string(forType: .string), "https://example.com")

        try await Task.sleep(for: .milliseconds(50))
        // An ordinary toast: the kind's own time, not the setting's.
        XCTAssertEqual(result.events(), ["toast Copied confirmation"])
        XCTAssertEqual(choice.events(), ["toast Copied confirmation"])
    }

    func testAResultPanelShowsNoToastInEitherRunningMode() async throws {
        for (header, capsule) in [("", []), (toastMode, ["running dialog", "hide"])] {
            let run = try completionFlow("  - command: sleep 0.1; printf result\n", header: header, output: "\noutput:\n  to: [panel, clipboard]\n")
            try await waitUntil { !self.isWorking(run.flow) }
            guard case .result(let content) = run.flow.session.state else { return XCTFail("no result panel") }
            XCTAssertFalse(content.isError)
            XCTAssertEqual(run.events(), capsule)
            XCTAssertEqual(run.flow.pasteboard.string(forType: .string), "result")
            // Esc copies nothing and confirms nothing.
            run.flow.handle(.escape)
            XCTAssertEqual(run.events(), capsule)
        }
    }

    func testCancellationConfirmsNothing() async throws {
        for header in ["", toastMode] {
            let run = try completionFlow("  - command: sleep 30; printf late\n", header: header, output: toClipboard)
            run.flow.handle(.escape)
            XCTAssertEqual(run.flow.session.state, .closed)
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(run.events().filter { $0.hasPrefix("toast") || $0.hasPrefix("done") }, [], header)
            XCTAssertEqual(run.flow.pasteboard.string(forType: .string), "unchanged")
        }
    }

    func testNotPastedStaysALongToastAndKeepsTheResultOnTheClipboard() async throws {
        let keyboard = FakeKeyboard()
        keyboard.error = MicroAppInputError.accessibility
        // A warning shows also with the final toasts off.
        let run = try completionFlow("  - command: sleep 0.1; printf result\n", output: "\noutput:\n  to: [app]\n",
                                     keepToastsFor: 0, keyboard: keyboard)
        try await waitUntil { !run.events().isEmpty }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(run.events(), ["toast \(MicroAppFlowController.notPastedNote) warning"])
        XCTAssertEqual(ToastKind.warning.defaultDuration, 6)
        XCTAssertEqual(run.flow.pasteboard.string(forType: .string), "result")
    }

    func testPastedAndCopiedConfirmsOnce() async throws {
        let keyboard = FakeKeyboard()
        let run = try completionFlow("  - command: sleep 0.1; printf result\n", output: "\noutput:\n  to: [app, clipboard]\n",
                                     keyboard: keyboard)
        try await waitUntil { !run.events().isEmpty }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(run.events(), ["toast Copied confirmation 3 s"])
        XCTAssertEqual(keyboard.sent.count, 1)
        XCTAssertEqual(run.flow.pasteboard.string(forType: .string), "result")
    }

    func testAFailureKeepsItsErrorPanelWithTheFinalToastsOff() async throws {
        let run = try completionFlow("  - command: echo broken >&2; exit 3\n", header: toastMode, output: toClipboard, keepToastsFor: 0)
        try await waitUntil { !self.isWorking(run.flow) }
        guard case .result(let content) = run.flow.session.state else { return XCTFail("no error panel") }
        XCTAssertTrue(content.isError)
        XCTAssertEqual(run.events(), ["running dialog", "hide"])
    }
}
