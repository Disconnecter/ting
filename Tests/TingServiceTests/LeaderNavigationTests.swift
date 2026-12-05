import AppKit
import XCTest
import TingCore
@testable import Ting

@MainActor
final class LeaderNavigationTests: XCTestCase {
    private func action(_ key: String) -> Item {
        Item(key: key, label: key, action: .url("https://example.com/\(key)"))
    }

    private func controller(_ items: [Item]) -> LeaderController {
        let controller = LeaderController(presentsWindow: false)
        var config = Config()
        config.items = items
        controller.configure(config)
        controller.leaderPressed(at: 1)
        controller.leaderReleased()
        return controller
    }

    private func press(_ code: UInt16, in controller: LeaderController, repeatKey: Bool = false,
                       flags: NSEvent.ModifierFlags = [.numericPad, .function]) {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                    windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                    isARepeat: repeatKey, keyCode: code)!
        // Direct controller delivery, with window presentation disabled; no system events.
        controller.handleKeyDown(event)
    }

    func testArrowSelectionRepeatsAndClampsThenReturnRunsSelection() {
        let items = [action("a"), action("b"), action("c")]
        let controller = controller(items)
        var ran: [Item] = []
        controller.onRun = { ran.append($0) }
        XCTAssertEqual(controller.session.selectedItem, items[0])
        press(126, in: controller)
        XCTAssertEqual(controller.session.selection, 0)
        press(125, in: controller)
        press(125, in: controller, repeatKey: true)
        press(125, in: controller, repeatKey: true)
        XCTAssertEqual(controller.session.selection, 2)
        press(126, in: controller, repeatKey: true)
        press(36, in: controller)
        XCTAssertEqual(ran, [items[1]])
        XCTAssertFalse(controller.isOpen)
    }

    func testGroupsEnterAndReturnToTheirParentSelection() {
        let child = action("c")
        let group = Item(key: "g", label: "Group", action: .group([child]))
        let controller = controller([action("a"), group])
        press(125, in: controller)
        press(124, in: controller)
        XCTAssertEqual(controller.session.path, ["g"])
        XCTAssertEqual(controller.session.selectedItem, child)
        press(123, in: controller)
        XCTAssertEqual(controller.session.path, [])
        XCTAssertEqual(controller.session.selectedItem, group)
        press(36, in: controller)
        XCTAssertEqual(controller.session.path, ["g"])
        var ran: [Item] = []
        controller.onRun = { ran.append($0) }
        press(76, in: controller)
        XCTAssertEqual(ran, [child])
    }

    func testExplicitReturnBindingWinsForBothEnterKeys() {
        for code: UInt16 in [36, 76] {
            let bound = action("return")
            let controller = controller([action("a"), bound])
            var ran: [Item] = []
            controller.onRun = { ran.append($0) }
            press(code, in: controller)
            XCTAssertEqual(ran, [bound])
        }
    }

    func testScheduleShortcutsRequireSelectedRowAndNeverRepeat() throws {
        let item = action("a")
        let group = Item(key: "g", label: "Group", action: .group([item]))
        let controller = LeaderController(presentsWindow: false)
        var config = Config()
        config.items = [group]
        controller.configure(config)
        let now = Date()
        let url = try XCTUnwrap(URL(string: "https://meet.google.com/abc-defg-hij"))
        let event = ScheduleEvent(id: "meeting", calendarID: "work", calendarTitle: "Work", title: "Meeting",
                                  meeting: ScheduleMeetingLink(url: url, platform: .googleMeet),
                                  start: now.addingTimeInterval(-60), end: now.addingTimeInterval(600))
        let glance = ScheduleGlance(events: [event], now: now)
        controller.readScheduleGlance = { glance }
        var joined: [URL] = []
        controller.onJoinMeeting = { joined.append($0.url); return true }
        controller.leaderPressed(at: 1)
        controller.leaderReleased()
        XCTAssertEqual(controller.session.scheduleGlance, glance)

        press(VirtualKey.returnKey, in: controller)
        XCTAssertEqual(controller.session.path, ["g"])
        XCTAssertTrue(joined.isEmpty)
        press(VirtualKey.left, in: controller)
        press(VirtualKey.down, in: controller, flags: .command)
        press(VirtualKey.returnKey, in: controller, repeatKey: true)
        press(VirtualKey.returnKey, in: controller, flags: .shift)
        XCTAssertTrue(joined.isEmpty)
        press(VirtualKey.keypadEnter, in: controller, flags: .numericPad)
        XCTAssertEqual(joined, [url])
        XCTAssertFalse(controller.isOpen)
    }

    func testSectionJumpsWorkInBothLayoutsAndPreserveReturnActions() {
        let now = Date()
        let current = ScheduleEvent(id: "current", calendarID: "work", calendarTitle: "Work", title: "Current",
                                    start: now.addingTimeInterval(-60), end: now.addingTimeInterval(600))
        let next = ScheduleEvent(id: "next", calendarID: "work", calendarTitle: "Work", title: "Next",
                                 start: now.addingTimeInterval(300), end: now.addingTimeInterval(900))
        let glance = ScheduleGlance(events: [current, next], now: now)

        for position in SelectaSchedulePosition.allCases {
            let controller = LeaderController(presentsWindow: false)
            var config = Config()
            config.items = [action("a"), action("b")]
            config.schedule.selectaPosition = position
            controller.configure(config)
            controller.readScheduleGlance = { glance }
            var ran: [Item] = []
            var opened: [String] = []
            controller.onRun = { ran.append($0) }
            controller.onOpenScheduleEvent = { opened.append($0); return true }
            controller.leaderPressed(at: 1)
            controller.leaderReleased()

            XCTAssertEqual(controller.session.selectedItem?.key, "a")
            press(VirtualKey.returnKey, in: controller, flags: [])
            XCTAssertEqual(ran, [config.items[0]])
            XCTAssertTrue(opened.isEmpty)
            XCTAssertFalse(controller.isOpen)

            controller.leaderPressed(at: 2)
            controller.leaderReleased()
            let calendarKey = position == .top ? VirtualKey.up : VirtualKey.down
            let bindingsKey = position == .top ? VirtualKey.down : VirtualKey.up
            press(calendarKey, in: controller, flags: .command)
            XCTAssertEqual(controller.session.selectedScheduleRow?.event.id, current.id)
            press(bindingsKey, in: controller, repeatKey: true, flags: .command)
            XCTAssertEqual(controller.session.selectedScheduleRow?.event.id, current.id)
            press(bindingsKey, in: controller, flags: .command)
            XCTAssertEqual(controller.session.selectedItem?.key, "a")
            press(calendarKey, in: controller, flags: .command)
            press(VirtualKey.down, in: controller)
            XCTAssertEqual(controller.session.selectedScheduleRow?.event.id, next.id)
            press(VirtualKey.returnKey, in: controller, flags: .command)
            XCTAssertEqual(opened, [next.id])
            XCTAssertFalse(controller.isOpen)
        }
    }

    func testSectionJumpLeavesSelectionWhenTargetIsEmptyOrInSubmenu() {
        let group = Item(key: "g", label: "Group", action: .group([action("b"), action("c")]))
        let bindingsOnly = controller([group, action("a")])
        press(VirtualKey.down, in: bindingsOnly)
        press(VirtualKey.down, in: bindingsOnly, flags: .command)
        XCTAssertEqual(bindingsOnly.session.selectedItem?.key, "a")
        press(VirtualKey.up, in: bindingsOnly, flags: .command)
        XCTAssertEqual(bindingsOnly.session.selectedItem?.key, "g")
        press(VirtualKey.returnKey, in: bindingsOnly, flags: [])
        press(VirtualKey.down, in: bindingsOnly)
        press(VirtualKey.up, in: bindingsOnly, flags: .command)
        press(VirtualKey.down, in: bindingsOnly, flags: .command)
        XCTAssertEqual(bindingsOnly.session.path, ["g"])
        XCTAssertEqual(bindingsOnly.session.selectedItem?.key, "c")

        let now = Date()
        let current = ScheduleEvent(id: "current", calendarID: "work", calendarTitle: "Work", title: "Current",
                                    start: now.addingTimeInterval(-60), end: now.addingTimeInterval(600))
        let next = ScheduleEvent(id: "next", calendarID: "work", calendarTitle: "Work", title: "Next",
                                 start: now.addingTimeInterval(300), end: now.addingTimeInterval(900))
        let calendarOnly = controller([])
        calendarOnly.readScheduleGlance = { ScheduleGlance(events: [current, next], now: now) }
        calendarOnly.updateScheduleGlance()
        press(VirtualKey.down, in: calendarOnly)
        press(VirtualKey.up, in: calendarOnly, flags: .command)
        XCTAssertEqual(calendarOnly.session.selectedScheduleRow?.event.id, next.id)
        press(VirtualKey.down, in: calendarOnly, flags: .command)
        XCTAssertEqual(calendarOnly.session.selectedScheduleRow?.event.id, current.id)
    }

    func testReturnJoinsSelectedOverlappingCalendarRow() throws {
        let now = Date()
        let currentURL = try XCTUnwrap(URL(string: "https://meet.google.com/current-room"))
        let nextURL = try XCTUnwrap(URL(string: "https://example.test/next-room"))
        let current = ScheduleEvent(id: "current", calendarID: "work", calendarTitle: "Work", title: "Current",
                                    meeting: ScheduleMeetingLink(url: currentURL, platform: .googleMeet),
                                    start: now.addingTimeInterval(-60), end: now.addingTimeInterval(600))
        let next = ScheduleEvent(id: "next", calendarID: "work", calendarTitle: "Work", title: "Next",
                                 start: now.addingTimeInterval(300), end: now.addingTimeInterval(900), eventURL: nextURL)
        let controller = LeaderController(presentsWindow: false)
        var config = Config()
        config.items = [action("a")]
        controller.configure(config)
        controller.readScheduleGlance = { ScheduleGlance(events: [current, next], now: now) }
        var joined: [URL] = []
        controller.onJoinMeeting = { joined.append($0.url); return true }
        controller.leaderPressed(at: 1)
        controller.leaderReleased()

        press(VirtualKey.down, in: controller, flags: .command)
        press(VirtualKey.down, in: controller)
        press(VirtualKey.returnKey, in: controller)
        XCTAssertEqual(joined, [nextURL])
        XCTAssertFalse(controller.isOpen)
    }

    func testSelectedCalendarRowStaysSelectedAcrossStartAndMinuteChanges() {
        let start = Date()
        let event = ScheduleEvent(id: "meeting", calendarID: "work", calendarTitle: "Work", title: "Meeting",
                                  start: start, end: start.addingTimeInterval(600))
        let controller = controller([action("a")])
        var now = start.addingTimeInterval(-60)
        controller.readScheduleGlance = { ScheduleGlance(events: [event], now: now) }
        controller.updateScheduleGlance()
        press(VirtualKey.down, in: controller, flags: .command)
        XCTAssertEqual(controller.session.selectedScheduleRow?.relativeStart, .upcoming(minutes: 1))

        now = start
        controller.updateScheduleGlance()
        XCTAssertEqual(controller.session.selectedScheduleRow?.id, event.id)
        XCTAssertEqual(controller.session.selectedScheduleRow?.relativeStart, .now)

        now = start.addingTimeInterval(60)
        controller.updateScheduleGlance()
        XCTAssertEqual(controller.session.selectedScheduleRow?.relativeStart, .started(minutes: 1))
    }

    func testExpiredSelectionCannotRetargetOpenOrJoin() throws {
        let start = Date()
        let url = try XCTUnwrap(URL(string: "https://meet.google.com/current-room"))
        let current = ScheduleEvent(id: "current", calendarID: "work", calendarTitle: "Work", title: "Current",
                                    meeting: ScheduleMeetingLink(url: url, platform: .googleMeet),
                                    start: start.addingTimeInterval(-60), end: start.addingTimeInterval(600))
        let next = ScheduleEvent(id: "next", calendarID: "work", calendarTitle: "Work", title: "Next",
                                 start: start, end: start.addingTimeInterval(1_200))
        let controller = controller([action("return")])
        var now = start.addingTimeInterval(-1)
        controller.readScheduleGlance = { ScheduleGlance(events: [current, next], now: now) }
        controller.updateScheduleGlance()
        var joined: [String] = []
        controller.onJoinMeeting = { joined.append($0.eventID); return true }
        controller.onOpenScheduleEvent = { _ in XCTFail("Open retargeted to another event"); return false }
        controller.onRun = { _ in XCTFail("Return fell through to a binding") }
        press(VirtualKey.down, in: controller, flags: .command)
        press(VirtualKey.down, in: controller)
        XCTAssertEqual(controller.session.selectedScheduleRow?.id, next.id)

        now = start
        controller.updateScheduleGlance()
        XCTAssertNil(controller.session.selection)
        press(VirtualKey.returnKey, in: controller, flags: .command)
        press(VirtualKey.returnKey, in: controller)
        XCTAssertTrue(joined.isEmpty)
        XCTAssertTrue(controller.isOpen)

        press(VirtualKey.down, in: controller, flags: .command)
        press(VirtualKey.returnKey, in: controller)
        XCTAssertEqual(joined, [current.id])
    }

    func testCustomScheduleShortcutsOpenAndJoinSelectedRow() throws {
        let now = Date()
        let url = try XCTUnwrap(URL(string: "https://meet.google.com/custom-room"))
        let event = ScheduleEvent(id: "meeting", calendarID: "work", calendarTitle: "Work", title: "Meeting",
                                  meeting: ScheduleMeetingLink(url: url, platform: .googleMeet),
                                  start: now.addingTimeInterval(-60), end: now.addingTimeInterval(600))
        func makeController() -> LeaderController {
            let controller = LeaderController(presentsWindow: false)
            var config = Config()
            config.items = [action("a")]
            config.schedule.openShortcut = Hotkey(string: "option+o")!
            config.schedule.joinShortcut = Hotkey(string: "ctrl+j")!
            config.schedule.openTarget = .calendar
            controller.configure(config)
            XCTAssertEqual(controller.session.scheduleOpenTarget, .calendar)
            controller.readScheduleGlance = { ScheduleGlance(events: [event], now: now) }
            controller.leaderPressed(at: 1)
            controller.leaderReleased()
            press(VirtualKey.down, in: controller, flags: .command)
            return controller
        }

        let opening = makeController()
        let openKey = try XCTUnwrap(KeyCodes.code(for: "o"))
        opening.onOpenScheduleEvent = { _ in false }
        press(openKey, in: opening, flags: .option)
        XCTAssertTrue(opening.isOpen)
        XCTAssertEqual(opening.session.selectedScheduleRow?.id, event.id)
        opening.onOpenScheduleEvent = { $0 == event.id }
        press(openKey, in: opening, flags: .option)
        XCTAssertFalse(opening.isOpen)

        let joining = makeController()
        var joined: [URL] = []
        joining.onJoinMeeting = { joined.append($0.url); return true }
        press(try XCTUnwrap(KeyCodes.code(for: "j")), in: joining, flags: .control)
        XCTAssertEqual(joined, [url])
        XCTAssertFalse(joining.isOpen)
    }

    func testEmptyMenuModifiedArrowsAndRepeatedEnterAreHarmless() {
        let empty = controller([])
        for code: UInt16 in [125, 126, 124, 36, 76] { press(code, in: empty) }
        XCTAssertNil(empty.session.selectedItem)
        XCTAssertTrue(empty.isOpen)
        let controller = controller([action("a"), action("b")])
        for flags: NSEvent.ModifierFlags in [.command, .control, .option, .shift] {
            for code: UInt16 in [123, 124, 125, 126] { press(code, in: controller, flags: flags) }
        }
        press(36, in: controller, repeatKey: true)
        press(124, in: controller)
        XCTAssertEqual(controller.session.selection, 0)
        XCTAssertEqual(controller.session.shakeToken, 0)
        XCTAssertTrue(controller.isOpen)
        press(123, in: controller)
        XCTAssertFalse(controller.isOpen)
    }

    func testReconfigurationKeepsSelectedKeyAndReopeningResetsSelection() {
        let a = action("a"), b = action("b")
        let controller = controller([a, b])
        press(125, in: controller)
        var config = Config()
        config.items = [b, a]
        controller.configure(config)
        XCTAssertEqual(controller.session.selectedItem, b)
        config.items = [a]
        controller.configure(config)
        XCTAssertEqual(controller.session.selectedItem, a)
        controller.close()
        controller.leaderPressed(at: 5)
        XCTAssertEqual(controller.session.selection, 0)
    }
}
