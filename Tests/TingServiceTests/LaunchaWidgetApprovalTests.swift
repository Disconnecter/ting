import AppKit
import BobukCore
import BobukTestSupport
import BobukUI
import SwiftUI
import TingCore
import TingRuntime
import TingWidga
import XCTest
@testable import Ting

/// Launcha's widget rows ask for one approval of every micro-app that showing a locked widget runs.
/// A temporary config, micro-apps, widgets and approvals file, a recording panel and toasts, and a
/// stand-in resident keep the tests off the screen and away from the person's data and hotkeys.
@MainActor final class LaunchaWidgetApprovalTests: XCTestCase {
    /// Records each review; `approve()` and `cancel()` stand in for the person.
    final class RecordingApprovals: WidgetApprovalPresenting {
        private(set) var reviews: [WidgetApprovalReview] = []
        private(set) var headers: [Bool] = []
        private var pending: (approve: () -> Void, cancel: () -> Void)?

        func present(_ review: WidgetApprovalReview, showHeader: Bool,
                     onApprove: @escaping () -> Void, onCancel: @escaping () -> Void) {
            reviews.append(review)
            headers.append(showHeader)
            pending = (onApprove, onCancel)
        }

        func approve() {
            let action = pending?.approve
            pending = nil
            action?()
        }

        func cancel() {
            let action = pending?.cancel
            pending = nil
            action?()
        }
    }

    final class RecordingToasts: ToastPresenting {
        private(set) var shown: [(message: String, kind: ToastKind)] = []
        var entries: [ToastEntry] { [] }
        var isVisible: Bool { false }

        @discardableResult
        func show(_ message: String, kind: ToastKind, indicator: ToastIndicator?, duration: TimeInterval?,
                  onClick: (@MainActor () -> Void)?) -> ToastStack.Admission {
            shown.append((message, kind))
            return .dropped
        }

        func hide() {}
    }

    @MainActor private struct Fixture {
        let temp: TemporaryDirectory
        let model: AppModel
        let flow: MicroAppFlowController
        let approvals: RecordingApprovals
        let toasts: RecordingToasts
        let approvalsURL: URL
        let micro: URL
        let widgets: URL

        func entry(_ id: String) throws -> MicroAppEntry {
            try XCTUnwrap(model.microApps.first { $0.app?.id == id }, "no micro-app \(id)")
        }

        func hash(_ id: String) throws -> String { try entry(id).contentHash }

        func grants() -> MicroAppApprovals {
            (try? Data(contentsOf: approvalsURL)).map(MicroAppApprovals.decode) ?? MicroAppApprovals()
        }

        /// What Launcha does for a widget row after its panel closed.
        func activate(_ id: String) throws {
            let toggle = try XCTUnwrap(model.launchaModel.onToggleWidget)
            toggle(id)
        }

        func visible(_ id: String) throws -> Bool {
            let layout = try XCTUnwrap(model.widgaCatalog?.layout)
            return WidgetLayout.Selection(layout.widgets, disabled: Set(model.config.widga.disabled),
                                          hidden: model.hiddenWidgetIDs).visible.contains(id)
        }

        func writeMicro(_ id: String, body: String? = nil) throws {
            let steps = body ?? "steps:\n  - text: \(id)\n"
            try Data("format: ting.microapp/2\nid: \(id)\ndescription: Example \(id)\ninput: none\n\(steps)".utf8)
                .write(to: micro.appendingPathComponent("\(id).yaml"))
        }

        func writeBlock(_ id: String, micro source: String?) throws {
            let yaml = if let source {
                "format: ting.widga.block/1\nid: \(id)\ndescription: Block \(id)\nsource:\n  micro: \(source)\n  interval: 5m\nview:\n  text: \"{value}\"\n"
            } else {
                "format: ting.widga.block/1\nid: \(id)\ndescription: Block \(id)\nsource:\n  system: clock\nview:\n  text: \"{time}\"\n"
            }
            try Data(yaml.utf8).write(to: widgets.appendingPathComponent("\(id).yaml"))
        }

        /// Reads the changed files now, as the folder watches would.
        func reload() async {
            model.reload()
            await model.widgaStore.pendingReload?.value
        }

        func remove() {
            flow.close()
            model.widgaStore.stopWatching()
            temp.remove()
        }
    }

    /// `bar` (Launcha) ─ `kid` (no Launcha entry) ─ `deep` (Launcha), `bar` ─ `off` (disabled) ─
    /// `offkid` (Launcha); `other` and `plain` are unrelated roots. Blocks: a→alpha, b→beta,
    /// clock→built-in, d→alpha again, e→gamma (approved), i→eta (approved in an older version),
    /// f→delta, g→epsilon, h→zeta.
    private func fixture(approvalsAt approvalsPath: String = "approvals.json",
                         items: String = "") async throws -> Fixture {
        _ = NSApplication.shared
        let temp = try TemporaryDirectory()
        let config = try temp.file("config.json")
        try Data(#"{"widga":{"enabled":true,"disabled":["off"]}\#(items)}"#.utf8).write(to: config)
        let approvalsURL = temp.url.appendingPathComponent(approvalsPath)
        let flow = MicroAppFlowController(approvals: MicroAppApprovalStore(url: approvalsURL),
                                          values: MicroAppValueStore(url: temp.url.appendingPathComponent("values.json")),
                                          presentsWindow: false, frontmost: { nil })
        let approvals = RecordingApprovals()
        let toasts = RecordingToasts()
        let model = AppModel(presentsWindows: false, store: ConfigStore(url: config),
                             hotkeys: HotkeyService(register: { _, _ in .active }),
                             toastPresenter: toasts, microAppFlow: flow, widgetApprovals: approvals)
        let fixture = Fixture(temp: temp, model: model, flow: flow, approvals: approvals, toasts: toasts,
                              approvalsURL: approvalsURL, micro: model.microStore.folderURL, widgets: model.widgaStore.folderURL)
        try FileManager.default.createDirectory(at: fixture.micro, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fixture.widgets, withIntermediateDirectories: true)
        for id in ["alpha", "beta", "gamma", "delta", "epsilon", "zeta", "eta"] { try fixture.writeMicro(id) }
        for (block, source) in [("a", "alpha"), ("b", "beta"), ("d", "alpha"), ("e", "gamma"), ("i", "eta"),
                                ("f", "delta"), ("g", "epsilon"), ("h", "zeta")] {
            try fixture.writeBlock(block, micro: source)
        }
        try fixture.writeBlock("clock", micro: nil)
        try Data("""
        format: ting.widga.layer/1
        widgets:
          - id: bar
            relativeTo: screen:top
            anchor: top
            content: [a]
            launcha: true
          - id: kid
            relativeTo: widget:bar:bottom
            anchor: top
            content: [b, clock]
          - id: deep
            relativeTo: widget:kid:bottom
            anchor: top
            content: [d, e, i]
            launcha: true
          - id: off
            relativeTo: widget:bar:right
            anchor: left
            content: [f]
          - id: offkid
            relativeTo: widget:off:bottom
            anchor: top
            content: [g]
            launcha: true
          - id: other
            relativeTo: screen:bottom
            anchor: bottom
            content: [h]
            launcha: true
          - id: plain
            relativeTo: screen:left
            anchor: left
            content: [clock]
            launcha: true
        """.utf8).write(to: fixture.widgets.appendingPathComponent("layout.yaml"))
        model.start()
        await fixture.reload()
        // gamma is approved as it is; eta only in an older version; one grant has nothing to do with widgets.
        if FileManager.default.fileExists(atPath: approvalsURL.deletingLastPathComponent().path) {
            try MicroAppApprovalFile.merge(at: approvalsURL, grants: ["gamma": fixture.hash("gamma"), "eta": "old", "unrelated": "keep"])
        }
        model.refreshMicroApprovals()
        XCTAssertEqual(model.widgaCatalog?.issues, [])
        XCTAssertEqual(model.widgaCatalog?.layout?.widgets.count, 7)
        return fixture
    }

    // MARK: The review list

    func testActivationListsUnapprovedSourcesOfTheWholeEnabledTreeOnce() async throws {
        let f = try await fixture()
        defer { f.remove() }
        f.model.toggleWidget("kid")
        XCTAssertEqual(f.model.hiddenWidgetIDs, ["kid"])
        try f.activate("bar")
        XCTAssertEqual(f.approvals.reviews.count, 1, "exactly one panel")
        let review = try XCTUnwrap(f.approvals.reviews.first)
        XCTAssertEqual(review.widgetID, "bar")
        // alpha once although two blocks name it; beta and eta from hidden descendants without
        // Launcha entries; not gamma (approved), delta and epsilon (disabled branch), zeta
        // (unrelated) or the built-in clock.
        XCTAssertEqual(review.sources.map(\.id), ["alpha", "beta", "eta"])
        XCTAssertEqual(review.sources.map(\.hash), [try f.hash("alpha"), try f.hash("beta"), try f.hash("eta")])
        XCTAssertEqual(f.model.hiddenWidgetIDs, ["kid"], "presenting changes no visibility")
        XCTAssertEqual(f.approvals.headers, [true])

        try f.activate("deep")
        XCTAssertEqual(f.approvals.reviews.last?.sources.map(\.id), ["alpha", "eta"])
        try f.activate("other")
        XCTAssertEqual(f.approvals.reviews.last?.sources.map(\.id), ["zeta"])
        XCTAssertEqual(f.approvals.reviews.count, 3)
        XCTAssertTrue(f.toasts.shown.isEmpty)
    }

    func testEachSourceShowsItsFileCodeAndTheSharedWarning() async throws {
        let f = try await fixture()
        defer { f.remove() }
        try f.activate("bar")
        let review = try XCTUnwrap(f.approvals.reviews.first)
        XCTAssertEqual(review.sources.map(\.file), ["alpha.yaml", "beta.yaml", "eta.yaml"])
        for source in review.sources {
            XCTAssertTrue(source.app.approvalText.contains("text: \(source.id)"), source.app.approvalText)
            XCTAssertEqual(source.warning, f.model.approvalWarning(forMicroAppID: source.id))
            XCTAssertEqual(source.warning, .widga)
            // Settings → Micro-apps → Review… decides the same warning for the same file.
            let settings = try XCTUnwrap(MicroAppAccess.review(of: source.entry, model: f.model))
            XCTAssertEqual(settings.warning, source.warning)
            XCTAssertEqual(settings.entry, source.entry)
        }
        XCTAssertEqual(review.sharedWarning, .widga)

        // The launch flow shows the same sentence for the same micro-app.
        f.flow.session.approvalWarning = .standard
        f.flow.start(id: "alpha")
        guard case .approval(let app, let file) = f.flow.session.state else {
            return XCTFail("expected the approval panel, found \(f.flow.session.state)")
        }
        XCTAssertEqual(app.id, "alpha")
        XCTAssertEqual(URL(fileURLWithPath: file).lastPathComponent, review.sources[0].file)
        XCTAssertEqual(f.flow.session.approvalWarning, review.sources[0].warning)

        // The panel lays out every source with the warning text; a PNG for a look when asked.
        let view = WidgetApprovalView(review: review, onApprove: {}, onCancel: {})
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: NSSize(width: WidgetApprovalView.width, height: hosting.fittingSize.height))
        hosting.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(hosting.fittingSize.height, 300)
        if let dir = ProcessInfo.processInfo.environment["BOBUKKIT_PREVIEW_DIR"] {
            let url = URL(fileURLWithPath: dir, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try await Task.sleep(for: .milliseconds(80))
            hosting.displayIfNeeded()
            let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                .write(to: url.appendingPathComponent("widget-approval.png"))
        }
    }

    // MARK: Confirmation

    func testConfirmationApprovesTheBatchForSettingsAndTheResident() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let helper = try f.temp.executable("resident", script: """
        printf '%s\\n' "$@" > "$0.args"
        exec /bin/cat > "$0.commands"
        """)
        let controller = WidgaController(model: f.model, helper: helper)
        defer { controller.shutdown() }
        let args = helper.appendingPathExtension("args")
        try await wait("the resident starts") { FileManager.default.fileExists(atPath: args.path) }
        let arguments = try String(contentsOf: args, encoding: .utf8).components(separatedBy: "\n")
        XCTAssertEqual(arguments[6], f.approvalsURL.path, "the resident reads the same approvals file")

        f.model.toggleWidget("bar")
        try f.activate("bar")
        let review = try XCTUnwrap(f.approvals.reviews.last)
        f.approvals.approve()

        let grants = f.grants()
        for id in ["alpha", "beta", "eta", "gamma"] {
            XCTAssertTrue(grants.isApproved(id: id, hash: try f.hash(id)), id)
            XCTAssertTrue(f.model.isMicroAppApproved(try f.entry(id)), "Settings sees \(id)")
        }
        XCTAssertTrue(grants.isApproved(id: "unrelated", hash: "keep"), "unrelated grants survive")
        XCTAssertEqual(f.model.microApprovals, grants)
        XCTAssertEqual(review.grants.count, 3)
        XCTAssertFalse(grants.isApproved(id: "zeta", hash: try f.hash("zeta")))
        XCTAssertTrue(f.toasts.shown.isEmpty, "\(f.toasts.shown)")

        // The resident is asked to read the approvals again.
        let commands = helper.appendingPathExtension("commands")
        try await wait("refreshApprovals reaches the resident") {
            let lines = (try? String(contentsOf: commands, encoding: .utf8)) ?? ""
            return lines.split(separator: "\n").contains { line in
                (try? JSONDecoder().decode(WidgetCommand.self, from: Data(line.utf8))) == .refreshApprovals
            }
        }

        // Approved: the row toggles as before, without a panel.
        try f.activate("bar")
        XCTAssertEqual(f.approvals.reviews.count, 1)
        XCTAssertEqual(f.model.hiddenWidgetIDs, ["bar"])

        // Revoking in Settings asks again, for that micro-app only.
        f.model.setMicroAppApproval(try f.entry("beta"), approved: false)
        XCTAssertFalse(f.grants().isApproved(id: "beta", hash: try f.hash("beta")))
        try f.activate("bar")
        XCTAssertEqual(f.approvals.reviews.count, 2)
        XCTAssertEqual(f.approvals.reviews.last?.sources.map(\.id), ["beta"])
        XCTAssertEqual(f.model.hiddenWidgetIDs, ["bar"])
    }

    func testApprovalShowsTheWidgetOnceAndKeepsOtherConstraints() async throws {
        let f = try await fixture()
        defer { f.remove() }
        // Hidden: shown without a second activation.
        f.model.toggleWidget("bar")
        XCTAssertFalse(try f.visible("bar"))
        try f.activate("bar")
        f.approvals.approve()
        XCTAssertTrue(f.model.hiddenWidgetIDs.isEmpty)
        XCTAssertTrue(try f.visible("bar"))

        // Already visible: an approval leaves it visible where a toggle would hide it.
        f.model.setMicroAppApproval(try f.entry("alpha"), approved: false)
        XCTAssertTrue(try f.visible("bar"))
        try f.activate("bar")
        XCTAssertEqual(f.approvals.reviews.count, 2)
        f.approvals.approve()
        XCTAssertTrue(try f.visible("bar"))
        XCTAssertTrue(f.model.hiddenWidgetIDs.isEmpty)

        // All widgets hidden: the widget's own switch turns on, the global one stays.
        f.model.setMicroAppApproval(try f.entry("zeta"), approved: false)
        f.model.toggleWidget(WidgaSettings.allWidgets)
        f.model.toggleWidget("other")
        try f.activate("other")
        f.approvals.approve()
        XCTAssertEqual(f.model.hiddenWidgetIDs, [WidgaSettings.allWidgets])
        XCTAssertFalse(try f.visible("other"))
        f.model.toggleWidget(WidgaSettings.allWidgets)

        // A hidden ancestor stays hidden.
        f.model.setMicroAppApproval(try f.entry("eta"), approved: false)
        f.model.toggleWidget("kid")
        f.model.toggleWidget("deep")
        try f.activate("deep")
        XCTAssertEqual(f.approvals.reviews.last?.sources.map(\.id), ["eta"])
        f.approvals.approve()
        XCTAssertEqual(f.model.hiddenWidgetIDs, ["kid"])
        XCTAssertFalse(try f.visible("deep"))
        XCTAssertTrue(f.toasts.shown.isEmpty, "\(f.toasts.shown)")

        // A disabled branch has nothing to approve and stays disabled.
        let before = try Data(contentsOf: f.approvalsURL)
        try f.activate("offkid")
        XCTAssertEqual(f.approvals.reviews.count, 4)
        XCTAssertEqual(f.toasts.shown.last?.message, "Widget offkid is disabled.")
        XCTAssertEqual(try Data(contentsOf: f.approvalsURL), before)
        XCTAssertFalse(try f.visible("offkid"))
    }

    // MARK: Nothing changes

    func testCancelAndDismissalChangeNothing() async throws {
        let f = try await fixture()
        defer { f.remove() }
        f.model.toggleWidget("bar")
        let before = try Data(contentsOf: f.approvalsURL)
        try f.activate("bar")
        f.approvals.cancel()
        XCTAssertEqual(try Data(contentsOf: f.approvalsURL), before)
        XCTAssertEqual(f.model.hiddenWidgetIDs, ["bar"])
        XCTAssertFalse(f.model.isMicroAppApproved(try f.entry("alpha")))
        XCTAssertTrue(f.toasts.shown.isEmpty)

        // The real panel: Esc, ⌘W, Cancel, a click elsewhere and a newer review cancel; only ⌘↩ approves.
        let panel = WidgetApprovalPanel(presentsWindow: false)
        let review = try XCTUnwrap(f.approvals.reviews.first)
        var outcomes: [String] = []
        for reason in [BobukPanel.DismissReason.escape, .commandW, .resignedKey, .programmatic] {
            panel.present(review, showHeader: true, onApprove: { outcomes.append("approve") },
                          onCancel: { outcomes.append("cancel \(reason)") })
            XCTAssertEqual(panel.review, review)
            panel.dismiss(reason)
            XCTAssertNil(panel.review)
        }
        panel.present(review, showHeader: true, onApprove: { outcomes.append("approve old") }, onCancel: { outcomes.append("replaced") })
        panel.present(review, showHeader: true, onApprove: { outcomes.append("approve") }, onCancel: { outcomes.append("cancel") })
        panel.approve()
        panel.dismiss(.escape)
        XCTAssertEqual(outcomes, ["cancel escape", "cancel commandW", "cancel resignedKey", "cancel programmatic",
                                  "replaced", "approve"])
    }

    func testStaleMembershipCodeOrLibrariesApproveNothing() async throws {
        let f = try await fixture()
        defer { f.remove() }
        f.model.toggleWidget("bar")
        let library = f.micro.appendingPathComponent("libs")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try Data("format: ting.microlib/1\ndescription: Shared\ninput: none\nsteps:\n  - text: shared\n".utf8)
            .write(to: library.appendingPathComponent("shared.yaml"))
        try f.writeMicro("alpha", body: "steps:\n  - call: shared\n")
        await f.reload()
        let original = try Data(contentsOf: f.approvalsURL)
        let approvalsBefore = f.model.microApprovals

        func expectNothingApproved(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(try? Data(contentsOf: f.approvalsURL), original, label, file: file, line: line)
            XCTAssertEqual(f.model.microApprovals, approvalsBefore, label, file: file, line: line)
            XCTAssertEqual(f.model.hiddenWidgetIDs, ["bar"], label, file: file, line: line)
            XCTAssertEqual(f.toasts.shown.last?.kind, .warning, label, file: file, line: line)
            XCTAssertEqual(f.toasts.shown.last?.message.contains("changed during the review"), true, label, file: file, line: line)
        }

        // The code of a listed micro-app changes while the panel is open.
        try f.activate("bar")
        XCTAssertTrue(try XCTUnwrap(f.approvals.reviews.last?.sources.first).app.approvalText.contains("text: shared"))
        try f.writeMicro("beta", body: "steps:\n  - text: changed\n")
        f.approvals.approve()
        expectNothingApproved("changed code")
        try f.writeMicro("beta")

        // A library of a listed micro-app changes.
        try f.activate("bar")
        try Data("format: ting.microlib/1\ndescription: Shared\ninput: none\nsteps:\n  - text: edited\n".utf8)
            .write(to: library.appendingPathComponent("shared.yaml"))
        f.approvals.approve()
        expectNothingApproved("changed library")
        await f.reload()

        // A block of the tree now names another micro-app.
        try f.activate("bar")
        try f.writeBlock("b", micro: "zeta")
        f.approvals.approve()
        expectNothingApproved("new member")
        try f.writeBlock("b", micro: "beta")

        // A branch with listed sources is disabled.
        try f.activate("bar")
        f.model.setWidgetEnabled(false, id: "kid")
        f.approvals.approve()
        expectNothingApproved("disabled branch")
        f.model.setWidgetEnabled(true, id: "kid")
        XCTAssertEqual(f.toasts.shown.count, 4)

        // The same review once the files are back holds.
        try f.activate("bar")
        f.approvals.approve()
        XCTAssertTrue(f.model.isMicroAppApproved(try f.entry("alpha")))
        XCTAssertTrue(f.model.hiddenWidgetIDs.isEmpty)

        // An edit after the approval asks again.
        try f.writeMicro("alpha", body: "steps:\n  - text: edited after approval\n")
        await f.reload()
        try f.activate("bar")
        XCTAssertEqual(f.approvals.reviews.last?.sources.map(\.id), ["alpha"])
        XCTAssertTrue(try XCTUnwrap(f.approvals.reviews.last?.sources.first).app.approvalText.contains("edited after approval"))
    }

    func testFailedPersistenceApprovesAndShowsNothing() async throws {
        // The approvals file's folder is a regular file: reading finds no grants, writing fails.
        let f = try await fixture(approvalsAt: "blocker/approvals.json")
        defer { f.remove() }
        try Data("not a folder".utf8).write(to: f.approvalsURL.deletingLastPathComponent())
        f.model.toggleWidget("bar")
        try f.activate("bar")
        XCTAssertEqual(f.approvals.reviews.last?.sources.map(\.id), ["alpha", "beta", "gamma", "eta"])
        f.approvals.approve()
        XCTAssertEqual(f.model.microApprovals, MicroAppApprovals())
        XCTAssertEqual(f.model.hiddenWidgetIDs, ["bar"])
        XCTAssertEqual(f.toasts.shown.last?.kind, .error)
        XCTAssertEqual(f.toasts.shown.last?.message.hasPrefix("Widget approval:"), true)
    }

    // MARK: Other callers

    func testNothingToReviewTogglesAndOtherCallersNeverPresent() async throws {
        let f = try await fixture(items: #","items":[{"key":"b","widget":"bar"}]"#)
        defer { f.remove() }
        // Only a built-in source: Launcha toggles as before.
        try f.activate("plain")
        XCTAssertEqual(f.model.hiddenWidgetIDs, ["plain"])
        try f.activate("plain")
        XCTAssertTrue(f.model.hiddenWidgetIDs.isEmpty)

        // Selecta's widget item, the micro-app widga step and toggleWidget toggle locked widgets directly.
        let run = try XCTUnwrap(f.model.leader.onRun)
        run(try XCTUnwrap(f.model.config.items.first))
        XCTAssertEqual(f.model.hiddenWidgetIDs, ["bar"])
        XCTAssertEqual(try f.model.widgetVisibility("bar", .show).visible, true)
        f.model.toggleWidget("bar")
        XCTAssertEqual(f.model.hiddenWidgetIDs, ["bar"])
        XCTAssertTrue(f.approvals.reviews.isEmpty)
        XCTAssertFalse(f.model.isMicroAppApproved(try f.entry("alpha")))
    }

    /// #124: Return on a locked Selecta or Launcha row opens this same panel; Settings is the
    /// fallback when the panel has nothing to list.
    func testLockedPanelRowOpensTheWidgetApproval() async throws {
        let f = try await fixture()
        defer { f.remove() }
        var settings: [String] = []
        f.model.microAppReviewOpener = { settings.append($0) }
        var input = try XCTUnwrap(WidgaPanels.input(f.model))
        input.states = ["a": .needsApproval, "clock": .needsApproval]
        let previews = WidgetPanels.launchaPreviews(input)
        let bar = try XCTUnwrap(previews["bar"])
        XCTAssertEqual(bar.lock, .approval(micro: "alpha"))
        f.model.openWidgetRow(bar)
        XCTAssertEqual(f.approvals.reviews.map(\.widgetID), ["bar"])
        XCTAssertTrue(settings.isEmpty)
        f.approvals.approve()
        try await wait("alpha approved") { f.model.isMicroAppApproved(try f.entry("alpha")) }
        // Nothing left to review for `plain` (a built-in source): Settings → Micro-apps instead.
        let plain = try XCTUnwrap(previews["plain"])
        f.model.openWidgetRow(plain)
        XCTAssertEqual(f.approvals.reviews.count, 1)
        XCTAssertEqual(settings.count, 1)
    }

    private func wait(_ label: String, _ condition: () throws -> Bool) async throws {
        for _ in 0..<150 {
            if try condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("timed out: \(label)")
    }
}
