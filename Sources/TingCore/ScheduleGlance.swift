import Foundation

/// The two timed events Selecta can show. Join always refers to one of these rows.
public struct ScheduleGlance: Equatable, Sendable {
    public struct Join: Equatable, Sendable {
        public let eventID: String
        public let meeting: ScheduleMeetingLink
        public let isEarly: Bool
    }

    public let now: Date
    public let current: ScheduleEvent?
    public let next: ScheduleEvent?
    public let join: Join?

    public init(events: [ScheduleEvent], now: Date, calendar: Calendar = .autoupdatingCurrent) {
        self.now = now
        let todayEnd = calendar.dateInterval(of: .day, for: now)?.end ?? now.addingTimeInterval(86_400)
        let timed = events.filter { !$0.isAllDay && $0.start < $0.end && now < $0.end && $0.start < todayEnd }
        current = timed.filter { $0.start <= now }.min { lhs, rhs in
            if (lhs.meeting != nil) != (rhs.meeting != nil) { return lhs.meeting != nil }
            if lhs.end != rhs.end { return lhs.end < rhs.end }
            return lhs.id < rhs.id
        }
        next = timed.filter { $0.start > now }.min { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return lhs.id < rhs.id
        }
        if let current, let meeting = current.meeting {
            join = Join(eventID: current.id, meeting: meeting, isEarly: false)
        } else if let next, let meeting = next.meeting, next.start.timeIntervalSince(now) <= 10 * 60 {
            join = Join(eventID: next.id, meeting: meeting, isEarly: true)
        } else {
            join = nil
        }
    }
}
