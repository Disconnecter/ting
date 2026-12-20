import BobukTestSupport
import AppKit
import XCTest
import TingCore
@testable import Ting

/// The approval warning of the launch flow and of Settings → Micro-apps → Review… comes from one
/// decision: the Widga sentence when Widga is on or a widget block names the micro-app as its source.
@MainActor final class WidgaApprovalWarningTests: XCTestCase {
    private enum Block {
        case none
        case micro(String)
        case system
        /// Names the micro-app but fails the block checks (no view).
        case brokenMicro(String)
    }

    private struct Fixture {
        let temp: TemporaryDirectory
        let model: AppModel
        let flow: MicroAppFlowController
    }

    /// `layout` adds widget `w` holding the block, for Launcha's widget approval panel.
    private func fixture(widga: Bool, block: Block, layout: Bool = false) throws -> Fixture {
        _ = NSApplication.shared
        let temp = try TemporaryDirectory()
        let config = try temp.file("config.json")
        try Data((widga ? #"{"widga":{"enabled":true}}"# : "{}").utf8).write(to: config)
        let flow = MicroAppFlowController(approvals: MicroAppApprovalStore(url: temp.url.appendingPathComponent("approvals.json")),
                                          values: MicroAppValueStore(url: temp.url.appendingPathComponent("values.json")),
                                          presentsWindow: false, frontmost: { nil })
        let model = AppModel(presentsWindows: false, store: ConfigStore(url: config), microAppFlow: flow)
        let micro = model.microStore.folderURL
        try FileManager.default.createDirectory(at: micro, withIntermediateDirectories: true)
        for id in ["sample", "other"] {
            try Data("format: ting.microapp/2\nid: \(id)\ndescription: Example\ninput: none\nsteps:\n  - command: echo test\n".utf8)
                .write(to: micro.appendingPathComponent("\(id).yaml"))
        }
        let source: String? = switch block {
        case .none: nil
        case .micro(let id), .brokenMicro(let id): "micro: \(id)"
        case .system: "system: clock"
        }
        if let source {
            let widgets = model.widgaStore.folderURL
            try FileManager.default.createDirectory(at: widgets, withIntermediateDirectories: true)
            var yaml = "format: ting.widga.block/1\nid: card\ndescription: Test\nsource:\n  \(source)\n"
            if case .brokenMicro = block {} else { yaml += "view:\n  text: \"{value}\"\n" }
            try Data(yaml.utf8).write(to: widgets.appendingPathComponent("card.yaml"))
            if layout {
                try Data("format: ting.widga.layer/1\nwidgets:\n  - id: w\n    relativeTo: screen:top\n    anchor: top\n    content: [card]\n    launcha: true\n".utf8)
                    .write(to: widgets.appendingPathComponent("layout.yaml"))
            }
        }
        model.reload()
        return Fixture(temp: temp, model: model, flow: flow)
    }

    /// The warning of each entry point for `sample`: the launch flow, then Review… in Settings.
    private func warnings(widga: Bool, block: Block,
                          file: StaticString = #filePath, line: UInt = #line) throws -> (flow: MicroAppApprovalWarning, review: MicroAppApprovalWarning) {
        let fixture = try fixture(widga: widga, block: block)
        defer {
            fixture.flow.close()
            fixture.model.widgaStore.stopWatching()
            fixture.temp.remove()
        }
        let model = fixture.model
        // Settings stays closed and, with Widga off, the catalog is never loaded: block files are read directly.
        if !widga { XCTAssertNil(model.widgaCatalog, "the catalog must not be needed", file: file, line: line) }

        // Reset to the other value first, so the flow really writes the decision.
        fixture.flow.session.approvalWarning = .widga
        fixture.flow.start(id: "sample")
        guard case .approval(let app, _) = fixture.flow.session.state else {
            XCTFail("expected the approval panel, found \(fixture.flow.session.state)", file: file, line: line)
            return (.standard, .standard)
        }
        XCTAssertEqual(app.id, "sample", file: file, line: line)
        let flowWarning = fixture.flow.session.approvalWarning

        let entry = try XCTUnwrap(model.microApps.first { $0.app?.id == "sample" }, file: file, line: line)
        XCTAssertFalse(model.isMicroAppApproved(entry), file: file, line: line)
        let review = try XCTUnwrap(MicroAppAccess.review(of: entry, model: model), file: file, line: line)
        XCTAssertEqual(review.app.id, "sample", file: file, line: line)
        return (flowWarning, review.warning)
    }

    private func assertBoth(_ expected: MicroAppApprovalWarning, widga: Bool, block: Block, _ label: String,
                            file: StaticString = #filePath, line: UInt = #line) throws {
        let found = try warnings(widga: widga, block: block, file: file, line: line)
        XCTAssertEqual(found.flow, expected, "launch flow: \(label)", file: file, line: line)
        XCTAssertEqual(found.review, expected, "Settings review: \(label)", file: file, line: line)
    }

    func testWidgaOffWithoutReferenceKeepsPreviousWording() throws {
        try assertBoth(.standard, widga: false, block: .none, "Widga off, no block")
    }

    func testWidgaOffWithBlockNamingTheAppShowsWidgaSentence() throws {
        try assertBoth(.widga, widga: false, block: .micro("sample"), "Widga off, block names sample")
    }

    func testWidgaOnWithoutReferenceShowsWidgaSentence() throws {
        try assertBoth(.widga, widga: true, block: .none, "Widga on, no block")
    }

    func testWidgaOnWithBlockNamingTheAppShowsWidgaSentence() throws {
        try assertBoth(.widga, widga: true, block: .micro("sample"), "Widga on, block names sample")
    }

    func testBlockOfAnotherMicroAppKeepsPreviousWording() throws {
        try assertBoth(.standard, widga: false, block: .micro("other"), "Widga off, block names another ID")
    }

    func testBuiltInSourceWithWidgaOffKeepsPreviousWording() throws {
        try assertBoth(.standard, widga: false, block: .system, "Widga off, built-in clock source")
    }

    func testBrokenBlockNamingTheAppStillShowsWidgaSentence() throws {
        try assertBoth(.widga, widga: false, block: .brokenMicro("sample"), "Widga off, broken block names sample")
    }

    /// The widget approval panel of Launcha shows the warning of the launch flow and of Settings for
    /// each listed micro-app: the block `card` names `sample` and widget `w` holds it.
    private func assertWidgetPanel(widga: Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let fixture = try fixture(widga: widga, block: .micro("sample"), layout: true)
        defer {
            fixture.flow.close()
            fixture.model.widgaStore.stopWatching()
            fixture.temp.remove()
        }
        let model = fixture.model
        // With Widga off the catalog loads only while Settings shows it.
        if !widga { model.showWidgetCatalog(true) }
        await model.widgaStore.pendingReload?.value
        let review = try XCTUnwrap(model.widgetApprovalReview(for: "w"), file: file, line: line)
        XCTAssertEqual(review.sources.map(\.id), ["sample"], file: file, line: line)
        let panel = review.sources[0].warning
        XCTAssertEqual(panel, .widga, file: file, line: line)
        XCTAssertEqual(review.sharedWarning?.text, MicroAppApprovalWarning.widga.text, file: file, line: line)

        let found = try warnings(widga: widga, block: .micro("sample"), file: file, line: line)
        XCTAssertEqual(panel, found.flow, "widget panel and launch flow", file: file, line: line)
        XCTAssertEqual(panel, found.review, "widget panel and Settings review", file: file, line: line)
        XCTAssertEqual(panel, model.approvalWarning(forMicroAppID: "sample"), file: file, line: line)
    }

    func testWidgetApprovalPanelWithWidgaOnSharesTheWarning() async throws {
        try await assertWidgetPanel(widga: true)
    }

    func testWidgetApprovalPanelWithWidgaOffAndReferencingBlockSharesTheWarning() async throws {
        try await assertWidgetPanel(widga: false)
    }

    func testDecisionAndWordings() {
        for (enabled, sources, expected) in [
            (false, Set<String>(), MicroAppApprovalWarning.standard),
            (false, ["sample"], .widga),
            (true, [], .widga),
            (true, ["sample"], .widga),
            (false, ["sample-2", "samp"], .standard),
        ] {
            XCTAssertEqual(MicroAppApprovalWarning.decide(id: "sample", widgaEnabled: enabled, widgetSources: sources), expected,
                           "enabled \(enabled), sources \(sources)")
        }
        XCTAssertEqual(MicroAppApprovalWarning.standard.text,
                       "This file is new or changed. Ting runs its command with your full rights. Approve it only if you trust every line.")
        XCTAssertTrue(MicroAppApprovalWarning.widga.text.contains("Enabled Widga widgets can run it"))
    }
}
