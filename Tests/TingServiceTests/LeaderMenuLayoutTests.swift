import AppKit
import SwiftUI
import XCTest
import TingCore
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
