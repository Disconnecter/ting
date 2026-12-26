import Foundation
import Testing
@testable import TingCore

@Suite struct SchedulePlannerTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func date(_ hour: Int, _ minute: Int = 0, day: Int = 1) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 6, day: day, hour: hour, minute: minute))!
    }

    private func event(_ id: String, _ start: Date, _ end: Date, allDay: Bool = false, busy: Bool = true) -> ScheduleEvent {
        ScheduleEvent(id: id, calendarID: "work", calendarTitle: "Work", title: id,
                      start: start, end: end, isAllDay: allDay, isBusy: busy)
    }

    @Test func calendarURLOpensEventKitItemInCalendar() {
        var review = event("review", date(9), date(10))
        #expect(review.calendarURL == nil)
        review.calendarItemID = "3199FFD1-CAFE-4E1A-9E0B-DC5EF3D9C1AB"
        #expect(review.calendarURL?.absoluteString == "ical://ekevent/3199FFD1-CAFE-4E1A-9E0B-DC5EF3D9C1AB")
    }

    @Test func groupsEventsAndMergesBusyTimeIntoFreeSlots() {
        let now = date(8)
        let events = [
            event("All day", date(0), date(0, day: 2), allDay: true, busy: false),
            event("Standup", date(9), date(10)),
            event("Overlap", date(9, 30), date(11)),
            event("Optional", date(11, 30), date(12), busy: false),
            event("Review", date(13), date(14)),
        ]
        let plan = SchedulePlanner.plan(events: events, now: now, calendar: calendar, dayCount: 2)
        #expect(plan.days.count == 2)
        #expect(plan.days[0].events.map(\.id) == ["All day", "Standup", "Overlap", "Optional", "Review"])
        #expect(plan.days[0].freeSlots == [
            ScheduleFreeSlot(start: date(8), end: date(9)),
            ScheduleFreeSlot(start: date(11), end: date(13)),
        ])
        #expect(plan.availability == .free(until: date(9)))
    }

    @Test func rowsFollowPlannerOrderWithFreeSlotsMergedIn() {
        let now = date(8)
        // Same start times and several all-day events: rows must match `events` order, not row IDs.
        let events = [
            event("z-holiday", date(0), date(0, day: 2), allDay: true, busy: false),
            event("a-birthday", date(0), date(0, day: 2), allDay: true, busy: false),
            event("b-long", date(10), date(12)),
            event("c-short", date(10), date(11)),
        ]
        let day = SchedulePlanner.plan(events: events, now: now, calendar: calendar, dayCount: 1).days[0]
        let order = day.rows.map { row -> String in
            switch row {
            case .event(let event): event.id
            case .free(let slot): "free \(calendar.component(.hour, from: slot.start))"
            }
        }
        #expect(order == ["a-birthday", "z-holiday", "free 8", "c-short", "b-long"])
    }

    @Test func currentTimedEventWinsOverBusyAllDayEvent() {
        let allDay = event("Conference", date(0), date(0, day: 2), allDay: true)
        let meeting = event("Meeting", date(10), date(11))
        let plan = SchedulePlanner.plan(events: [allDay, meeting], now: date(10, 30), calendar: calendar)
        #expect(plan.availability == .busy(meeting))
        #expect(plan.days[0].freeSlots.isEmpty)
    }

    @Test func futureDaysShowOnlyGapsBetweenBusyEvents() {
        let events = [event("Morning", date(9, day: 2), date(10, day: 2)),
                      event("Afternoon", date(14, day: 2), date(15, day: 2))]
        let plan = SchedulePlanner.plan(events: events, now: date(8), calendar: calendar, dayCount: 2)
        #expect(plan.days[0].freeSlots.isEmpty)
        #expect(plan.days[1].freeSlots == [ScheduleFreeSlot(start: date(10, day: 2), end: date(14, day: 2))])
        #expect(plan.availability == .free(until: nil))
    }
}

/// Day, Week, Month and Year: what each shows, how Back and Forward move it, and where events land.
@Suite struct ScheduleViewTests {
    private func calendar(_ zone: String = "GMT", firstWeekday: Int = 2) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = TimeZone(identifier: zone)!
        calendar.firstWeekday = firstWeekday
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ calendar: Calendar) -> Date {
        date(year, month, day, 0, 0, calendar)
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func event(_ id: String, _ start: Date, _ end: Date, allDay: Bool = false, busy: Bool = true) -> ScheduleEvent {
        ScheduleEvent(id: id, calendarID: "work", calendarTitle: "Work", title: id, start: start, end: end, isAllDay: allDay, isBusy: busy)
    }

    private func days(_ mode: ScheduleViewMode, _ date: Date, _ events: [ScheduleEvent], now: Date = .distantPast,
                      _ calendar: Calendar) -> [ScheduleDay] {
        SchedulePlanner.days(events: events, dates: ScheduleDates.days(in: ScheduleDates.range(of: mode, containing: date, calendar: calendar),
                                                                      calendar: calendar), now: now, calendar: calendar)
    }

    // MARK: Periods

    @Test func everyViewShowsItsWholePeriod() {
        let utc = calendar()
        let wednesday = date(2026, 6, 10, 15, 30, utc)
        #expect(ScheduleViewMode.allCases.map(\.title) == ["Day", "Week", "Month", "Year"])
        #expect(ScheduleDates.range(of: .day, containing: wednesday, calendar: utc) == date(2026, 6, 10, utc)..<date(2026, 6, 11, utc))
        #expect(ScheduleDates.range(of: .week, containing: wednesday, calendar: utc) == date(2026, 6, 8, utc)..<date(2026, 6, 15, utc))
        // The rows of June 2026 are complete weeks: 1 June is a Monday, 30 June a Tuesday.
        #expect(ScheduleDates.range(of: .month, containing: wednesday, calendar: utc) == date(2026, 6, 1, utc)..<date(2026, 7, 6, utc))
        #expect(ScheduleDates.range(of: .year, containing: wednesday, calendar: utc) == date(2026, 1, 1, utc)..<date(2027, 1, 1, utc))
        #expect(ScheduleDates.months(inYearOf: wednesday, calendar: utc) == (1...12).map { date(2026, $0, 1, utc) })
    }

    @Test(arguments: [(1, 7), (2, 8), (7, 6)])
    func weeksStartOnTheCalendarsFirstWeekday(firstWeekday: Int, firstDay: Int) {
        let local = calendar(firstWeekday: firstWeekday)
        let week = ScheduleDates.range(of: .week, containing: date(2026, 6, 10, 12, 0, local), calendar: local)
        #expect(week.lowerBound == date(2026, 6, firstDay, local))
        #expect(ScheduleDates.days(in: week, calendar: local).count == 7)
        let month = ScheduleDates.weeks(inMonthOf: date(2026, 6, 10, local), calendar: local)
        #expect(month.allSatisfy { $0.count == 7 && local.component(.weekday, from: $0[0]) == firstWeekday })
    }

    @Test func backAndForwardMoveOnePeriodAndClampTheDay() {
        let utc = calendar()
        let start = date(2026, 1, 31, 18, 0, utc)
        func moved(_ mode: ScheduleViewMode, _ count: Int) -> Date { ScheduleDates.move(start, by: count, in: mode, calendar: utc) }
        #expect(moved(.day, 1) == date(2026, 2, 1, utc))
        #expect(moved(.day, -31) == date(2025, 12, 31, utc))
        #expect(moved(.week, 1) == date(2026, 2, 7, utc))
        #expect(moved(.month, 1) == date(2026, 2, 28, utc))
        #expect(moved(.month, -1) == date(2025, 12, 31, utc))
        #expect(moved(.year, -1) == date(2025, 1, 31, utc))
    }

    @Test func leapYearsHaveTheirDay() {
        let utc = calendar()
        #expect(ScheduleDates.days(in: ScheduleDates.range(of: .year, containing: date(2028, 5, 1, utc), calendar: utc), calendar: utc).count == 366)
        #expect(ScheduleDates.days(in: ScheduleDates.range(of: .year, containing: date(2027, 5, 1, utc), calendar: utc), calendar: utc).count == 365)
        #expect(ScheduleDates.weeks(inMonthOf: date(2028, 2, 10, utc), calendar: utc).joined().contains(date(2028, 2, 29, utc)))
        #expect(ScheduleDates.move(date(2028, 2, 29, utc), by: 1, in: .year, calendar: utc) == date(2029, 2, 28, utc))
        #expect(ScheduleDates.move(date(2028, 1, 31, utc), by: 1, in: .month, calendar: utc) == date(2028, 2, 29, utc))
        let party = event("leap", date(2028, 2, 29, 10, 0, utc), date(2028, 2, 29, 11, 0, utc))
        #expect(days(.day, date(2028, 2, 29, utc), [party], utc).map { $0.events.map(\.id) } == [["leap"]])
    }

    // MARK: Clock changes

    @Test func daysBeginAtLocalMidnightWhenTheClocksChange() {
        let berlin = calendar("Europe/Berlin")
        // 29 March 2026 has 23 hours, 25 October 25.
        for (day, hours) in [(date(2026, 3, 29, berlin), 23.0), (date(2026, 10, 25, berlin), 25.0)] {
            let range = ScheduleDates.range(of: .day, containing: day.addingTimeInterval(12 * 3_600), calendar: berlin)
            #expect(range.lowerBound == day)
            #expect(range.upperBound.timeIntervalSince(range.lowerBound) == hours * 3_600)
            let week = ScheduleDates.days(in: ScheduleDates.range(of: .week, containing: day, calendar: berlin), calendar: berlin)
            #expect(week.count == 7)
            #expect(week.allSatisfy { berlin.component(.hour, from: $0) == 0 })
        }
        // Beirut skips midnight itself: the day begins at 1:00 and the next one again at 0:00.
        let beirut = calendar("Asia/Beirut")
        let skipped = ScheduleDates.day(1, after: date(2026, 3, 28, 12, 0, beirut), calendar: beirut)
        #expect(beirut.component(.hour, from: skipped) == 1)
        #expect(beirut.component(.hour, from: ScheduleDates.day(1, after: skipped, calendar: beirut)) == 0)
        #expect(ScheduleLocalDate(skipped, calendar: beirut).start(in: beirut) == skipped)
    }

    @Test func aDateStaysTheSameDayInAnotherTimeZone() {
        let kyiv = calendar("Europe/Kyiv"), tokyo = calendar("Asia/Tokyo"), honolulu = calendar("Pacific/Honolulu")
        let day = ScheduleLocalDate(date(2026, 6, 10, 0, 0, kyiv), calendar: kyiv)
        for other in [tokyo, honolulu] { #expect(day.start(in: other) == date(2026, 6, 10, other)) }
    }

    @Test func theTimeScaleShowsWallClockTimeOnBothClockChanges() throws {
        let berlin = calendar("Europe/Berlin")
        let spring = date(2026, 3, 29, berlin)
        // 1:30 to 3:30 on the clock lasts one hour.
        let jump = event("jump", spring.addingTimeInterval(1.5 * 3_600), spring.addingTimeInterval(2.5 * 3_600))
        let morning = event("morning", date(2026, 3, 29, 9, 0, berlin), date(2026, 3, 29, 10, 0, berlin))
        let springBlocks = ScheduleTimeline.blocks(for: days(.day, spring, [jump, morning], berlin)[0], calendar: berlin)
        #expect(springBlocks.map(\.startMinute) == [90, 540])
        #expect(springBlocks.map(\.endMinute) == [210, 600])

        let autumn = date(2026, 10, 25, berlin)
        // 2:50 before and 2:10 after the clocks go back: 20 minutes, and both 2:30s are at one place of the scale.
        let back = event("back", autumn.addingTimeInterval(2 * 3_600 + 3_000), autumn.addingTimeInterval(3 * 3_600 + 600))
        let first = event("first", autumn.addingTimeInterval(2.5 * 3_600), autumn.addingTimeInterval(2.75 * 3_600))
        let second = event("second", autumn.addingTimeInterval(3.5 * 3_600), autumn.addingTimeInterval(3.75 * 3_600))
        let day = days(.day, autumn, [back, first, second], berlin)[0]
        #expect(day.events.count == 3)
        let blocks = ScheduleTimeline.blocks(for: day, calendar: berlin)
        let turned = try #require(blocks.first { $0.event.id == "back" })
        #expect(turned.startMinute == 170)
        #expect(turned.endMinute > turned.startMinute)
        assertSeparate(blocks)
    }

    // MARK: Events

    @Test func emptyDaysStayInEveryView() {
        let utc = calendar()
        let day = date(2026, 6, 10, utc)
        #expect(days(.day, day, [], utc).map(\.events.count) == [0])
        #expect(days(.week, day, [], utc).map(\.events.count) == Array(repeating: 0, count: 7))
        #expect(days(.month, day, [], utc).count == 35)
        #expect(ScheduleDates.eventCounts([], in: ScheduleDates.range(of: .year, containing: day, calendar: utc), calendar: utc).isEmpty)
        #expect(ScheduleTimeline.blocks(for: days(.day, day, [], utc)[0], calendar: utc).isEmpty)
    }

    @Test func overlappingEventsStandSideBySide() {
        let utc = calendar()
        func at(_ hour: Int, _ minute: Int = 0) -> Date { date(2026, 6, 10, hour, minute, utc) }
        let events = [event("a", at(9), at(11)), event("b", at(9, 30), at(10)), event("c", at(10), at(12)), event("same", at(9), at(11)),
                      event("alone", at(15), at(16)), event("touch", at(16), at(17)), event("short", at(20), at(20, 1)),
                      event("next", at(20, 5), at(20, 30)), event("midnight", at(23, 58), date(2026, 6, 11, utc))]
        let blocks = ScheduleTimeline.blocks(for: days(.day, at(12), events, utc)[0], calendar: utc)
        #expect(Set(blocks.map(\.event.id)) == Set(events.map(\.id)))
        assertSeparate(blocks)
        let byID = Dictionary(uniqueKeysWithValues: blocks.map { ($0.event.id, $0) })
        #expect(byID["a"]?.laneCount == 3)
        #expect(byID["alone"]?.laneCount == 1)
        #expect(byID["touch"]?.laneCount == 1, "events that only touch do not share the width")
        // A minute-long event is drawn long enough to click, so its neighbor moves aside.
        #expect(byID["short"]?.laneCount == 2)
        #expect(byID["midnight"]?.endMinute == ScheduleTimeline.minutesPerDay)
        #expect(blocks.allSatisfy { $0.endMinute - $0.startMinute >= ScheduleTimeline.minimumMinutes })
    }

    @Test func longEventsKeepTheirIdentityOnEachDay() {
        let utc = calendar()
        let trip = event("trip", date(2026, 6, 9, utc), date(2026, 6, 12, utc), allDay: true)
        let night = event("night", date(2026, 6, 10, 22, 0, utc), date(2026, 6, 11, 2, 0, utc))
        let week = days(.week, date(2026, 6, 10, utc), [night, trip], utc)
        #expect(week.map { $0.events.map(\.id) } == [[], ["trip"], ["trip", "night"], ["trip", "night"], [], [], []])
        // All-day events are not on the time scale; each copy is its own row of the same event.
        let blocks = week.flatMap { ScheduleTimeline.blocks(for: $0, calendar: utc) }
        #expect(blocks.map(\.event) == [night, night])
        #expect(blocks.map(\.startMinute) == [1_320, 0])
        #expect(blocks.map(\.endMinute) == [1_440, 120])
        #expect(Set(week.flatMap { day in day.events.map(day.rowID(for:)) }).count == 5)
        #expect(blocks.map(\.id) == [week[2].rowID(for: night), week[3].rowID(for: night)])
        // Month and Year count it on each day, also over the edge of the period.
        let counts = ScheduleDates.eventCounts([trip, night, event("new year", date(2025, 12, 31, 20, 0, utc), date(2026, 1, 1, 3, 0, utc))],
                                               in: ScheduleDates.range(of: .year, containing: trip.start, calendar: utc), calendar: utc)
        func count(_ month: Int, _ day: Int) -> Int? { counts[ScheduleLocalDate(date(2026, month, day, utc), calendar: utc)] }
        #expect([count(6, 9), count(6, 10), count(6, 11), count(6, 12), count(1, 1)] == [1, 2, 2, nil, 1])
        #expect(counts.count == 4)
    }

    @Test func browsedDaysTakeTheirGapsFromTheRealClock() {
        let utc = calendar()
        func meetings(_ day: Int) -> [ScheduleEvent] {
            [event("m\(day)", date(2026, 6, day, 9, 0, utc), date(2026, 6, day, 10, 0, utc)),
             event("a\(day)", date(2026, 6, day, 14, 0, utc), date(2026, 6, day, 15, 0, utc))]
        }
        let now = date(2026, 6, 10, 12, 0, utc)
        let week = days(.week, now, meetings(9) + meetings(10) + meetings(11), now: now, utc)
        #expect(week[1].freeSlots.isEmpty, "a past day has no free time left")
        #expect(week[2].freeSlots == [ScheduleFreeSlot(start: now, end: date(2026, 6, 10, 14, 0, utc))])
        #expect(week[3].freeSlots == [ScheduleFreeSlot(start: date(2026, 6, 11, 10, 0, utc), end: date(2026, 6, 11, 14, 0, utc))])
    }

    /// No two blocks cover each other: every event can be clicked.
    private func assertSeparate(_ blocks: [ScheduleTimelineBlock]) {
        for (index, one) in blocks.enumerated() {
            #expect(one.lane < one.laneCount)
            for other in blocks.dropFirst(index + 1) where one.startMinute < other.endMinute && other.startMinute < one.endMinute {
                #expect(one.lane != other.lane && one.laneCount == other.laneCount, "\(one.event.id) covers \(other.event.id)")
            }
        }
    }
}

@Suite struct ScheduleTravelAndTitleTests {
    private let secret = "ORCHID merger"

    private func event(travel: TimeInterval?, rsvp: ScheduleRSVP? = nil) -> ScheduleEvent {
        ScheduleEvent(id: "e", calendarID: "work", calendarTitle: "Boardroom", title: secret, location: "Room ORCHID",
                      start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 3_600), rsvp: rsvp, travelDuration: travel)
    }

    @Test(arguments: [(1_500, "25m travel"), (5_400, "1h 30m travel"), (20, "1m travel"), (nil, nil), (0, nil), (-600, nil),
                      (.infinity, nil), (-.infinity, nil), (.nan, nil)] as [(TimeInterval?, String?)])
    func onlyAPositiveFiniteTravelTimeShows(travel: TimeInterval?, text: String?) {
        #expect(SchedulePresentation.travel(of: event(travel: travel)) == text)
        #expect((event(travel: travel).validTravelDuration == nil) == (text == nil))
        let label = SchedulePresentation().accessibilityLabel(of: event(travel: travel), time: "9:00")
        #expect(label.contains("travel") == (text != nil))
    }

    @Test func anAbsurdTravelTimeDoesNotCrash() {
        #expect(SchedulePresentation.travel(of: event(travel: .greatestFiniteMagnitude)) != nil)
    }

    @Test func hiddenTitlesLeaveNoTextThatNamesTheEvent() {
        let event = event(travel: 1_500, rsvp: .pending)
        func texts(_ presentation: SchedulePresentation) -> [String] {
            [presentation.title(of: event), presentation.detail(of: event) ?? "", presentation.availabilityTitle(.busy(event)),
             presentation.accessibilityLabel(of: event, time: "9:00–10:00"), presentation.tooltip(of: event, time: "9:00–10:00"),
             presentation.text(of: .noMeetingLink(eventTitle: event.title)), presentation.errorDetail("Cannot read \(secret)")]
        }
        #expect(texts(SchedulePresentation()).allSatisfy { $0.contains("ORCHID") })
        let hidden = texts(SchedulePresentation(hidesTitles: true))
        #expect(hidden.allSatisfy { !$0.contains("ORCHID") && !$0.contains("Boardroom") })
        #expect(hidden[0] == "Event")
        for kept in ["9:00–10:00", "25m travel", "Pending"] {
            #expect(hidden[3].contains(kept) && hidden[4].contains(kept))
        }
    }
}
