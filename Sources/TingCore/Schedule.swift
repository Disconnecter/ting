import Foundation

/// Ting's read access to macOS Calendar, mapped from EventKit without exposing EventKit to TingCore.
public enum ScheduleAccess: String, Equatable, Sendable {
    case notDetermined, restricted, denied, writeOnly, fullAccess

    public var canRead: Bool { self == .fullAccess }
}

/// One EventKit calendar available for schedule filtering.
public struct ScheduleCalendarInfo: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var source: String
    /// Six-digit sRGB hex, without `#`.
    public var colorHex: String

    public init(id: String, title: String, source: String = "", colorHex: String = "888888") {
        self.id = id
        self.title = title
        self.source = source
        self.colorHex = colorHex
    }
}

/// Explicit status of the current participant. A missing, unknown or other status leaves no badge.
public enum ScheduleRSVP: CaseIterable, Equatable, Sendable {
    case accepted, tentative, pending, declined

    public var title: String {
        switch self {
        case .accepted: "Accepted"
        case .tentative: "Tentative"
        case .pending: "Pending"
        case .declined: "Declined"
        }
    }
}

/// A privacy-minimized value copy of an EventKit event. Notes never cross the service boundary;
/// only recognized meeting links and an explicit web URL may be retained in memory.
public struct ScheduleEvent: Identifiable, Equatable, Sendable {
    public var id: String
    public var calendarID: String
    public var calendarTitle: String
    public var calendarColorHex: String
    public var title: String
    public var location: String?
    public var meeting: ScheduleMeetingLink?
    private let fallbackWebLink: URL?
    /// Prefer a recognized meeting. Otherwise use only the event's explicit HTTP(S) URL.
    public var selectaJoinURL: URL? { meeting?.url ?? fallbackWebLink }
    public var rsvp: ScheduleRSVP?
    public var isDeclined: Bool
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    /// False for events whose EventKit availability is `free`.
    public var isBusy: Bool
    /// EventKit `calendarItemIdentifier`, shared by every occurrence of a recurring event.
    public var calendarItemID: String?
    /// Travel time before the event, in seconds, when a source reports it. EventKit has no public
    /// property for it, so events from macOS Calendar never carry one.
    public var travelDuration: TimeInterval?
    /// `travelDuration` when it can be shown: a positive, finite number.
    public var validTravelDuration: TimeInterval? {
        travelDuration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }

    public init(id: String, calendarID: String, calendarTitle: String, calendarColorHex: String = "888888",
                title: String, location: String? = nil, meeting: ScheduleMeetingLink? = nil,
                start: Date, end: Date, isAllDay: Bool = false, isBusy: Bool = true, rsvp: ScheduleRSVP? = nil,
                calendarItemID: String? = nil, eventURL: URL? = nil, isDeclined: Bool = false,
                travelDuration: TimeInterval? = nil) {
        self.id = id
        self.calendarID = calendarID
        self.calendarTitle = calendarTitle
        self.calendarColorHex = calendarColorHex
        self.title = title
        self.location = location
        self.meeting = meeting
        self.fallbackWebLink = eventURL.flatMap { url in
            meeting == nil && ScheduleMeetingDetector.isWebURL(url) ? url : nil
        }
        self.rsvp = rsvp
        self.isDeclined = isDeclined
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.isBusy = isBusy
        self.calendarItemID = calendarItemID
        self.travelDuration = travelDuration
    }

    /// Calendar.app's `ical://ekevent/` link to this event; nil without an EventKit identifier.
    /// A recurring event opens its series, because every occurrence shares the identifier.
    public var calendarURL: URL? {
        calendarItemID.flatMap { URL(string: "ical://ekevent/\($0)") }
    }
}

/// One read from the calendar service.
public struct ScheduleData: Equatable, Sendable {
    public var access: ScheduleAccess
    public var calendars: [ScheduleCalendarInfo]
    public var events: [ScheduleEvent]

    public init(access: ScheduleAccess, calendars: [ScheduleCalendarInfo] = [], events: [ScheduleEvent] = []) {
        self.access = access
        self.calendars = calendars
        self.events = events
    }
}

public struct ScheduleFreeSlot: Identifiable, Equatable, Sendable {
    public var start: Date
    public var end: Date
    public var id: String { "\(start.timeIntervalSinceReferenceDate)-\(end.timeIntervalSinceReferenceDate)" }

    public init(start: Date, end: Date) {
        self.start = start
        self.end = end
    }
}

public struct ScheduleDay: Identifiable, Equatable, Sendable {
    public var date: Date
    public var events: [ScheduleEvent]
    /// Useful gaps before the next busy event. The open-ended rest of a day is represented by current availability.
    public var freeSlots: [ScheduleFreeSlot]
    public var id: Date { date }

    public init(date: Date, events: [ScheduleEvent], freeSlots: [ScheduleFreeSlot]) {
        self.date = date
        self.events = events
        self.freeSlots = freeSlots
    }

    public enum Row: Identifiable, Equatable, Sendable {
        case event(ScheduleEvent)
        case free(ScheduleFreeSlot)

        public var id: String {
            switch self {
            case .event(let event): "event-\(event.id)"
            case .free(let slot): "free-\(slot.id)"
            }
        }
    }

    /// Display order, which keyboard navigation follows: `events` in planner order with free slots merged
    /// in by start (all-day events sort first).
    public var rows: [Row] {
        var rows: [Row] = []
        var slots = freeSlots.sorted { $0.start < $1.start }[...]
        for event in events {
            let start = event.isAllDay ? Date.distantPast : event.start
            while let slot = slots.first, slot.start < start {
                rows.append(.free(slot))
                slots.removeFirst()
            }
            rows.append(.event(event))
        }
        return rows + slots.map(Row.free)
    }

    /// Identifies one shown copy of an event: an event that spans midnight shows on each of its days.
    public func rowID(for event: ScheduleEvent) -> String {
        "\(event.id)@\(Int(date.timeIntervalSinceReferenceDate))"
    }
}

public enum ScheduleAvailability: Equatable, Sendable {
    case busy(ScheduleEvent)
    /// `until == nil` means free for the rest of today.
    case free(until: Date?)
}

public struct SchedulePlan: Equatable, Sendable {
    public var availability: ScheduleAvailability
    public var days: [ScheduleDay]

    public init(availability: ScheduleAvailability, days: [ScheduleDay]) {
        self.availability = availability
        self.days = days
    }
}

/// Pure schedule grouping and free/busy calculation.
public enum SchedulePlanner {
    public static let defaultDayCount = 7
    public static let minimumFreeSlot: TimeInterval = 15 * 60

    public static func plan(events: [ScheduleEvent], now: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
                            dayCount: Int = defaultDayCount) -> SchedulePlan {
        let count = max(1, dayCount)
        let today = calendar.startOfDay(for: now)
        let rangeEnd = ScheduleDates.day(count, after: today, calendar: calendar)
        let relevant = events.filter { $0.end > $0.start && $0.end > today && $0.start < rangeEnd }
        return SchedulePlan(availability: availability(events: relevant, now: now, calendar: calendar),
                            days: days(events: relevant, dates: (0..<count).map { ScheduleDates.day($0, after: today, calendar: calendar) },
                                       now: now, calendar: calendar))
    }

    /// The given local days with their events and free gaps, whatever the clock says. `now` only
    /// decides the gaps: today shows what is left of them, and a past day shows none.
    public static func days(events: [ScheduleEvent], dates: [Date], now: Date, calendar: Calendar) -> [ScheduleDay] {
        guard let first = dates.first, let last = dates.last else { return [] }
        let end = ScheduleDates.day(1, after: last, calendar: calendar)
        let relevant = events.filter { $0.end > $0.start && $0.end > first && $0.start < end }.sorted(by: eventOrder)
        let today = calendar.startOfDay(for: now)
        return dates.map { day in
            let next = ScheduleDates.day(1, after: day, calendar: calendar)
            let dayEvents = relevant.filter { $0.end > day && $0.start < next }
            let slots = day < today ? [] : freeSlots(events: dayEvents, day: day, nextDay: next,
                                                     cursor: day == today ? max(now, day) : nil)
            return ScheduleDay(date: day, events: dayEvents, freeSlots: slots)
        }
    }

    /// Whether the person is free at `now`, from the events of that day.
    public static func availability(events: [ScheduleEvent], now: Date, calendar: Calendar) -> ScheduleAvailability {
        let today = calendar.startOfDay(for: now)
        let tomorrow = ScheduleDates.day(1, after: today, calendar: calendar)
        let busy = events.filter { $0.isBusy && $0.end > $0.start && $0.end > now && $0.start < tomorrow }
        if let current = busy.filter({ $0.isAllDay || $0.start <= now })
            .sorted(by: { lhs, rhs in
                if lhs.isAllDay != rhs.isAllDay { return !lhs.isAllDay }
                if lhs.end != rhs.end { return lhs.end < rhs.end }
                return eventOrder(lhs, rhs)
            }).first {
            return .busy(current)
        }
        let next = busy.filter { !$0.isAllDay && $0.start > now }.min(by: eventOrder)
        return .free(until: next?.start)
    }

    private struct Interval {
        var start: Date
        var end: Date
    }

    private static func freeSlots(events: [ScheduleEvent], day: Date, nextDay: Date, cursor: Date?) -> [ScheduleFreeSlot] {
        // A busy all-day event makes the day unavailable. Free all-day events remain visible but do not block it.
        if events.contains(where: { $0.isBusy && $0.isAllDay }) { return [] }
        let intervals = merge(events.filter { $0.isBusy && !$0.isAllDay }.map {
            Interval(start: max($0.start, day), end: min($0.end, nextDay))
        }.filter { $0.end > $0.start })
        guard !intervals.isEmpty else { return [] }
        var result: [ScheduleFreeSlot] = []
        if var point = cursor {
            for interval in intervals where interval.end > point {
                if interval.start.timeIntervalSince(point) >= minimumFreeSlot {
                    result.append(ScheduleFreeSlot(start: point, end: interval.start))
                }
                point = max(point, interval.end)
            }
            return result
        }
        for pair in zip(intervals, intervals.dropFirst()) where pair.1.start.timeIntervalSince(pair.0.end) >= minimumFreeSlot {
            result.append(ScheduleFreeSlot(start: pair.0.end, end: pair.1.start))
        }
        return result
    }

    private static func merge(_ intervals: [Interval]) -> [Interval] {
        let sorted = intervals.sorted { $0.start == $1.start ? $0.end < $1.end : $0.start < $1.start }
        var result: [Interval] = []
        for interval in sorted {
            guard var last = result.last else {
                result.append(interval)
                continue
            }
            if interval.start <= last.end {
                last.end = max(last.end, interval.end)
                result[result.count - 1] = last
            } else {
                result.append(interval)
            }
        }
        return result
    }

    private static func eventOrder(_ lhs: ScheduleEvent, _ rhs: ScheduleEvent) -> Bool {
        if lhs.isAllDay != rhs.isAllDay { return lhs.isAllDay }
        if lhs.start != rhs.start { return lhs.start < rhs.start }
        if lhs.end != rhs.end { return lhs.end < rhs.end }
        if lhs.title != rhs.title { return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending }
        return lhs.id < rhs.id
    }
}
