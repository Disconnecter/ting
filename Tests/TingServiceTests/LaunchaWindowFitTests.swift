import AppKit
import OSLog
import XCTest
import BobukUI
import TingCore
@testable import Ting

/// launcha's window follows the height of its card (`LaunchaController`): the panel the app shows,
/// placed in a made-up screen area and never shown on a display. The results are demo Quicklinks in a
/// temporary home; no real folder is read, no hotkey is registered and no key is sent.
@MainActor
final class LaunchaWindowFitTests: XCTestCase {
    private var home: URL!
    private var savedConfig: String?
    private var previousScale: CGFloat = 1
    private var controllers: [LaunchaController] = []

    override func setUp() async throws {
        _ = NSApplication.shared
        home = FileManager.default.temporaryDirectory.appendingPathComponent("ting-launcha-fit-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        savedConfig = ProcessInfo.processInfo.environment["TING_CONFIG"]
        setenv("TING_CONFIG", home.appendingPathComponent("config.json").path, 1)
        previousScale = PanelTextScale.ting.value
        PanelTextScale.ting.value = 1
    }

    override func tearDown() async throws {
        controllers.forEach { $0.close() }
        controllers = []
        PanelTextScale.ting.value = previousScale
        if let savedConfig { setenv("TING_CONFIG", savedConfig, 1) } else { unsetenv("TING_CONFIG") }
        try? FileManager.default.removeItem(at: home)
    }

    // MARK: Fixtures

    private static let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
    /// `demo` finds every row, `demo few` three of them, `demo one` one.
    private static let rowCount = 40

    /// An open launcha with a panel that is placed in `screen` but never shown.
    private func launcha(scale: CGFloat = 1, screen: NSRect? = nil) -> (LaunchaController, LaunchaPanel) {
        PanelTextScale.ting.value = scale
        let home = home!
        let model = LaunchaModel(opener: ActionRunner(locateLowkey: { nil }),
            historyStore: LaunchaHistoryStore(url: home.appendingPathComponent("history.json")),
            consent: LaunchaConsentStore(url: home.appendingPathComponent("consent.json")),
            home: home, lowkeySites: { [] }, makeServices: { policy in
                .init(index: LaunchaAppIndex(home: home, protectedFolders: policy, roots: []),
                      spotlight: LaunchaSpotlight(home: home, protectedFolders: policy, debounce: .zero) { _ in [] })
            })
        model.quicklinks = (0..<Self.rowCount).map {
            Quicklink(name: "Demo \($0 == 0 ? "few one" : $0 < 3 ? "few" : "row") \($0)", link: "https://example.com/\($0)")
        }
        let controller = LaunchaController(model: model, presentsWindow: false)
        controllers.append(controller)
        let panel = controller.makePanel()
        controller.open()
        controller.place(panel, in: screen ?? Self.screen)
        return (controller, panel)
    }

    /// One layout pass, as the window's display cycle runs it.
    private func layOut(_ panel: NSPanel) { panel.contentView?.layoutSubtreeIfNeeded() }

    /// Lays out and lets the main queue run until the window has followed the card.
    private func settle(_ controller: LaunchaController, _ panel: NSPanel) async throws {
        for _ in 0..<4 {
            layOut(panel)
            let end = ContinuousClock.now + .seconds(15)
            while controller.pendingFit != nil, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(1)) }
            XCTAssertNil(controller.pendingFit)
        }
    }

    private func fitted(_ controller: LaunchaController) throws -> CGFloat {
        let card = try XCTUnwrap(controller.cardHeight)
        return (card + LaunchaController.cardTop + LaunchaController.cardMargin).rounded(.up)
    }

    /// Every frame change of the window.
    @MainActor private final class Resizes: NSObject {
        private(set) var heights: [CGFloat] = []
        private(set) var tops: Set<CGFloat> = []
        /// Resizes called from a running layout pass or from SwiftUI's geometry callback.
        private(set) var insideLayout = 0

        init(_ window: NSWindow) {
            super.init()
            NotificationCenter.default.addObserver(self, selector: #selector(resized), name: NSWindow.didResizeNotification, object: window)
        }
        @objc private func resized(_ note: Notification) {
            guard let window = note.object as? NSWindow else { return }
            heights.append(window.frame.height)
            tops.insert(window.frame.maxY)
            let layout = ["layoutSubtree", "NSHostingView", "GeometryAction"]
            if Thread.callStackSymbols.contains(where: { frame in layout.contains { frame.contains($0) } }) { insideLayout += 1 }
        }
        func stop() { NotificationCenter.default.removeObserver(self) }
    }

    /// The gear stands in the card's bottom padding, inside the window: nothing cut the footer off.
    private func assertFooterIsWhole(_ panel: NSPanel, scale: CGFloat, _ message: String,
                                     file: StaticString = #filePath, line: UInt = #line) throws {
        let gear = try XCTUnwrap(PanelActionMenu.gear(in: panel), message, file: file, line: line)
        let rect = gear.convert(gear.bounds, to: nil)
        XCTAssertEqual(rect.height, PanelFooter.targetHeight * scale, accuracy: 0.5, message, file: file, line: line)
        XCTAssertEqual(rect.minY, LaunchaController.cardMargin + 16, accuracy: 1.5, message, file: file, line: line)
    }

    // MARK: Fit

    func testTheWindowGrowsAndShrinksWithTheCardAndKeepsItsTop() async throws {
        let (controller, panel) = launcha()
        try await settle(controller, panel)
        let top = panel.frame.maxY
        XCTAssertEqual(top, PanelPlacement.top(in: Self.screen, anchor: .upper()), accuracy: 0.01)
        var heights: [CGFloat] = []
        for query in ["demo one", "demo few", "demo", "demo few", "demo one"] {
            controller.model.query = query
            try await settle(controller, panel)
            XCTAssertEqual(panel.frame.height, try fitted(controller), accuracy: 0.5, query)
            XCTAssertEqual(panel.frame.maxY, top, accuracy: 0.01, "\(query): the top stays")
            XCTAssertEqual(panel.frame.width, LaunchaController.cardWidth + 2 * LaunchaController.cardMargin, accuracy: 0.01)
            try assertFooterIsWhole(panel, scale: 1, query)
            heights.append(panel.frame.height)
        }
        XCTAssertLessThan(heights[0], heights[1])
        XCTAssertLessThan(heights[1], heights[2])
        XCTAssertEqual(heights[1], heights[3], accuracy: 0.5)
        XCTAssertEqual(heights[0], heights[4], accuracy: 0.5)
        XCTAssertFalse(panel.isVisible)
    }

    /// A resize inside SwiftUI's geometry callback lays the window out while it is being laid out.
    func testTheGeometryCallbackNeverResizesTheWindow() async throws {
        let (controller, panel) = launcha()
        try await settle(controller, panel)
        let before = panel.frame
        let gear = try XCTUnwrap(PanelActionMenu.gear(in: panel))
        let cardTop = try XCTUnwrap(controller.cardHeight)
        controller.model.query = "demo"
        layOut(panel)
        let measured = try XCTUnwrap(controller.cardHeight)
        XCTAssertGreaterThan(measured, cardTop, "this layout pass reported the taller card")
        XCTAssertNotNil(controller.pendingFit, "the resize waits for the main queue")
        XCTAssertEqual(panel.frame, before, "no resize inside the callback")
        // Until the window follows, a card taller than it still starts at the top: the footer moved
        // down by exactly what the card grew.
        let bottom = gear.convert(gear.bounds, to: nil).minY
        XCTAssertEqual(before.height - bottom, LaunchaController.cardTop + measured - 16, accuracy: 1.5)
        try await settle(controller, panel)
        XCTAssertEqual(panel.frame.height, try fitted(controller), accuracy: 0.5)
        XCTAssertEqual(panel.frame.maxY, before.maxY, accuracy: 0.01)
    }

    /// AppKit's display cycle calls the window's `layoutIfNeeded` and then draws: the window has its
    /// new size by then, so no frame shows a grown card with its footer cut off.
    func testTheWindowFitsBeforeItIsDrawn() async throws {
        let (controller, panel) = launcha()
        try await settle(controller, panel)
        let resizes = Resizes(panel)
        defer { resizes.stop() }
        for query in ["demo one", "demo", "demo few"] {
            controller.model.query = query
            panel.layoutIfNeeded()
            XCTAssertNil(controller.pendingFit, "\(query): nothing is left for a later turn")
            XCTAssertEqual(panel.frame.height, try fitted(controller), accuracy: 0.5, query)
            try assertFooterIsWhole(panel, scale: 1, query)
        }
        XCTAssertEqual(resizes.heights.count, 3)
        XCTAssertEqual(resizes.insideLayout, 0)
        XCTAssertEqual(resizes.tops, [panel.frame.maxY])
    }

    func testTheLatestOfManyHeightsWinsInOneResize() async throws {
        let (controller, panel) = launcha()
        controller.model.query = "demo one"
        try await settle(controller, panel)
        let resizes = Resizes(panel)
        defer { resizes.stop() }
        var measured: [CGFloat] = []
        // No turn of the main queue between the layouts.
        for query in ["demo few", "demo", "demo one", "demo", "demo few"] {
            controller.model.query = query
            layOut(panel)
            measured.append(try XCTUnwrap(controller.cardHeight))
        }
        XCTAssertEqual(Set(measured).count, 3, "\(measured)")
        XCTAssertEqual(resizes.heights, [])
        try await settle(controller, panel)
        XCTAssertEqual(resizes.heights.count, 1, "one resize for all of them: \(resizes.heights)")
        XCTAssertEqual(try XCTUnwrap(resizes.heights.first), try fitted(controller), accuracy: 0.5)
        XCTAssertEqual(controller.cardHeight, measured.last)

        // There and back before the main queue runs: the frame is the same, so nothing is set.
        for query in ["demo", "demo few"] {
            controller.model.query = query
            layOut(panel)
        }
        XCTAssertNotNil(controller.pendingFit)
        try await settle(controller, panel)
        XCTAssertEqual(resizes.heights.count, 1, "an unchanged height sets no frame")
    }

    /// Fast typing and deleting in a window that is ordered in, so AppKit's own display cycle lays it
    /// out: clear and outside every display. With larger text and the explanation of folder access.
    func testRapidGrowthAndDeletionInTheDisplayCycleKeepsTheTopAndTheFooter() async throws {
        for (scale, explains) in [(CGFloat(1), false), (1.5, false), (1, true), (1.5, true)] {
            let name = "scale \(scale), explanation \(explains)"
            let (controller, panel) = launcha(scale: scale, screen: NSRect(x: -30_000, y: -30_000, width: 1440, height: 1200))
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            defer { panel.orderOut(nil) }
            try await settle(controller, panel)
            let resizes = Resizes(panel)
            defer { resizes.stop() }
            let typed = ["d", "demo", "demo f", "demo few", "demo few o", "demo few one"]
            for query in typed + typed.reversed() + typed {
                controller.model.query = query
                // A new query closes the explanation; here it stays open all the time.
                controller.model.isExplainingConsent = explains
                try await Task.sleep(for: .milliseconds(8))
            }
            try await settle(controller, panel)
            XCTAssertGreaterThan(resizes.heights.count, 3, name)
            XCTAssertEqual(resizes.insideLayout, 0, "\(name): no resize inside a layout pass")
            XCTAssertEqual(resizes.tops, [panel.frame.maxY], "\(name): the top never moves")
            XCTAssertEqual(panel.frame.height, try fitted(controller), accuracy: 0.5, name)
            try assertFooterIsWhole(panel, scale: scale, name)
            controller.close()
        }
    }

    // MARK: Closing

    func testAHeightFromBeforeClosingNeverResizesTheClosedOrReopenedWindow() async throws {
        let (controller, panel) = launcha()
        try await settle(controller, panel)
        controller.model.query = "demo"
        layOut(panel)
        let pending = try XCTUnwrap(controller.pendingFit)
        let resizes = Resizes(panel)
        defer { resizes.stop() }
        controller.close()
        XCTAssertNil(controller.pendingFit)
        XCTAssertTrue(pending.isCancelled)
        // The closed card may still report heights; they only wait for the next opening.
        layOut(panel)
        XCTAssertNil(controller.pendingFit, "closed, no resize is scheduled")
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(resizes.heights, [])

        // Closed and opened again in one turn: only the new session's heights count.
        controller.open()
        controller.model.query = "demo"
        layOut(panel)
        let stale = try XCTUnwrap(controller.pendingFit)
        controller.close()
        controller.open()
        controller.place(panel, in: Self.screen)
        XCTAssertTrue(stale.isCancelled)
        controller.model.query = "demo one"
        try await settle(controller, panel)
        XCTAssertEqual(panel.frame.height, try fitted(controller), accuracy: 0.5)
        try assertFooterIsWhole(panel, scale: 1, "reopened")
    }

    // MARK: Limits

    func testTheScreenLimitsTheWindowAndTheListLimitStillComesFromTheScreen() async throws {
        for (scale, height) in [(CGFloat(1), CGFloat(900)), (1, 560), (1.5, 900), (1.5, 1400), (2, 1400)] {
            let screen = NSRect(x: 100, y: 50, width: 1440, height: height)
            let (controller, panel) = launcha(scale: scale, screen: screen)
            let top = PanelPlacement.top(in: screen, anchor: .upper())
            let limit = max(240, min(640 * scale, top - screen.minY - 20))
            let name = "scale \(scale), screen \(height)"
            XCTAssertEqual(controller.maxPanelHeight, limit.rounded(.down), name)
            XCTAssertEqual(controller.chrome.maxListHeight, max(120, min(420 * scale, limit - 220 * scale)), accuracy: 0.01, name)
            for explains in [false, true] {
                controller.model.query = "demo"
                controller.model.isExplainingConsent = explains
                try await settle(controller, panel)
                XCTAssertLessThanOrEqual(panel.frame.height, limit + 0.01, name)
                XCTAssertGreaterThanOrEqual(panel.frame.minY, screen.minY, name)
                XCTAssertEqual(panel.frame.maxY, top.rounded(), accuracy: 0.01, name)
                try assertFooterIsWhole(panel, scale: scale, "\(name), explanation \(explains)")
                if explains, limit == 640 * scale {
                    XCTAssertEqual(panel.frame.height, limit, accuracy: 1, "\(name): a full list and the explanation fill the window")
                }
            }
            controller.close()
        }
    }
}
