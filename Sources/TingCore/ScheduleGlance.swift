import Foundation

/// The two timed events Selecta can show. Join always refers to one of these rows.
public struct ScheduleGlance: Equatable, Sendable {
    public struct Join: Equatable, Sendable {
        public let eventID: String
        public let meeting: ScheduleMeetingLink
        public let isEarly: Bool
    }

    public static let window: TimeInterval = 15 * 60

    public let current: ScheduleEvent?
    public let next: ScheduleEvent?
    public let join: Join?
    /// Recompute at the first future visibility boundary, even if the menu stays open.
    public let nextChange: Date?

    public init(events: [ScheduleEvent], now: Date) {
        let timed = events.filter { !$0.isAllDay && $0.start < $0.end && now < $0.end }
        let entries = timed.map { event in
            (event: event, appears: event.start.addingTimeInterval(-Self.window),
             disappears: min(event.end, event.start.addingTimeInterval(Self.window)))
        }
        current = entries.filter { $0.event.start <= now && now < $0.disappears }.map(\.event).min { lhs, rhs in
            if (lhs.meeting != nil) != (rhs.meeting != nil) { return lhs.meeting != nil }
            if lhs.end != rhs.end { return lhs.end < rhs.end }
            return lhs.id < rhs.id
        }
        next = entries.filter { $0.appears <= now && now < $0.event.start }.map(\.event).min { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return lhs.id < rhs.id
        }
        nextChange = entries.lazy.flatMap { [$0.appears, $0.event.start, $0.disappears] }.filter { now < $0 }.min()
        if let current, let meeting = current.meeting {
            join = Join(eventID: current.id, meeting: meeting, isEarly: false)
        } else if let next, let meeting = next.meeting {
            join = Join(eventID: next.id, meeting: meeting, isEarly: true)
        } else {
            join = nil
        }
    }

    public func join(for eventID: String) -> Join? {
        if let current, current.id == eventID, let meeting = current.meeting {
            return Join(eventID: current.id, meeting: meeting, isEarly: false)
        }
        if let next, next.id == eventID, let meeting = next.meeting {
            return Join(eventID: next.id, meeting: meeting, isEarly: true)
        }
        return nil
    }
}
