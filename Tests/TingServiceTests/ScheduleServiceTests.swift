import AppKit
import EventKit
import Foundation
import SwiftUI
import XCTest
import TingCore
@testable import Ting

private actor FakeScheduleService: ScheduleServing {
    var data: ScheduleData
    var requestedAccess: ScheduleAccess
    var loads: [[String]?] = []
    private(set) var ranges: [Range<Date>] = []
    var requests = 0

    init(data: ScheduleData, requestedAccess: ScheduleAccess = .fullAccess) {
        self.data = data
        self.requestedAccess = requestedAccess
    }

    func load(from start: Date, to end: Date, calendarIDs: [String]?) async throws -> ScheduleData {
        loads.append(calendarIDs)
        ranges.append(start..<end)
        return data
    }

    func requestAccess() async throws -> ScheduleAccess {
        requests += 1
        data.access = requestedAccess
        return requestedAccess
    }

    func recordedLoads() -> [[String]?] { loads }
    func clearLoads() { loads.removeAll() }
    func replaceEvents(_ events: [ScheduleEvent]) { data.events = events }
    func requestCount() -> Int { requests }
}

@MainActor
final class ScheduleServiceTests: XCTestCase {
    private let calendar = ScheduleCalendarInfo(id: "work", title: "Work", source: "iCloud", colorHex: "FF8800")

    private func event() -> ScheduleEvent {
        let start = Date().addingTimeInterval(3_600)
        return ScheduleEvent(id: "meeting", calendarID: "work", calendarTitle: "Work", calendarColorHex: "FF8800",
                             title: "Planning", location: "Room 1", start: start,
                             end: start.addingTimeInterval(1_800))
    }

    func testModelLoadsSelectedCalendarsAndBuildsPlan() async {
        let service = FakeScheduleService(data: ScheduleData(access: .fullAccess, calendars: [calendar], events: [event()]))
        let model = ScheduleModel(service: service)
        var config = Config()
        config.schedule.calendars = ["work"]
        model.configure(config)
        await model.refresh()

        let loads = await service.recordedLoads()
        XCTAssertEqual(model.access, .fullAccess)
        XCTAssertEqual(model.calendars, [calendar])
        XCTAssertEqual(model.events.map(\.id), ["meeting"])
        XCTAssertEqual(loads, [["work"]])
        XCTAssertTrue(model.calendarIsSelected("work"))
        XCTAssertFalse(model.calendarIsSelected("home"))
    }

    func testRequestAccessReloadsEvents() async {
        let service = FakeScheduleService(data: ScheduleData(access: .notDetermined, calendars: [calendar], events: [event()]))
        let model = ScheduleModel(service: service)
        await model.requestAccess()

        let requests = await service.requestCount()
        let loadCount = await service.recordedLoads().count
        XCTAssertEqual(model.access, .fullAccess)
        XCTAssertEqual(model.events.map(\.id), ["meeting"])
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(loadCount, 1)
    }

    func testOffscreenControllerOwnsNoWindowAndClosesCleanly() async {
        let service = FakeScheduleService(data: ScheduleData(access: .fullAccess, calendars: [calendar]))
        let controller = ScheduleController(model: ScheduleModel(service: service), presentsWindow: false)
        controller.open()
        XCTAssertTrue(controller.isOpen)
        await Task.yield()
        controller.close()
        XCTAssertFalse(controller.isOpen)
    }

    func testOpenScheduleRefreshesWindowOnlyAtDayOrTimeZoneChange() async throws {
        let midnight = Date(timeIntervalSince1970: 86_400)
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = .gmt
        let service = FakeScheduleService(data: ScheduleData(access: .fullAccess, calendars: [calendar]))
        let model = ScheduleModel(service: service)
        let controller = ScheduleController(model: model, presentsWindow: false)
        model.setOpen(true)
        await model.refresh(at: midnight.addingTimeInterval(-120), calendar: gregorian)
        XCTAssertNil(controller.glance(at: midnight)) // Selecta disabled

        let beforeMidnight = midnight.addingTimeInterval(-60)
        await controller.advanceClock(to: beforeMidnight, calendar: gregorian)
        XCTAssertEqual(model.now, beforeMidnight)
        let beforeRanges = await service.ranges
        XCTAssertEqual(beforeRanges.count, 1)

        let afterMidnight = midnight.addingTimeInterval(30)
        await controller.advanceClock(to: afterMidnight, calendar: gregorian)
        let afterRanges = await service.ranges
        XCTAssertEqual(afterRanges.count, 2)
        XCTAssertEqual(afterRanges.last, midnight..<midnight.addingTimeInterval(7 * 86_400))

        gregorian.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 3_600))
        await controller.advanceClock(to: afterMidnight, calendar: gregorian)
        await controller.advanceClock(to: afterMidnight.addingTimeInterval(60), calendar: gregorian)
        let finalRanges = await service.ranges
        XCTAssertEqual(finalRanges.count, 3)
        XCTAssertEqual(finalRanges.last?.lowerBound, midnight.addingTimeInterval(-3_600))
        controller.close()
    }

    func testNavigationStartsAtNextEventAndMovesWithinBounds() async {
        let now = Date()
        let events = [
            ScheduleEvent(id: "past", calendarID: "work", calendarTitle: "Work", title: "Past",
                          start: now.addingTimeInterval(-3_600), end: now.addingTimeInterval(-1_800)),
            ScheduleEvent(id: "next", calendarID: "work", calendarTitle: "Work", title: "Next",
                          start: now.addingTimeInterval(1_800), end: now.addingTimeInterval(3_600)),
            ScheduleEvent(id: "later", calendarID: "work", calendarTitle: "Work", title: "Later",
                          start: now.addingTimeInterval(7_200), end: now.addingTimeInterval(9_000)),
        ]
        let service = FakeScheduleService(data: ScheduleData(access: .fullAccess, calendars: [calendar], events: events))
        let model = ScheduleModel(service: service)
        await model.refresh(at: now)
        XCTAssertEqual(model.selectedEventID, "next")
        model.moveSelection(by: 1)
        XCTAssertEqual(model.selectedEventID, "later")
        model.moveSelection(by: 8)
        XCTAssertEqual(model.selectedEventID, "later")
        model.moveSelection(by: -8)
        XCTAssertEqual(model.selectedEventID, "past")
    }

    func testOpenFromSelectaInMyScheduleSelectsVisibleEventRow() async {
        let now = Date()
        let upcoming = ScheduleEvent(id: "next", calendarID: "work", calendarTitle: "Work", title: "Next",
                                     start: now.addingTimeInterval(60), end: now.addingTimeInterval(1_200))
        let current = ScheduleEvent(id: "current", calendarID: "work", calendarTitle: "Work", title: "Current",
                                    start: now.addingTimeInterval(-60), end: now.addingTimeInterval(600))
        let service = FakeScheduleService(data: ScheduleData(access: .fullAccess, calendars: [calendar], events: [current, upcoming]))
        let model = ScheduleModel(service: service)
        await model.refresh(at: now)
        let controller = ScheduleController(model: model, presentsWindow: false) { _ in
            XCTFail("should not open Calendar"); return false
        }
        var config = Config()
        config.schedule.showInSelecta = true
        controller.configure(config)

        XCTAssertFalse(controller.openFromSelecta(eventID: "missing", at: now))
        XCTAssertFalse(controller.isOpen)
        XCTAssertEqual(model.selectedEventID, current.id)
        XCTAssertTrue(controller.openFromSelecta(eventID: upcoming.id, at: now))
        XCTAssertTrue(controller.isOpen)
        XCTAssertEqual(model.selectedEventID, upcoming.id)
        controller.close()
    }

    func testOpenFromSelectaInCalendarOpensEventKitItem() async throws {
        let now = Date()
        let start = now.addingTimeInterval(300)
        let event = ScheduleEvent(id: "review", calendarID: "work", calendarTitle: "Work", title: "Review",
                                  start: start, end: start.addingTimeInterval(1_800), calendarItemID: "item-1")
        let unlinked = ScheduleEvent(id: "unlinked", calendarID: "work", calendarTitle: "Work", title: "Unlinked",
                                     start: now.addingTimeInterval(-60), end: now.addingTimeInterval(1_800))
        let service = FakeScheduleService(data: ScheduleData(access: .fullAccess, calendars: [calendar],
                                                             events: [event, unlinked]))
        let model = ScheduleModel(service: service)
        await model.refresh()
        var opened: [URL] = []
        var result = true
        let controller = ScheduleController(model: model, presentsWindow: false) { opened.append($0); return result }
        var config = Config()
        config.schedule.showInSelecta = true
        config.schedule.openTarget = .calendar
        controller.configure(config)

        XCTAssertTrue(controller.openFromSelecta(eventID: "review", at: now))
        XCTAssertEqual(opened, [try XCTUnwrap(URL(string: "ical://ekevent/item-1"))])
        XCTAssertFalse(controller.isOpen)
        XCTAssertFalse(controller.openFromSelecta(eventID: "unlinked", at: now))
        XCTAssertFalse(controller.openFromSelecta(eventID: "missing", at: now))
        XCTAssertFalse(controller.openFromSelecta(eventID: "review", at: start.addingTimeInterval(1_800)))

        result = false
        XCTAssertFalse(controller.openFromSelecta(eventID: "review", at: now))
        XCTAssertEqual(opened.count, 2)
        XCTAssertFalse(controller.isOpen)
    }

    func testNavigationStopsAtEachDayCopyOfMultiDayEvent() async {
        let now = Date()
        let calendar = Calendar.autoupdatingCurrent
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
        let events = [
            ScheduleEvent(id: "trip", calendarID: "work", calendarTitle: "Work", title: "Trip",
                          start: today, end: calendar.date(byAdding: .day, value: 2, to: today)!, isAllDay: true),
            ScheduleEvent(id: "flight", calendarID: "work", calendarTitle: "Work", title: "Flight",
                          start: tomorrow.addingTimeInterval(3_600), end: tomorrow.addingTimeInterval(7_200)),
        ]
        let service = FakeScheduleService(data: ScheduleData(access: .fullAccess, calendars: [self.calendar], events: events))
        let model = ScheduleModel(service: service)
        await model.refresh(at: now)
        XCTAssertEqual(model.navigableRows.map(\.event.id), ["trip", "trip", "flight"])
        XCTAssertEqual(model.selectedEventID, "trip")
        model.moveSelection(by: 1)
        XCTAssertEqual(model.selectedEventID, "trip")
        model.moveSelection(by: 1)
        XCTAssertEqual(model.selectedEventID, "flight")
    }

    func testJoinOpensKnownMeetingAndClosesPanel() async throws {
        let url = try XCTUnwrap(URL(string: "https://meet.google.com/abc-defg-hij"))
        let meeting = ScheduleMeetingLink(url: url, platform: .googleMeet)
        let start = Date().addingTimeInterval(1_800)
        let event = ScheduleEvent(id: "join", calendarID: "work", calendarTitle: "Work", title: "Daily",
                                  meeting: meeting, start: start, end: start.addingTimeInterval(1_800))
        let service = FakeScheduleService(data: ScheduleData(access: .fullAccess, calendars: [calendar], events: [event]))
        let model = ScheduleModel(service: service)
        await model.refresh()
        var opened: [URL] = []
        let controller = ScheduleController(model: model, presentsWindow: false) { opened.append($0); return true }
        model.setOpen(true)
        controller.join()
        XCTAssertEqual(opened, [url])
        XCTAssertFalse(controller.isOpen)
    }

    func testJoinWithoutLinkKeepsPanelOpenAndShowsMessage() async {
        let service = FakeScheduleService(data: ScheduleData(access: .fullAccess, calendars: [calendar], events: [event()]))
        let model = ScheduleModel(service: service)
        await model.refresh()
        let controller = ScheduleController(model: model, presentsWindow: false) { _ in XCTFail("should not open"); return false }
        model.setOpen(true)
        controller.join()
        XCTAssertTrue(controller.isOpen)
        XCTAssertEqual(model.message, "No meeting link found in Planning.")
    }

    func testSelectaGlanceUsesOptedInFreshSelectedDataAndRevalidatesJoin() async throws {
        let now = Date()
        let url = try XCTUnwrap(URL(string: "https://meet.google.com/abc-defg-hij"))
        let event = ScheduleEvent(id: "join", calendarID: "work", calendarTitle: "Work", title: "Daily",
                                  meeting: ScheduleMeetingLink(url: url, platform: .googleMeet),
                                  start: now.addingTimeInterval(-840), end: now.addingTimeInterval(960))
        let service = FakeScheduleService(data: ScheduleData(access: .fullAccess, calendars: [calendar], events: [event]))
        let model = ScheduleModel(service: service)
        var opened: [URL] = []
        let controller = ScheduleController(model: model, presentsWindow: false) { opened.append($0); return true }
        var config = Config()
        await model.refresh(at: now)
        XCTAssertNil(controller.glance(at: now))
        config.schedule.showInSelecta = true
        controller.configure(config)
        let target = try XCTUnwrap(controller.glance(at: now)?.join)
        XCTAssertTrue(controller.joinFromSelecta(target, at: now))
        XCTAssertEqual(controller.glance(at: now.addingTimeInterval(59))?.current?.id, event.id)
        XCTAssertFalse(controller.joinFromSelecta(target, at: now.addingTimeInterval(60)))
        config.schedule.selectaCurrentPercent = .threeQuarters
        controller.configure(config)
        XCTAssertEqual(controller.glance(at: now.addingTimeInterval(301))?.current?.id, event.id)
        XCTAssertFalse(controller.joinFromSelecta(target, at: now.addingTimeInterval(510)))
        XCTAssertNil(controller.glance(at: now.addingTimeInterval(7 * 86_400)))
        config.schedule.calendars = []
        controller.configure(config)
        XCTAssertNil(controller.glance(at: now))
        XCTAssertFalse(controller.joinFromSelecta(target, at: now))
        XCTAssertEqual(opened, [url])
        let requests = await service.requestCount()
        XCTAssertEqual(requests, 0)
    }

    func testCalendarChangeKeepsRowsButBlocksActionsUntilDebouncedReload() async throws {
        let now = Date()
        let oldURL = try XCTUnwrap(URL(string: "https://meet.google.com/old-room"))
        let newURL = try XCTUnwrap(URL(string: "https://meet.google.com/new-room"))
        let event = ScheduleEvent(id: "meeting", calendarID: "work", calendarTitle: "Work", title: "Planning",
                                  meeting: ScheduleMeetingLink(url: oldURL, platform: .googleMeet),
                                  start: now.addingTimeInterval(-60), end: now.addingTimeInterval(600), calendarItemID: "item-1")
        let service = FakeScheduleService(data: ScheduleData(access: .fullAccess, calendars: [calendar], events: [event]))
        let model = ScheduleModel(service: service)
        await model.refresh(at: now)
        var opened: [URL] = []
        let controller = ScheduleController(model: model, presentsWindow: false) { opened.append($0); return true }
        var config = Config()
        config.schedule.showInSelecta = true
        config.schedule.openTarget = .calendar
        controller.configure(config)
        let initialRefresh = expectation(description: "initial Selecta refresh")
        controller.onGlanceChanged = { initialRefresh.fulfill() }
        await fulfillment(of: [initialRefresh], timeout: 3)
        await service.clearLoads()

        let oldJoin = try XCTUnwrap(controller.glance(at: now)?.join)
        var updated = event
        updated.meeting = ScheduleMeetingLink(url: newURL, platform: .googleMeet)
        await service.replaceEvents([updated])
        let changeRefresh = expectation(description: "debounced Selecta refresh")
        controller.onGlanceChanged = { changeRefresh.fulfill() }
        for _ in 0..<3 { NotificationCenter.default.post(name: .EKEventStoreChanged, object: nil) }
        XCTAssertEqual(controller.glance(at: now)?.current, event)
        XCTAssertFalse(controller.joinFromSelecta(oldJoin, at: now))
        XCTAssertFalse(controller.openFromSelecta(eventID: event.id, at: now))
        controller.join()
        XCTAssertTrue(opened.isEmpty)

        await fulfillment(of: [changeRefresh], timeout: 3)
        let loadCount = await service.recordedLoads().count
        XCTAssertEqual(loadCount, 1)
        XCTAssertFalse(controller.joinFromSelecta(oldJoin, at: now))
        let freshJoin = try XCTUnwrap(controller.glance(at: now)?.join)
        XCTAssertTrue(controller.joinFromSelecta(freshJoin, at: now))
        XCTAssertTrue(controller.openFromSelecta(eventID: event.id, at: now))
        XCTAssertEqual(opened, [newURL, try XCTUnwrap(updated.calendarURL)])
    }

    func testOnlyExplicitAcceptedAndTentativeResponsesGetBadges() {
        XCTAssertEqual(EventKitScheduleService.response(for: .accepted), .accepted)
        XCTAssertEqual(EventKitScheduleService.response(for: .tentative), .tentative)
        XCTAssertNil(EventKitScheduleService.response(for: .pending))
        XCTAssertNil(EventKitScheduleService.response(for: .declined))
        XCTAssertNil(EventKitScheduleService.response(for: nil))
    }

    #if DEBUG
    func testMockCalendarShowsOverlappingEventsWithoutCalendarAccess() async throws {
        XCTAssertNil(SchedulePreview.service(environment: [:]))
        XCTAssertNotNil(SchedulePreview.service(environment: ["TING_MOCK_CALENDAR": "1"]))
        let now = Date(timeIntervalSince1970: 43_200)
        let service = MockScheduleService(startedAt: now)
        let data = try await service.load(from: now.addingTimeInterval(-600), to: now.addingTimeInterval(3_600),
                                          calendarIDs: nil)
        XCTAssertEqual(data.access, .fullAccess)
        XCTAssertEqual(data.events.map(\.title), ["Design review", "Workshop", "Team sync", "Writing block"])
        let glance = ScheduleGlance(events: data.events, now: now)
        XCTAssertEqual(glance.current?.title, "Design review")
        XCTAssertEqual(glance.next?.title, "Team sync")
        XCTAssertEqual(glance.current?.rsvp, .accepted)
        XCTAssertEqual(glance.next?.rsvp, .tentative)
        XCTAssertEqual(glance.current?.calendarColorHex, "579BFF")
        XCTAssertEqual(glance.next?.calendarColorHex, "B186F4")
        let link = try XCTUnwrap(glance.join?.url)
        XCTAssertEqual(link.host, "example.invalid")
        XCTAssertTrue(SchedulePreview.simulateOpen(link))
        XCTAssertNotNil(glance.next?.calendarURL)
        XCTAssertNil(glance.next?.meeting)
        XCTAssertEqual(glance.next?.selectaJoinURL?.host, "example.invalid")
        let noEvents = try await service.load(from: now, to: now.addingTimeInterval(3_600), calendarIDs: [])
        XCTAssertTrue(noEvents.events.isEmpty)
        let selected = try await service.load(from: now, to: now.addingTimeInterval(3_600),
                                              calendarIDs: ["preview-personal"])
        XCTAssertEqual(selected.events.map { $0.title }, ["Workshop", "Team sync"])
    }
    #endif

    func testStatusMenuIncludesSchedule() {
        let model = AppModel(presentsWindows: false)
        let controller = StatusItemController(model: model, makesStatusItem: false, openSettings: {}, openWelcome: {})
        let menu = NSMenu()
        controller.menuNeedsUpdate(menu)
        XCTAssertNotNil(menu.items.first { $0.title == "Open My Schedule" })
    }

    func testScheduleViewRendersOffscreen() async throws {
        _ = NSApplication.shared
        let now = Date()
        let meeting = ScheduleEvent(id: "meeting", calendarID: "work", calendarTitle: "Work",
                                    calendarColorHex: "FF8800", title: "Planning", location: "Room 1",
                                    start: now.addingTimeInterval(1_800), end: now.addingTimeInterval(5_400))
        let service = FakeScheduleService(data: ScheduleData(access: .fullAccess, calendars: [calendar], events: [meeting]))
        let model = ScheduleModel(service: service)
        await model.refresh(at: now)
        let hosting = scheduleHosting(model)
        let size = NSSize(width: SchedulePanel.width, height: 620)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertLessThanOrEqual(hosting.fittingSize.width, size.width)
        XCTAssertLessThanOrEqual(hosting.fittingSize.height, size.height)
        if let path = ProcessInfo.processInfo.environment["TING_SCHEDULE_PREVIEW_DIR"] {
            try save(hosting, at: URL(fileURLWithPath: path).appendingPathComponent("schedule.png"))
        }
    }

    func testJoinableScheduleViewRendersOffscreen() async throws {
        _ = NSApplication.shared
        let now = Date()
        let meetURL = try XCTUnwrap(URL(string: "https://meet.google.com/abc-defg-hij"))
        let events = [
            ScheduleEvent(id: "standup", calendarID: "work", calendarTitle: "Work",
                          calendarColorHex: "4285F4", title: "Daily standup", location: "Remote",
                          meeting: ScheduleMeetingLink(url: meetURL, platform: .googleMeet),
                          start: now.addingTimeInterval(1_800), end: now.addingTimeInterval(3_600)),
            ScheduleEvent(id: "lunch", calendarID: "work", calendarTitle: "Work",
                          calendarColorHex: "FF8800", title: "Lunch", location: "Cafe",
                          start: now.addingTimeInterval(7_200), end: now.addingTimeInterval(10_800)),
        ]
        let service = FakeScheduleService(data: ScheduleData(access: .fullAccess, calendars: [calendar], events: events))
        let model = ScheduleModel(service: service)
        await model.refresh(at: now)
        let hosting = scheduleHosting(model)
        hosting.frame = NSRect(x: 0, y: 0, width: SchedulePanel.width, height: 620)
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(model.selectedEventID, "standup")
        if let path = ProcessInfo.processInfo.environment["TING_SCHEDULE_NAV_PREVIEW_DIR"] {
            try save(hosting, at: URL(fileURLWithPath: path).appendingPathComponent("schedule-navigation.png"))
        }
    }

    private func scheduleHosting(_ model: ScheduleModel) -> NSHostingView<ScheduleView> {
        NSHostingView(rootView: ScheduleView(model: model, onRefresh: {}, onRequestAccess: {},
                                             onOpenPrivacy: {}, onSelect: { model.select($0) },
                                             onJoin: { _ in }, onOpenSettings: {}))
    }

    private func save(_ hosting: NSHostingView<ScheduleView>, at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: url)
    }
}
