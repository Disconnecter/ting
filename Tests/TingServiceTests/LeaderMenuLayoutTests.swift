import AppKit
import SwiftUI
import XCTest
import TingCore
import TingWidga
@testable import Ting

@MainActor
final class LeaderMenuLayoutTests: XCTestCase {
    func testShortMenuKeepsItsNaturalHeight() {
        let session = LeaderSession()
        session.items = bindings(1)
        let hosting = host(session)
        let shortSize = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: shortSize)
        hosting.layoutSubtreeIfNeeded()
        XCTAssertNil(scrollView(in: hosting))
        XCTAssertEqual(hosting.fittingSize, shortSize)

        let long = LeaderSession()
        long.items = bindings(26)
        XCTAssertGreaterThan(host(long).fittingSize.height, shortSize.height + 200)
    }

    func testOverflowFollowsSelectionWithCalendarAtEitherEnd() async throws {
        let now = Date()
        let event = ScheduleEvent(id: "a", calendarID: "work", calendarTitle: "Work", title: "Meeting",
                                  start: now.addingTimeInterval(-60), end: now.addingTimeInterval(600))
        for position in SelectaSchedulePosition.allCases {
            let controller = LeaderController(presentsWindow: false)
            var config = Config()
            config.items = bindings(26)
            config.schedule.selectaPosition = position
            controller.configure(config)
            controller.readScheduleGlance = { ScheduleGlance(events: [event], now: now) }
            controller.leaderPressed(at: 1)
            controller.leaderReleased()
            let session = controller.session
            session.isVisible = true
            let hosting = host(session)
            let frame = NSRect(x: 0, y: 0, width: hosting.fittingSize.width, height: 240)
            // A window gives the scroll document a display lifecycle without showing or focusing it.
            let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
            window.contentView = hosting
            window.setContentSize(frame.size)
            let laidOutScroll = try await laidOutScrollView(in: hosting)
            let scroll = try XCTUnwrap(laidOutScroll, "Expected overflow for calendar at \(position)")
            let viewport = hosting.convert(scroll.bounds, from: scroll)
            XCTAssertGreaterThan(viewport.minY, 20)
            XCTAssertLessThan(viewport.maxY, hosting.bounds.height - 20)
            let document = try XCTUnwrap(scroll.documentView)
            let bottom = document.bounds.height - scroll.contentView.bounds.height
            XCTAssertGreaterThan(bottom, 200)

            controller.perform(.jump(.bottom))
            if position == .top {
                for _ in config.items.dropFirst() { session.moveSelection(by: 1) }
                XCTAssertEqual(session.selectedItem?.key, "z")
            } else {
                XCTAssertEqual(session.selectedScheduleRow?.id, event.id)
            }
            try await waitForScroll(scroll, in: hosting, to: bottom)

            controller.perform(.jump(.top))
            XCTAssertEqual(session.selectedScheduleRow?.id, position == .top ? event.id : nil)
            try await waitForScroll(scroll, in: hosting, to: 0)
        }
    }

    func testOverflowKeepsTheHeaderAndFooterInPlace() async throws {
        let menu = try await OpenMenu(self, glance: Self.glance())
        let scroll = try XCTUnwrap(menu.scroll)
        let viewport = menu.hosting.convert(scroll.bounds, from: scroll)
        let header = try XCTUnwrap(menu.frame(of: "Leader key"))
        let footer = try XCTUnwrap(menu.frame(of: "close, esc"))
        XCTAssertTrue(menu.hosting.bounds.contains(header) && menu.hosting.bounds.contains(footer))
        XCTAssertLessThanOrEqual(header.maxY, viewport.minY)
        XCTAssertGreaterThanOrEqual(footer.minY, viewport.maxY)

        for _ in 1..<menu.session.rowCount { menu.session.moveSelection(by: 1) }
        let last = try await menu.revealedSelection("at the end")
        XCTAssertEqual(last.maxY, menu.document.height, accuracy: 1)
        XCTAssertEqual(menu.visibleRect.maxY, menu.document.height, accuracy: 1)
        XCTAssertEqual(menu.frame(of: "Leader key"), header)
        // The commands differ by the kind of the selected row, so only the height is the same.
        XCTAssertEqual(menu.frame(of: "close, esc")?.minY, footer.minY)
    }

    // MARK: Row changes in an open menu

    func testRowsInsertedAboveTheSelectedBindingKeepItVisible() async throws {
        for insertion in ["calendar", "widgets"] {
            let menu = try await OpenMenu(self)
            // The selection waits at the lower edge of the viewport.
            for _ in 0..<12 { menu.session.moveSelection(by: 1) }
            let before = try await menu.revealedSelection("before \(insertion)")
            let key = menu.session.selectedItem?.key
            let height = menu.document.height
            let viewport = menu.visibleRect
            XCTAssertEqual(key, "m")

            if insertion == "calendar" {
                menu.glance = Self.glance()
                menu.controller.updateScheduleGlance()
                XCTAssertEqual(menu.session.scheduleRows.count, 2)
            } else {
                menu.controller.setWidgetRows(try Self.widgets(["w1", "w2", "w3"]))
                XCTAssertEqual(menu.session.widgetRows.count, 3)
            }
            try await menu.wait("\(insertion) rows are laid out") { menu.document.height > height }
            let inserted = menu.document.height - height
            XCTAssertGreaterThanOrEqual(before.minY + inserted, viewport.maxY, "\(insertion) must push the row out of the old viewport")

            let after = try await menu.revealedSelection("after \(insertion)")
            XCTAssertEqual(after.minY, before.minY + inserted, accuracy: 1)
            XCTAssertEqual(menu.session.path, [])
            XCTAssertEqual(menu.session.selectedItem?.key, key)
        }
    }

    /// A menu as tall as the screen starts to scroll when the calendar arrives.
    func testRowsThatStartTheOverflowKeepTheSelectionVisible() async throws {
        let menu = try await OpenMenu(self, bindings: 8, height: nil)
        for _ in 0..<7 { menu.session.moveSelection(by: 1) }
        try await menu.settle()
        XCTAssertNil(menu.scroll)
        menu.glance = Self.glance()
        menu.controller.updateScheduleGlance()
        try await menu.wait("the rows overflow") { menu.document.height > menu.visibleRect.height }
        let row = try await menu.revealedSelection("after the overflow")
        XCTAssertEqual(row.maxY, menu.document.height, accuracy: 1)
        XCTAssertEqual(menu.session.selectedItem?.key, "h")
    }

    func testReorderedRowsKeepTheSelectionVisible() async throws {
        let menu = try await OpenMenu(self)
        menu.session.moveSelection(by: 1)
        _ = try await menu.revealedSelection("before the bindings move")
        let height = menu.document.height
        menu.config.items.append(menu.config.items.remove(at: 1))
        menu.controller.configure(menu.config)
        try await menu.wait("the binding moves down") { menu.selectedRow.map { $0.minY > height / 2 } ?? false }
        let moved = try await menu.revealedSelection("after the bindings move")
        XCTAssertEqual(moved.maxY, height, accuracy: 1)
        XCTAssertEqual(menu.document.height, height)
        XCTAssertEqual(menu.session.selectedItem?.key, "b")

        let widgets = try await OpenMenu(self, widgets: Self.widgets(["w1", "w2", "w3", "w4"], locked: true))
        XCTAssertEqual(widgets.session.selectedWidgetRow?.id, "w1")
        let first = try await widgets.revealedSelection("before the widgets move")
        let widgetHeight = widgets.document.height
        widgets.controller.setWidgetRows(try Self.widgets(["w2", "w3", "w4", "w1"], locked: true))
        try await widgets.wait("the widget moves down") { widgets.selectedRow.map { $0.minY > first.maxY } ?? false }
        _ = try await widgets.revealedSelection("after the widgets move")
        XCTAssertEqual(widgets.document.height, widgetHeight)
        XCTAssertEqual(widgets.session.selectedWidgetRow?.id, "w1")
    }

    /// A scroll by hand stays where it is while only the text of the rows changes.
    func testTextUpdatesDoNotScroll() async throws {
        let menu = try await OpenMenu(self, glance: Self.glance(), widgets: Self.widgets(["w1", "w2"]))
        _ = try await menu.revealedSelection("at the start")
        let bottom = menu.document.height - menu.visibleRect.height
        try await menu.scrollByHand(to: bottom)
        XCTAssertEqual(menu.visibleRect.minY, bottom, accuracy: 1)

        for index in menu.config.items.indices { menu.config.items[index].label = "Renamed \(menu.config.items[index].key)" }
        menu.controller.configure(menu.config)
        menu.glance = Self.glance(title: "Renamed")
        menu.controller.updateScheduleGlance()
        menu.controller.setWidgetRows(try Self.widgets(["w1", "w2"], time: "11:00"))
        try await menu.wait("the new text is shown") {
            let labels = menu.labels
            return ["Renamed z", "Renamed a1", "11:00"].allSatisfy { text in labels.contains { $0.contains(text) } }
        }
        try await menu.settle()
        XCTAssertEqual(menu.visibleRect.minY, bottom, accuracy: 1)

        // The same menu does follow the selection once the rows move.
        menu.config.items.swapAt(0, 1)
        menu.controller.configure(menu.config)
        _ = try await menu.revealedSelection("after the rows move")
    }

    private static func glance(title: String = "Meeting") -> ScheduleGlance {
        let now = Date()
        func event(_ id: String, _ start: TimeInterval) -> ScheduleEvent {
            ScheduleEvent(id: id, calendarID: "work", calendarTitle: "Work", title: "\(title) \(id)",
                          start: now.addingTimeInterval(start), end: now.addingTimeInterval(start + 3600))
        }
        return ScheduleGlance(events: [event("a1", -60), event("a2", 600)], now: now)
    }

    private static func widgets(_ ids: [String], locked: Bool = false, time: String = "10:00") throws -> [WidgetPanelRow] {
        let block = try WidgetDefinition.parse("""
        format: ting.widga.block/1
        id: jobs
        description: Jobs
        source:
          micro: job-status
          interval: 1m
        view:
          text: "{time}"
        """)
        let layout = try WidgetLayout.parse("format: ting.widga.layer/1\nwidgets:\n" + ids.map {
            "  - id: \($0)\n    relativeTo: screen:top\n    anchor: top\n    selecta: true\n    content: [jobs]\n"
        }.joined())
        let data = Data(#"{"time":"\#(time)"}"#.utf8)
        let entry = WidgetPanelEntry(data: data, snapshot: try WidgetSnapshot(widget: block, data: data), at: Date())
        return WidgetPanels.selectaRows(.init(layout: layout, definitions: ["jobs": block],
                                              states: ["jobs": locked ? .needsApproval : .visible], cache: ["jobs": entry]))
    }

    /// An open menu with the calendar and the widgets on top, in a window that never comes on
    /// screen. Without a height it fits its rows.
    @MainActor
    private final class OpenMenu {
        let controller = LeaderController(presentsWindow: false)
        var config = Config()
        var glance: ScheduleGlance?
        let hosting: NSHostingView<LeaderMenuView>
        private let findScroll: (NSView) -> NSScrollView?
        private let window: NSWindow
        var session: LeaderSession { controller.session }

        /// Nil while every row fits.
        var scroll: NSScrollView? { findScroll(hosting) }

        init(_ test: LeaderMenuLayoutTests, bindings: Int = 26, height: CGFloat? = 240,
             glance: ScheduleGlance? = nil, widgets: [WidgetPanelRow] = []) async throws {
            // SwiftUI builds its accessibility tree only for an assistive app; this asks for it in
            // this process, without the system's Accessibility permission.
            Self.exposeAccessibility(true)
            test.addTeardownBlock { @MainActor in Self.exposeAccessibility(false) }
            self.glance = glance
            config.items = test.bindings(bindings)
            config.schedule.selectaPosition = .top
            controller.configure(config)
            controller.setWidgetRows(widgets)
            hosting = test.host(controller.session)
            findScroll = { [unowned test] in test.scrollView(in: $0) }
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: LeaderController.width, height: 240),
                              styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            controller.leaderPressed(at: 1)
            controller.leaderReleased()
            controller.session.scheduleGlance = glance
            controller.session.isVisible = true
            let size = hosting.fittingSize
            window.setContentSize(NSSize(width: size.width, height: height ?? size.height))
            if height != nil {
                let overflow = try await test.laidOutScrollView(in: hosting)
                XCTAssertNotNil(overflow, "Expected overflow")
            }
            controller.readScheduleGlance = { [weak self] in self?.glance }
        }

        var document: CGRect { scroll?.documentView?.bounds ?? .zero }
        var visibleRect: CGRect { scroll?.documentVisibleRect ?? .zero }

        func scrollByHand(to offset: CGFloat) async throws {
            let scroll = try XCTUnwrap(scroll)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: offset))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await settle()
        }

        /// The frame of the row that shows the selection, in the scrolled document.
        var selectedRow: CGRect? {
            guard let row = elements().first(where: { value($0, "accessibilitySelected", "isAccessibilitySelected") as? Bool == true }),
                  let frame = windowFrame(row) else { return nil }
            return scroll?.documentView?.convert(frame, from: nil)
        }

        var labels: [String] {
            elements().flatMap { element in
                ["accessibilityLabel", "accessibilityValue"].compactMap { value(element, $0) as? String }
            }
        }

        /// The frame of a labeled element, in the menu.
        func frame(of label: String) -> CGRect? {
            elements().first { value($0, "accessibilityLabel") as? String == label }
                .flatMap(windowFrame).map { hosting.convert($0, from: nil) }
        }

        /// Waits until the selected row is fully inside the viewport and stays there.
        func revealedSelection(_ moment: String, file: StaticString = #filePath, line: UInt = #line) async throws -> CGRect {
            func isRevealed() -> Bool { selectedRow.map { visibleRect.insetBy(dx: -1, dy: -1).contains($0) } ?? false }
            try await wait("the selected row is visible \(moment)", file: file, line: line, until: isRevealed)
            try await settle()
            XCTAssertTrue(isRevealed(), "The selected row must stay visible \(moment)", file: file, line: line)
            return try XCTUnwrap(selectedRow, file: file, line: line)
        }

        func wait(_ what: String, file: StaticString = #filePath, line: UInt = #line, until done: () -> Bool) async throws {
            for _ in 0..<60 {
                hosting.layoutSubtreeIfNeeded()
                if done() { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTFail("Timed out: \(what); selected row \(String(describing: selectedRow)), viewport \(visibleRect)", file: file, line: line)
        }

        func settle() async throws {
            for _ in 0..<5 {
                hosting.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
        }

        /// SwiftUI's nodes answer the accessibility selectors without declaring the protocol.
        private func value(_ element: NSObject, _ key: String, _ getter: String? = nil) -> Any? {
            element.responds(to: NSSelectorFromString(getter ?? key)) ? element.value(forKey: key) : nil
        }

        private func windowFrame(_ element: NSObject) -> CGRect? {
            (value(element, "accessibilityFrame") as? NSValue).map { window.convertFromScreen($0.rectValue) }
        }

        private func elements() -> [NSObject] {
            var found: [NSObject] = []
            func visit(_ element: NSObject, depth: Int) {
                guard depth < 60 else { return }
                found.append(element)
                for case let child as NSObject in value(element, "accessibilityChildren") as? [Any] ?? [] {
                    visit(child, depth: depth + 1)
                }
            }
            visit(hosting, depth: 0)
            return found
        }

        private static func exposeAccessibility(_ on: Bool) {
            NSApplication.shared.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: on),
                                         with: "AXEnhancedUserInterface")
        }
    }

    private func bindings(_ count: Int) -> [Item] {
        "abcdefghijklmnopqrstuvwxyz".prefix(count).map { letter in
            Item(key: String(letter), label: "Binding \(letter)", action: .url("https://example.com"))
        }
    }

    private func host(_ session: LeaderSession) -> NSHostingView<LeaderMenuView> {
        NSHostingView(rootView: LeaderMenuView(session: session, onSelect: { _ in }, onCommand: { _ in }, onDismiss: {}))
    }

    private func scrollView(in view: NSView) -> NSScrollView? {
        (view as? NSScrollView) ?? view.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
    }

    private func laidOutScrollView(in hosting: NSView) async throws -> NSScrollView? {
        for _ in 0..<20 {
            hosting.layoutSubtreeIfNeeded()
            if let scroll = scrollView(in: hosting), let document = scroll.documentView,
               document.bounds.height > scroll.contentView.bounds.height { return scroll }
            try await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    private func waitForScroll(_ scroll: NSScrollView, in hosting: NSView, to offset: CGFloat) async throws {
        for _ in 0..<20 {
            hosting.layoutSubtreeIfNeeded()
            if abs(scroll.contentView.bounds.minY - offset) <= 1 { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(scroll.contentView.bounds.minY, offset, accuracy: 1)
    }
}
