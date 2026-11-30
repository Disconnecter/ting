import Foundation
import Testing
import TingCore

struct ScheduleGlanceTests {
    private let now = Date(timeIntervalSince1970: 43_200) // noon UTC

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
        let glance = ScheduleGlance(events: [next, finishFirst, current], now: now)
        #expect(glance.current == current)
        #expect(glance.next == next)
        #expect(glance.join?.eventID == current.id)
        #expect(glance.join?.isEarly == false)
        #expect(glance.join(for: next.id)?.eventID == next.id)
        #expect(glance.join(for: next.id)?.isEarly == true)
    }

    @Test func nextEventAppearsExactlyFifteenMinutesBeforeStart() {
        let current = event("current", -600, 600)
        let next = event("next", 900, 1200, link: true)
        let tooEarly = ScheduleGlance(events: [current, next], now: now.addingTimeInterval(-1))
        #expect(tooEarly.next == nil)
        #expect(tooEarly.join == nil)
        #expect(tooEarly.nextChange == now)
        let atThreshold = ScheduleGlance(events: [current, next], now: now)
        #expect(atThreshold.next == next)
        #expect(atThreshold.join?.eventID == next.id)
        #expect(atThreshold.join?.isEarly == true)
        let earlierWithoutLink = event("earlier", 300, 400)
        let noJoin = ScheduleGlance(events: [current, next, earlierWithoutLink], now: now)
        #expect(noJoin.next == earlierWithoutLink)
        #expect(noJoin.join == nil)
    }

    @Test(arguments: [300, 900, 1_800])
    func currentEventDisappearsAtItsEndOrFifteenMinutesAfterStart(length: Int) {
        let meeting = event("meeting", 0, length, link: true)
        let cutoff = now.addingTimeInterval(Double(min(length, 900)))
        let started = ScheduleGlance(events: [meeting], now: now)
        #expect(started.current == meeting)
        #expect(started.next == nil)
        #expect(started.join?.isEarly == false)
        #expect(started.nextChange == cutoff)
        #expect(ScheduleGlance(events: [meeting], now: cutoff.addingTimeInterval(-1)).current == meeting)
        let clipped = ScheduleGlance(events: [meeting], now: cutoff)
        #expect(clipped.current == nil)
        #expect(clipped.join == nil)
        #expect(clipped.nextChange == nil)
    }

    @Test func allDayAndEndedEventsDoNotCountButTheWindowCanCrossMidnight() {
        let ended = event("ended", 43_000, 43_140, link: true)
        let allDay = event("all-day", -43_200, 43_200, link: true, allDay: true)
        let midnight = event("midnight", 43_200, 43_800, link: true)
        let glance = ScheduleGlance(events: [ended, allDay, midnight], now: now.addingTimeInterval(43_140))
        #expect(glance.current == nil)
        #expect(glance.next == midnight)
        #expect(glance.join?.eventID == midnight.id)
        #expect(glance.nextChange == midnight.start)
    }
}
