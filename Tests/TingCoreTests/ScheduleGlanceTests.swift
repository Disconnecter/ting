import Foundation
import Testing
import TingCore

struct ScheduleGlanceTests {
    private let now = Date(timeIntervalSince1970: 43_200) // noon UTC
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    private func event(_ id: String, _ start: Int, _ end: Int, link: Bool = false, allDay: Bool = false) -> ScheduleEvent {
        let meeting = link ? ScheduleMeetingLink(url: URL(string: "https://meet.google.com/abc-defg-hij")!, platform: .googleMeet) : nil
        return ScheduleEvent(id: id, calendarID: "work", calendarTitle: "Work", title: id, meeting: meeting,
                             start: now.addingTimeInterval(Double(start)), end: now.addingTimeInterval(Double(end)),
                             isAllDay: allDay)
    }

    @Test func currentJoinTakesPriorityAndIsShownEvenWhenEventsOverlap() {
        let finishFirst = event("overlap", -300, 120)
        let current = event("current", -600, 900, link: true)
        let next = event("next", 300, 1200, link: true)
        let glance = ScheduleGlance(events: [next, finishFirst, current], now: now, calendar: calendar)
        #expect(glance.current == current)
        #expect(glance.next == next)
        #expect(glance.join?.eventID == current.id)
        #expect(glance.join?.isEarly == false)
    }

    @Test func earlyJoinUsesOnlyTheDisplayedNextEventWithinTenMinutes() {
        let current = event("current", -600, 600)
        let next = event("next", 600, 900, link: true)
        let tooEarly = ScheduleGlance(events: [current, next], now: now.addingTimeInterval(-1), calendar: calendar)
        #expect(tooEarly.join == nil)
        let atThreshold = ScheduleGlance(events: [current, next], now: now, calendar: calendar)
        #expect(atThreshold.join?.eventID == next.id)
        #expect(atThreshold.join?.isEarly == true)
        let earlierWithoutLink = event("earlier", 300, 400)
        let noJoin = ScheduleGlance(events: [current, next, earlierWithoutLink], now: now, calendar: calendar)
        #expect(noJoin.next == earlierWithoutLink)
        #expect(noJoin.join == nil)
    }

    @Test func ignoresAllDayEndedAndTomorrowEventsButAllowsOvernightCurrent() {
        let ended = event("ended", -300, 0, link: true)
        let allDay = event("all-day", -43_200, 43_200, link: true, allDay: true)
        let tomorrow = event("tomorrow", 43_200, 43_800, link: true)
        let glance = ScheduleGlance(events: [ended, allDay, tomorrow], now: now, calendar: calendar)
        #expect(glance.current == nil)
        #expect(glance.next == nil)
        #expect(glance.join == nil)
        let overnight = event("overnight", -46_800, 900, link: true)
        #expect(ScheduleGlance(events: [overnight], now: now, calendar: calendar).current == overnight)
    }
}
