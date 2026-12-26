import AppKit
import EventKit
import Foundation
import SwiftUI
import XCTest
import BobukSystem
import BobukUI
import TingCore
@testable import Ting

private actor FakeScheduleService: ScheduleServing {
    var data: ScheduleData
    var requestedAccess: ScheduleAccess
    var loads: [[String]?] = []
    var meetingHostLoads: [[ScheduleMeetingHost]] = []
    private(set) var ranges: [Range<Date>] = []
    var requests = 0
    private var nextLoadError: (any Error)?

    init(data: ScheduleData, requestedAccess: ScheduleAccess = .fullAccess) {
        self.data = data
        self.requestedAccess = requestedAccess
    }

    func load(from start: Date, to end: Date, calendarIDs: [String]?, meetingHosts: [ScheduleMeetingHost]) async throws -> ScheduleData {
        loads.append(calendarIDs)
        meetingHostLoads.append(meetingHosts)
        ranges.append(start..<end)
        if let nextLoadError {
            self.nextLoadError = nil
            throw nextLoadError
        }
        return data
    }

    func requestAccess() async throws -> ScheduleAccess {
        requests += 1
        data.access = requestedAccess
        return requestedAccess
    }

    func recordedLoads() -> [[String]?] { loads }
    func recordedMeetingHosts() -> [[ScheduleMeetingHost]] { meetingHostLoads }
    func clearLoads() { loads.removeAll() }
    func failNextLoad(with error: any Error) { nextLoadError = error }
    func replaceEvents(_ events: [ScheduleEvent]) { data.events = events }
    func requestCount() -> Int { requests }
}

/// Answers each read only when the test says so, with the events of the read's range.
private actor HeldScheduleService: ScheduleServing {
    private let calendars: [ScheduleCalendarInfo]
    private var events: [ScheduleEvent]
    private var access = ScheduleAccess.fullAccess
    private var held = false
    private var reads: [(range: Range<Date>, answer: CheckedContinuation<Void, any Error>)] = []

    init(calendars: [ScheduleCalendarInfo], events: [ScheduleEvent]) {
        self.calendars = calendars
        self.events = events
    }

    var waiting: Int { reads.count }
    func hold() { held = true }
    func release() { held = false }
    func replace(_ events: [ScheduleEvent]) { self.events = events }
    func setAccess(_ access: ScheduleAccess) { self.access = access }

    func answer(_ range: Range<Date>, failure: (any Error)? = nil, file: StaticString = #filePath, line: UInt = #line) {
        guard let index = reads.firstIndex(where: { $0.range == range }) else {
            return XCTFail("no read of \(range), only \(reads.map(\.range))", file: file, line: line)
        }
        let read = reads.remove(at: index)
        if let failure { read.answer.resume(throwing: failure) } else { read.answer.resume() }
    }

    func load(from start: Date, to end: Date, calendarIDs: [String]?, meetingHosts: [ScheduleMeetingHost]) async throws -> ScheduleData {
        // The calendar as it is when the read begins, as EventKit gives it.
        let data = ScheduleData(access: access, calendars: calendars,
                                events: access.canRead ? events.filter { $0.end > start && $0.start < end } : [])
        if held { try await withCheckedThrowingContinuation { reads.append((start..<end, $0)) } }
        return data
    }

    func requestAccess() async throws -> ScheduleAccess { access }
}

@MainActor
final class ScheduleServiceTests: XCTestCase {
    private let calendar = ScheduleCalendarInfo(id: "work", title: "Work", source: "iCloud", colorHex: "FF8800")

    /// A start later today, whenever the test runs: Week does not show the next week.
    private static func soon() -> Date {
        let now = Date()
        return now.addingTimeInterval(min(1_800, ScheduleDates.day(1, after: now, calendar: .autoupdatingCurrent).timeIntervalSince(now) / 2))
    }

    private func event() -> ScheduleEvent {
        let start = Self.soon()
        return ScheduleEvent(id: "meeting", calendarID: "work", calendarTitle: "Work", calendarColorHex: "FF8800",
                             title: "Planning", location: "Room 1", start: start,
                             end: start.addingTimeInterval(1_800))
    }

    func testModelLoadsSelectedCalendarsAndBuildsPlan() async throws {
        let host = try XCTUnwrap(ScheduleMeetingHost(host: "https://VC.Company.com/c/123", platform: .trueConf))
        let expectedHost = try XCTUnwrap(ScheduleMeetingHost(host: "vc.company.com", platform: .trueConf))
        let service = FakeScheduleService(data: ScheduleData(access: .fullAccess, calendars: [calendar], events: [event()]))
        let model = ScheduleModel(service: service)
        var config = Config()
        config.schedule.calendars = ["work"]
        config.schedule.meetingHosts = [host]
        model.configure(config)
        await model.refresh()

        let loads = await service.recordedLoads()
        let hostLoads = await service.recordedMeetingHosts()
        XCTAssertEqual(model.access, .fullAccess)
        XCTAssertEqual(model.calendars, [calendar])
        XCTAssertEqual(model.events.map(\.id), ["meeting"])
        XCTAssertEqual(loads, [["work"]])
        XCTAssertEqual(hostLoads, [[expectedHost]])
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

    func testDraggingOnlyTheBottomEdgeKeepsTheStandardWidthAfterZoomReset() throws {
        _ = NSApplication.shared
        let suiteName = "ting.schedule.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let previous = PanelTextScale.ting.value
        let previousSave = PanelTextScale.save
        defer { PanelTextScale.ting.value = previous; PanelTextScale.save = previousSave }
        PanelTextScale.save = { _ in }
        PanelTextScale.ting.value = 2

        let service = FakeScheduleService(data: ScheduleData(access: .fullAccess, calendars: [calendar]))
        let controller = ScheduleController(model: ScheduleModel(service: service), presentsWindow: false, defaults: defaults)
        let screen = NSRect(x: 0, y: 0, width: 3_000, height: 2_000)
        let panel = controller.makePanel()
        controller.place(panel, in: screen)
        XCTAssertEqual(panel.frame.size, CGSize(width: 1_200, height: 680))
        XCTAssertNil(defaults.array(forKey: "scheduleCardSize"))

        NotificationCenter.default.post(name: NSWindow.willStartLiveResizeNotification, object: panel)
        var frame = panel.frame
        frame.size.height = 800
        panel.setFrame(frame, display: false)
        NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: panel)
        XCTAssertEqual(defaults.array(forKey: "scheduleCardSize") as? [Double], [600, 800])

        PanelTextScale.ting.value = 1
        controller.open()
        controller.close()
        controller.place(panel, in: screen)
        XCTAssertEqual(panel.frame.size, CGSize(width: 600, height: 800))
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
        model.perform(.show(.day)) // The day is inside selecta's seven days, so each refresh is one read.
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

    func testOpenScheduleRetriesFailedMidnightRefreshOnNextTick() async {
        let midnight = Date(timeIntervalSince1970: 86_400)
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = .gmt
        let service = FakeScheduleService(data: ScheduleData(access: .fullAccess, calendars: [calendar]))
        let model = ScheduleModel(service: service)
        let controller = ScheduleController(model: model, presentsWindow: false)
        model.perform(.show(.day)) // The day is inside selecta's seven days, so each refresh is one read.
        model.setOpen(true)
        defer { controller.close() }
        await model.refresh(at: midnight.addingTimeInterval(-60), calendar: gregorian)

        await service.failNextLoad(with: CocoaError(.fileReadUnknown))
        await controller.advanceClock(to: midnight, calendar: gregorian)
        XCTAssertNotNil(model.error)
        XCTAssertFalse(model.isLoading)

        await controller.advanceClock(to: midnight.addingTimeInterval(60), calendar: gregorian)
        XCTAssertNil(model.error)
        await controller.advanceClock(to: midnight.addingTimeInterval(120), calendar: gregorian)
        let ranges = await service.ranges
        let newRange = midnight..<midnight.addingTimeInterval(7 * 86_400)
        XCTAssertEqual(Array(ranges.dropFirst()), [newRange, newRange])
    }

    func testNavigationStartsAtNextEventAndMovesWithinBounds() async {
        let now = Calendar.autoupdatingCurrent.date(bySettingHour: 12, minute: 0, second: 0, of: Date()) ?? Date()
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
        let controller = ScheduleController(model: model, presentsWindow: false, openURL: { _ in
            XCTFail("should not open Calendar"); return false
        })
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
        let controller = ScheduleController(model: model, presentsWindow: false, openURL: { opened.append($0); return result })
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
        let calendar = Calendar.autoupdatingCurrent
        // The first day of a week, so that Week shows both days.
        let now = ScheduleDates.range(of: .week, containing: Date(), calendar: calendar).lowerBound.addingTimeInterval(1_800)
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
        let start = Self.soon()
        let event = ScheduleEvent(id: "join", calendarID: "work", calendarTitle: "Work", title: "Daily",
                                  meeting: meeting, start: start, end: start.addingTimeInterval(1_800))
        let service = FakeScheduleService(data: ScheduleData(access: .fullAccess, calendars: [calendar], events: [event]))
        let model = ScheduleModel(service: service)
        await model.refresh()
        var opened: [URL] = []
        let controller = ScheduleController(model: model, presentsWindow: false, openURL: { opened.append($0); return true })
        model.setOpen(true)
        controller.join()
        XCTAssertEqual(opened, [url])
        XCTAssertFalse(controller.isOpen)
    }

    func testJoinWithoutLinkKeepsPanelOpenAndShowsMessage() async {
        let service = FakeScheduleService(data: ScheduleData(access: .fullAccess, calendars: [calendar], events: [event()]))
        let model = ScheduleModel(service: service)
        await model.refresh()
        let controller = ScheduleController(model: model, presentsWindow: false, openURL: { _ in XCTFail("should not open"); return false })
        model.setOpen(true)
        controller.join()
        XCTAssertTrue(controller.isOpen)
        XCTAssertEqual(model.message, "No meeting link found in Planning.")
    }

    func testJoinTrueConfPrefersAppAndFallsBackToBrowser() async throws {
        let webURL = try XCTUnwrap(URL(string: "https://tc3.vc.company.com/c/4159093693"))
        let expectedAppURL = try XCTUnwrap(ScheduleMeetingPlatform.trueConf.appURL(for: webURL))
        let start = Self.soon()
        let meetingEvent = ScheduleEvent(
            id: "trueconf", calendarID: "work", calendarTitle: "Work", title: "Weekly Sync",
            meeting: ScheduleMeetingLink(url: webURL, platform: .trueConf),
            start: start, end: start.addingTimeInterval(1_800))

        func runJoin(for event: ScheduleEvent,
                     canOpen: @escaping ScheduleController.CanOpenAppURL,
                     open: @escaping ScheduleController.OpenURL) async -> Bool {
            let service = FakeScheduleService(data: ScheduleData(access: .fullAccess, calendars: [calendar], events: [event]))
            let model = ScheduleModel(service: service)
            await model.refresh()
            let controller = ScheduleController(model: model, presentsWindow: false,
                                                canOpenAppURL: canOpen, openURL: open)
            model.setOpen(true)
            controller.join()
            return controller.isOpen
        }

        // 1. Opens deep link when TrueConf client handles trueconf: URLs.
        var checked: [URL] = []
        var opened: [URL] = []
        var stillOpen = await runJoin(for: meetingEvent,
                                      canOpen: { checked.append($0); return true },
                                      open: { opened.append($0); return true })
        XCTAssertEqual(checked, [expectedAppURL])
        XCTAssertEqual(opened, [expectedAppURL])
        XCTAssertFalse(stillOpen)

        // 2. Opens original web URL when TrueConf client is not installed.
        opened = []
        stillOpen = await runJoin(for: meetingEvent,
                                  canOpen: { _ in false },
                                  open: { opened.append($0); return true })
        XCTAssertEqual(opened, [webURL])
        XCTAssertFalse(stillOpen)

        // 3. Falls back to web URL when opening deep link fails.
        opened = []
        stillOpen = await runJoin(for: meetingEvent,
                                  canOpen: { _ in true },
                                  open: { url in
                                      opened.append(url)
                                      return url == webURL
                                  })
        XCTAssertEqual(opened, [expectedAppURL, webURL])
        XCTAssertFalse(stillOpen)

        // 4. Opens /webrtc/<id> links directly in browser without checking app handler.
        let webrtcURL = try XCTUnwrap(URL(string: "https://tc3.vc.company.com/webrtc/4159093693"))
        let webrtcEvent = ScheduleEvent(
            id: "webrtc", calendarID: "work", calendarTitle: "Work", title: "WebRTC Sync",
            meeting: ScheduleMeetingLink(url: webrtcURL, platform: .trueConf),
            start: start, end: start.addingTimeInterval(1_800))
        opened = []
        stillOpen = await runJoin(for: webrtcEvent,
                                  canOpen: { _ in
                                      XCTFail("should not check app handler for webrtc links")
                                      return false
                                  },
                                  open: { opened.append($0); return true })
        XCTAssertEqual(opened, [webrtcURL])
        XCTAssertFalse(stillOpen)
    }

    func testJoinFromSelectaPrefersNativeAppAndFallsBackToBrowser() async throws {
        let now = Date()
        let webURL = try XCTUnwrap(URL(string: "https://vc.company.com/c/4159093693"))
        let expectedAppURL = try XCTUnwrap(ScheduleMeetingPlatform.trueConf.appURL(for: webURL))
        let tcEvent = ScheduleEvent(
            id: "trueconf", calendarID: "work", calendarTitle: "Work", title: "Weekly Sync",
            meeting: ScheduleMeetingLink(url: webURL, platform: .trueConf),
            start: now.addingTimeInterval(-60), end: now.addingTimeInterval(600))

        func runSelectaJoin(for event: ScheduleEvent,
                            canOpen: @escaping ScheduleController.CanOpenAppURL,
                            open: @escaping ScheduleController.OpenURL) async throws -> Bool {
            let service = FakeScheduleService(data: ScheduleData(access: .fullAccess, calendars: [calendar], events: [event]))
            let model = ScheduleModel(service: service)
            await model.refresh(at: now)
            let controller = ScheduleController(model: model, presentsWindow: false,
                                                canOpenAppURL: canOpen, openURL: open)
            var config = Config()
            config.schedule.showInSelecta = true
            controller.configure(config)
            let target = try XCTUnwrap(controller.glance(at: now)?.join)
            return controller.joinFromSelecta(target, at: now)
        }

        // 1. Opens native app deep link when registered.
        var checked: [URL] = []
        var opened: [URL] = []
        var ok = try await runSelectaJoin(for: tcEvent,
                                          canOpen: { checked.append($0); return true },
                                          open: { opened.append($0); return true })
        XCTAssertTrue(ok)
        XCTAssertEqual(checked, [expectedAppURL])
        XCTAssertEqual(opened, [expectedAppURL])

        // 2. Falls back to web URL when app is not installed.
        opened = []
        ok = try await runSelectaJoin(for: tcEvent,
                                      canOpen: { _ in false },
                                      open: { opened.append($0); return true })
        XCTAssertTrue(ok)
        XCTAssertEqual(opened, [webURL])

        // 3. Falls back to web URL when launching native app fails.
        opened = []
        ok = try await runSelectaJoin(for: tcEvent,
                                      canOpen: { _ in true },
                                      open: { url in
                                          opened.append(url)
                                          return url == webURL
                                      })
        XCTAssertTrue(ok)
        XCTAssertEqual(opened, [expectedAppURL, webURL])

        // 4. Fallback web URL and /webrtc/<id> do not check app handler.
        let webrtcURL = try XCTUnwrap(URL(string: "https://vc.company.com/webrtc/4159093693"))
        let webrtcEvent = ScheduleEvent(
            id: "webrtc", calendarID: "work", calendarTitle: "Work", title: "WebRTC Sync",
            meeting: ScheduleMeetingLink(url: webrtcURL, platform: .trueConf),
            start: now.addingTimeInterval(-60), end: now.addingTimeInterval(600))
        opened = []
        ok = try await runSelectaJoin(for: webrtcEvent,
                                      canOpen: { _ in XCTFail("should not check app handler for webrtc"); return false },
                                      open: { opened.append($0); return true })
        XCTAssertTrue(ok)
        XCTAssertEqual(opened, [webrtcURL])

        let fallbackURL = try XCTUnwrap(URL(string: "https://example.test/room"))
        let fallbackEvent = ScheduleEvent(
            id: "fallback", calendarID: "work", calendarTitle: "Work", title: "External",
            start: now.addingTimeInterval(-60), end: now.addingTimeInterval(600), eventURL: fallbackURL)
        opened = []
        ok = try await runSelectaJoin(for: fallbackEvent,
                                      canOpen: { _ in XCTFail("should not check app handler for fallback web link"); return false },
                                      open: { opened.append($0); return true })
        XCTAssertTrue(ok)
        XCTAssertEqual(opened, [fallbackURL])

        // 5. Stale snapshot refuses Selecta join without calling app handler or opener.
        // 6. Changing meetingHosts invalidates the Selecta glance cache.
        let service = FakeScheduleService(data: ScheduleData(access: .fullAccess, calendars: [calendar], events: [tcEvent]))
        let model = ScheduleModel(service: service)
        await model.refresh(at: now)
        let controller = ScheduleController(
            model: model, presentsWindow: false,
            canOpenAppURL: { _ in XCTFail("should not check app handler while stale"); return false },
            openURL: { _ in XCTFail("should not open while stale"); return false })
        var config = Config()
        config.schedule.showInSelecta = true
        controller.configure(config)
        let target = try XCTUnwrap(controller.glance(at: now)?.join)
        NotificationCenter.default.post(name: .EKEventStoreChanged, object: nil)
        XCTAssertFalse(controller.joinFromSelecta(target, at: now))

        await model.refresh(at: now)
        XCTAssertNotNil(controller.glance(at: now))
        config.schedule.meetingHosts = [try XCTUnwrap(ScheduleMeetingHost(host: "vc.company.com", platform: .trueConf))]
        controller.configure(config)
        XCTAssertNil(controller.glance(at: now))
    }

    func testAppModelAddsAndRemovesMeetingHosts() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ting-schedule-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ConfigStore(url: dir.appendingPathComponent("config.json"))
        let service = FakeScheduleService(data: ScheduleData(access: .fullAccess, calendars: [calendar]))
        let model = AppModel(presentsWindows: false, store: store, scheduleService: service)

        XCTAssertTrue(model.addScheduleMeetingHost("https://VC.Company.com:8443/c/123", platform: .trueConf))
        XCTAssertTrue(model.addScheduleMeetingHost("*.vc.company.com", platform: .trueConf))
        XCTAssertTrue(model.addScheduleMeetingHost("meet.company.com", platform: .jitsi))
        XCTAssertFalse(model.addScheduleMeetingHost("not a host", platform: .trueConf))
        let expectedVC = try XCTUnwrap(ScheduleMeetingHost(host: "vc.company.com", platform: .trueConf))
        let expectedVCWildcard = try XCTUnwrap(ScheduleMeetingHost(host: "*.vc.company.com", platform: .trueConf))
        let expectedJitsi = try XCTUnwrap(ScheduleMeetingHost(host: "meet.company.com", platform: .jitsi))
        XCTAssertEqual(model.config.schedule.meetingHosts, [expectedVCWildcard, expectedJitsi, expectedVC])
        XCTAssertEqual(model.schedule.model.meetingHosts, [expectedVCWildcard, expectedJitsi, expectedVC])

        // Re-adding an existing host updates its mapped platform instead of duplicating it.
        XCTAssertTrue(model.addScheduleMeetingHost("meet.company.com", platform: .webex))
        let updatedMeet = try XCTUnwrap(ScheduleMeetingHost(host: "meet.company.com", platform: .webex))
        XCTAssertEqual(model.config.schedule.meetingHosts, [expectedVCWildcard, updatedMeet, expectedVC])

        model.removeScheduleMeetingHost("vc.company.com")
        model.removeScheduleMeetingHost("*.vc.company.com")
        model.removeScheduleMeetingHost("meet.company.com")
        XCTAssertTrue(model.config.schedule.meetingHosts.isEmpty)
        XCTAssertTrue(model.schedule.model.meetingHosts.isEmpty)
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
        let controller = ScheduleController(model: model, presentsWindow: false, openURL: { opened.append($0); return true })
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
        let controller = ScheduleController(model: model, presentsWindow: false, openURL: { opened.append($0); return true })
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

    func testEveryExplicitStatusOfTheCurrentParticipantIsMapped() {
        XCTAssertEqual(EventKitScheduleService.response(for: .accepted), .accepted)
        XCTAssertEqual(EventKitScheduleService.response(for: .tentative), .tentative)
        XCTAssertEqual(EventKitScheduleService.response(for: .pending), .pending)
        XCTAssertEqual(EventKitScheduleService.response(for: .declined), .declined)
        for other in [EKParticipantStatus.unknown, .delegated, .completed, .inProcess] {
            XCTAssertNil(EventKitScheduleService.response(for: other))
        }
        XCTAssertNil(EventKitScheduleService.response(for: nil))
    }

    // MARK: Browsing

    private var gregorian: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        calendar.firstWeekday = 2
        return calendar
    }

    /// Wednesday 10 June 2026, 10:00 UTC, plus hours.
    private func june(_ day: Int, _ hour: Double = 0) -> Date {
        gregorian.date(from: DateComponents(year: 2026, month: 6, day: day))!.addingTimeInterval(hour * 3_600)
    }

    private func meeting(_ id: String, _ start: Date, minutes: Double = 60) -> ScheduleEvent {
        ScheduleEvent(id: id, calendarID: "work", calendarTitle: "Work", title: id,
                      meeting: ScheduleMeetingLink(url: URL(string: "https://meet.google.com/\(id)")!, platform: .googleMeet),
                      start: start, end: start.addingTimeInterval(minutes * 60))
    }

    private func waitUntil(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ done: () async -> Bool) async throws {
        for _ in 0..<300 {
            if await done() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Timed out: \(what)", file: file, line: line)
    }

    /// A model that has loaded the week of 10 June, and the reads it waits for from then on.
    private func browsing(_ events: [ScheduleEvent]) async throws -> (ScheduleModel, HeldScheduleService) {
        let service = HeldScheduleService(calendars: [calendar], events: events)
        let model = ScheduleModel(service: service)
        await model.refresh(at: june(10, 10), calendar: gregorian)
        model.setOpen(true)
        await service.hold()
        return (model, service)
    }

    func testEachViewLoadsItsRangeAndTheDateSurvivesViewChanges() async throws {
        let service = FakeScheduleService(data: ScheduleData(access: .fullAccess, calendars: [calendar]))
        let model = ScheduleModel(service: service)
        await model.refresh(at: june(10, 10), calendar: gregorian)
        XCTAssertEqual(model.viewMode, .week, "Week is the first view")
        // The week and selecta's days touch: one read for both.
        var ranges = await service.ranges
        XCTAssertEqual(ranges, [june(8)..<june(17)])

        model.perform(.selectDate(june(12)))
        XCTAssertFalse(model.needsViewLoad, "the same week")
        for (mode, range) in [(ScheduleViewMode.month, june(1)..<june(36)), (.day, june(12)..<june(13)),
                              (.year, june(-150)..<june(215)), (.week, june(8)..<june(15))] {
            model.perform(.show(mode))
            XCTAssertEqual(model.selectedDate, june(12), "\(mode)")
            XCTAssertTrue(model.needsViewLoad)
            await model.loadView()
            XCTAssertTrue(model.isViewLoaded)
            ranges = await service.ranges
            XCTAssertEqual(ranges.last, range, "\(mode) reads only its own range")
        }
        XCTAssertEqual(ranges.count, 5, "browsing does not read selecta's days again")

        model.perform(.movePeriod(-1))
        XCTAssertEqual(model.selectedDate, june(5))
        model.perform(.moveDay(1))
        XCTAssertEqual(model.selectedDate, june(6))
        model.perform(.today)
        XCTAssertEqual(model.selectedDate, june(10))
        model.perform(.openDate(june(20)))
        XCTAssertEqual(model.viewMode, .day)
        XCTAssertEqual(model.selectedDate, june(20))
        XCTAssertEqual(model.now, june(10, 10), "the clock does not follow the browsed date")
    }

    func testLateAnswersOfAnOlderRangeChangeNothing() async throws {
        for lateFailure in [false, true] {
            let (model, service) = try await browsing([meeting("june", june(10, 12)), meeting("next", june(17, 12)), meeting("later", june(24, 12))])
            model.perform(.movePeriod(1))
            let first = Task { await model.loadView() }
            try await waitUntil("the first read") { await service.waiting == 1 }
            model.perform(.movePeriod(1))
            let second = Task { await model.loadView() }
            try await waitUntil("the second read") { await service.waiting == 2 }

            await service.answer(june(22)..<june(29))
            await second.value
            XCTAssertEqual(model.events.map(\.id), ["later"])
            await service.answer(june(15)..<june(22), failure: lateFailure ? CocoaError(.fileReadUnknown) : nil)
            await first.value
            XCTAssertEqual(model.events.map(\.id), ["later"], "late failure: \(lateFailure)")
            XCTAssertNil(model.error)
            XCTAssertTrue(model.isViewLoaded)
            XCTAssertFalse(model.isLoading)
        }
    }

    func testAnOlderAnswerThatComesFirstDoesNotShowEither() async throws {
        let (model, service) = try await browsing([meeting("next", june(17, 12)), meeting("later", june(24, 12))])
        model.perform(.movePeriod(1))
        let first = Task { await model.loadView() }
        try await waitUntil("the first read") { await service.waiting == 1 }
        model.perform(.movePeriod(1))
        let second = Task { await model.loadView() }
        try await waitUntil("the second read") { await service.waiting == 2 }
        await service.answer(june(15)..<june(22), failure: CocoaError(.fileReadUnknown))
        await first.value
        XCTAssertNil(model.error)
        XCTAssertTrue(model.isLoading, "the newer read is still on its way")
        XCTAssertFalse(model.isViewLoaded)
        await service.answer(june(22)..<june(29))
        await second.value
        XCTAssertEqual(model.events.map(\.id), ["later"])
    }

    func testACalendarChangeDropsTheReadThatBeganBeforeIt() async throws {
        let (model, service) = try await browsing([meeting("old", june(17, 12))])
        model.perform(.movePeriod(1))
        let load = Task { await model.loadView() }
        try await waitUntil("the read") { await service.waiting == 1 }
        model.calendarStoreDidChange()
        await service.answer(june(15)..<june(22))
        await load.value
        XCTAssertTrue(model.isViewStale)
        XCTAssertFalse(model.isViewLoaded)
        XCTAssertTrue(model.needsViewLoad)

        await service.replace([meeting("new", june(17, 13))])
        let reload = Task { await model.refresh(at: june(10, 10), calendar: gregorian) }
        // 10 to 16 June and the week of the 15th touch: one read.
        try await waitUntil("the new read") { await service.waiting == 1 }
        await service.answer(june(10)..<june(22))
        await reload.value
        XCTAssertEqual(model.events.map(\.id), ["new"])
        XCTAssertFalse(model.isViewStale)
    }

    func testBrowsingThatOvertakesARefreshStillBringsSelectaItsDays() async throws {
        let (model, service) = try await browsing([meeting("current", june(10, 9.75))])
        await service.replace([meeting("moved", june(10, 9.75)), meeting("autumn", june(100, 9))])
        let refresh = Task { await model.refresh(at: june(10, 10), calendar: gregorian) }
        try await waitUntil("the refresh") { await service.waiting == 1 }
        model.perform(.selectDate(june(100)))
        let browse = Task { await model.loadView() }
        try await waitUntil("the glance of the new load") { await service.waiting == 2 }
        await service.answer(june(8)..<june(17))
        await refresh.value
        XCTAssertEqual(model.glance(at: june(10, 10))?.current?.id, "current", "the overtaken answer is dropped")
        await service.answer(june(10)..<june(17))
        try await waitUntil("the browsed week") { await service.waiting == 1 }
        XCTAssertEqual(model.glance(at: june(10, 10))?.current?.id, "moved")
        // The distant week fails: it has its own error, and selecta keeps its snapshot.
        await service.answer(june(99)..<june(106), failure: CocoaError(.fileReadUnknown))
        await browse.value
        XCTAssertNotNil(model.error)
        XCTAssertEqual(model.glance(at: june(10, 10))?.current?.id, "moved")
    }

    func testBrowsingPastAndFutureLeavesSelectaAndAvailabilityOnTheRealTime() async throws {
        let now = Date()
        let current = meeting("now", now.addingTimeInterval(-300))
        let calendar = Calendar.autoupdatingCurrent
        let past = meeting("past", ScheduleDates.move(now, by: -3, in: .month, calendar: calendar).addingTimeInterval(43_200))
        let future = meeting("future", ScheduleDates.move(now, by: 2, in: .year, calendar: calendar).addingTimeInterval(43_200))
        let service = FakeScheduleService(data: ScheduleData(access: .fullAccess, calendars: [self.calendar], events: [past, current, future]))
        let model = ScheduleModel(service: service)
        var opened: [URL] = []
        let controller = ScheduleController(model: model, presentsWindow: false, openURL: { opened.append($0); return true })
        model.setOpen(true)
        await model.refresh(at: now)
        var config = Config()
        config.schedule.showInSelecta = true
        controller.configure(config)
        let shown = try XCTUnwrap(controller.glance(at: now))
        XCTAssertEqual(shown.current?.id, "now")
        for (mode, event) in [(ScheduleViewMode.month, past), (.day, future), (.week, past), (.year, future)] {
            controller.perform(.show(mode))
            controller.perform(.selectDate(event.start))
            try await waitUntil("\(mode)") { model.isViewLoaded && !model.isLoading }
            XCTAssertTrue(model.events.contains(event))
            XCTAssertFalse(model.events.contains(current))
            XCTAssertEqual(controller.glance(at: now), shown, "\(mode)")
            XCTAssertEqual(model.availability, .busy(current), "\(mode)")
            XCTAssertTrue(controller.joinFromSelecta(try XCTUnwrap(shown.join), at: now))
        }
        XCTAssertEqual(opened, Array(repeating: try XCTUnwrap(current.meeting?.url), count: 4))

        // Opening the event from selecta brings the panel back to it, also from Year.
        XCTAssertTrue(controller.isOpen)
        controller.open(eventID: "now")
        XCTAssertEqual(model.selectedEventID, "now")
        XCTAssertEqual(model.selectedDate, calendar.startOfDay(for: now))
        XCTAssertNotEqual(model.viewMode, .year)
        controller.close()
    }

    func testDeniedAccessAndRefreshWhileBrowsing() async throws {
        let (model, service) = try await browsing([meeting("current", june(10, 9.75))])
        await service.release()
        await service.setAccess(.denied)
        model.perform(.movePeriod(4))
        await model.loadView()
        XCTAssertEqual(model.access, .denied)
        XCTAssertNil(model.glance(at: june(10, 10)))
        await model.refresh(at: june(10, 10), calendar: gregorian)
        XCTAssertTrue(model.navigableRows.isEmpty)
        XCTAssertEqual(model.availability, .free(until: nil))
        XCTAssertFalse(model.isLoading)
        await service.setAccess(.fullAccess)
        await model.refresh(at: june(10, 10), calendar: gregorian)
        XCTAssertEqual(model.access, .fullAccess)
        XCTAssertEqual(model.glance(at: june(10, 10))?.current?.id, "current")
        XCTAssertEqual(model.selectedDate, june(38), "a refresh keeps the browsed date")
    }

    func testDeselectedCalendarsLeaveEveryViewAtOnce() async throws {
        var home = meeting("home", june(10, 12))
        home.calendarID = "home"
        let (model, _) = try await browsing([meeting("work", june(10, 12)), home])
        XCTAssertEqual(Set(model.navigableRows.map(\.event.id)), ["work", "home"])
        var config = Config()
        config.schedule.calendars = ["work"]
        model.configure(config)
        XCTAssertEqual(model.navigableRows.map(\.event.id), ["work"])
        XCTAssertTrue(model.needsViewLoad)
    }

    func testMidnightMovesOnlyADateThatIsToday() async throws {
        let (model, service) = try await browsing([])
        await service.release()
        model.updateNow(june(11, 0.1), calendar: gregorian)
        XCTAssertEqual(model.selectedDate, june(11))
        model.perform(.selectDate(june(12)))
        model.updateNow(june(13, 0.1), calendar: gregorian)
        XCTAssertEqual(model.selectedDate, june(12))
        XCTAssertTrue(model.needsLoad, "selecta's days moved")
        // The panel opens on today again and keeps its view.
        model.perform(.show(.month))
        model.setOpen(false)
        model.setOpen(true)
        XCTAssertEqual(model.selectedDate, june(13))
        XCTAssertEqual(model.viewMode, .month)
    }

    // MARK: Keys, selection and joining

    private func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = [], repeats: Bool = false) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                       characters: characters, charactersIgnoringModifiers: characters, isARepeat: repeats, keyCode: code))
    }

    private func isolated(_ model: ScheduleModel, _ openURL: @escaping ScheduleController.OpenURL = { _ in false }) throws -> ScheduleController {
        let suite = "ting.schedule.test.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        return ScheduleController(model: model, presentsWindow: false, canOpenAppURL: { _ in false }, openURL: openURL,
                                  defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    }

    func testHTogglesTitlesOnLatinRussianAndUkrainianLayouts() throws {
        _ = NSApplication.shared
        let model = ScheduleModel(service: ScheduleUnavailableService())
        let controller = try isolated(model)
        let panel = controller.makePanel()
        let code = try XCTUnwrap(KeyCodes.code(for: "h"))
        XCTAssertFalse(model.titlesHidden, "a new session shows titles")
        var hidden = false
        // The physical key types р with both Cyrillic layouts.
        for characters in ["h", "р", "Р"] {
            XCTAssertTrue(panel.handleKey(try key(code, characters)))
            hidden.toggle()
            XCTAssertEqual(model.titlesHidden, hidden, characters)
        }
        XCTAssertTrue(panel.handleKey(try key(code, "h", repeats: true)), "a held key is taken and ignored")
        XCTAssertEqual(model.titlesHidden, hidden)
        for flags in [NSEvent.ModifierFlags.command, .option, .control, .shift] {
            XCTAssertFalse(panel.handleKey(try key(code, "h", flags)))
        }
        XCTAssertFalse(panel.handleKey(try key(try XCTUnwrap(KeyCodes.code(for: "j")), "j")))
        XCTAssertEqual(model.titlesHidden, hidden)
    }

    func testHAndTheMenuActionShareOneTransitionThatOutlivesThePanel() async throws {
        _ = NSApplication.shared
        let (model, service) = try await browsing([meeting("june", june(10, 12))])
        await service.release()
        let controller = try isolated(model)
        let panel = controller.makePanel()
        let action = { try XCTUnwrap(controller.panelActions().first { $0.action.id == .toggleTitles }) }
        XCTAssertEqual(try action().action.title, "Hide Event Titles")
        try action().perform()
        XCTAssertTrue(model.titlesHidden)
        XCTAssertEqual(try action().action.title, "Show Event Titles")
        XCTAssertTrue(panel.handleKey(try key(try XCTUnwrap(KeyCodes.code(for: "h")), "h")))
        XCTAssertFalse(model.titlesHidden)
        controller.perform(.toggleTitles)

        for mode in ScheduleViewMode.allCases {
            controller.perform(.show(mode))
            controller.perform(.movePeriod(1))
            XCTAssertTrue(model.titlesHidden)
        }
        await model.refresh(at: june(10, 10), calendar: gregorian)
        controller.close()
        controller.open(at: june(10, 10))
        XCTAssertTrue(model.titlesHidden, "closing the panel keeps it")
        controller.close()
        XCTAssertFalse(ScheduleModel(service: service).titlesHidden, "a new session starts with titles")
    }

    func testMessagesFollowTheTitleSwitch() async throws {
        let start = Self.soon()
        let event = ScheduleEvent(id: "x", calendarID: "work", calendarTitle: "Work", title: "ORCHID", start: start, end: start.addingTimeInterval(60))
        let model = ScheduleModel(service: FakeScheduleService(data: ScheduleData(access: .fullAccess, calendars: [calendar], events: [event])))
        await model.refresh()
        let controller = try isolated(model)
        model.setOpen(true)
        controller.join()
        XCTAssertEqual(model.message, "No meeting link found in ORCHID.")
        controller.perform(.toggleTitles)
        XCTAssertEqual(model.message, "No meeting link found in this event.")
        controller.perform(.toggleTitles)
        XCTAssertEqual(model.message, "No meeting link found in ORCHID.")
    }

    func testReturnJoinsTheExactSelectedEventInEveryViewAndOpensTheDayInYear() async throws {
        _ = NSApplication.shared
        // The same hour twice, and one meeting over midnight.
        let events = [meeting("one", june(10, 12)), meeting("two", june(10, 12)), meeting("night", june(10, 23), minutes: 120)]
        let (model, service) = try await browsing(events)
        await service.release()
        var opened: [URL] = []
        let controller = try isolated(model) { opened.append($0); return true }
        let panel = controller.makePanel()
        for mode in [ScheduleViewMode.day, .week, .month] {
            for event in events {
                model.setOpen(true)
                controller.perform(.show(mode))
                await model.loadView()
                controller.join(rowID: try XCTUnwrap(model.navigableRows.last { $0.event.id == event.id }).id)
                XCTAssertEqual(opened.popLast(), event.meeting?.url, "\(mode) \(event.id)")
                XCTAssertFalse(controller.isOpen)
            }
        }
        // The copy of the next day is the same event, and the date goes with it.
        model.setOpen(true)
        controller.perform(.show(.week))
        await model.loadView()
        XCTAssertEqual(model.navigableRows.map(\.event.id), ["one", "two", "night", "night"])
        for _ in 0..<3 { XCTAssertTrue(panel.handleKey(try key(VirtualKey.down, "\u{F701}", [.function, .numericPad]))) }
        XCTAssertEqual(model.selectedDate, june(11))
        XCTAssertTrue(panel.handleKey(try key(VirtualKey.returnKey, "\r")))
        XCTAssertEqual(opened, [try XCTUnwrap(events[2].meeting?.url)])

        // Year has no events to select: the arrows move the date and ↩ opens it.
        model.setOpen(true)
        controller.perform(.show(.year))
        XCTAssertNil(model.selectedEvent)
        XCTAssertTrue(panel.handleKey(try key(VirtualKey.down, "\u{F701}", [.function, .numericPad])))
        XCTAssertTrue(panel.handleKey(try key(VirtualKey.right, "\u{F703}", [.function, .numericPad])))
        XCTAssertEqual(model.selectedDate, june(18))
        XCTAssertEqual(controller.panelActions().first?.action.title, "Open Selected Day")
        XCTAssertTrue(panel.handleKey(try key(VirtualKey.returnKey, "\r")))
        XCTAssertEqual(model.viewMode, .day)
        XCTAssertEqual(model.selectedDate, june(18))
        XCTAssertEqual(opened.count, 1)
        controller.close()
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
                                             onJoin: { _ in }, onJoinSelected: {}, onClose: {}, onShowActions: {}))
    }

    private func save(_ hosting: NSHostingView<ScheduleView>, at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: url)
    }
}
