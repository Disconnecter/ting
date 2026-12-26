import Foundation

/// The four views of My Schedule.
public enum ScheduleViewMode: String, CaseIterable, Identifiable, Sendable {
    case day, week, month, year

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .day: "Day"
        case .week: "Week"
        case .month: "Month"
        case .year: "Year"
        }
    }

    fileprivate var component: Calendar.Component {
        switch self {
        case .day: .day
        case .week: .weekOfYear
        case .month: .month
        case .year: .year
        }
    }
}

/// What the panel's keys and buttons ask My Schedule to show. A key and its button send the same command.
public enum ScheduleCommand: Equatable, Sendable {
    case show(ScheduleViewMode)
    /// Back (-1) and Forward (1) by one day, week, month or year of the current view.
    case movePeriod(Int)
    case today
    case moveDay(Int)
    case selectDate(Date)
    /// Select a date and show it in Day.
    case openDate(Date)
    case toggleTitles
}

/// A local calendar day without a time, so that it stays the same day when the time zone changes.
/// Always Gregorian: every calendar has the same day boundaries.
public struct ScheduleLocalDate: Hashable, Sendable {
    public let year: Int
    public let month: Int
    public let day: Int

    public init(_ date: Date, calendar: Calendar) {
        let parts = Self.gregorian(calendar).dateComponents([.year, .month, .day], from: date)
        year = parts.year ?? 1970
        month = parts.month ?? 1
        day = parts.day ?? 1
    }

    /// The first moment of the day, which is not midnight when the clocks change at midnight.
    public func start(in calendar: Calendar) -> Date {
        let noon = Self.gregorian(calendar).date(from: DateComponents(year: year, month: month, day: day, hour: 12))
        return calendar.startOfDay(for: noon ?? Date(timeIntervalSince1970: 0))
    }

    private static func gregorian(_ calendar: Calendar) -> Calendar {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return gregorian
    }
}

/// Date arithmetic of the views. Weeks start and days begin where the given calendar says.
public enum ScheduleDates {
    /// The start of the day `count` days after the day of `date`.
    public static func day(_ count: Int, after date: Date, calendar: Calendar) -> Date {
        let start = calendar.startOfDay(for: date)
        let moved = calendar.date(byAdding: .day, value: count, to: start) ?? start.addingTimeInterval(Double(count) * 86_400)
        return calendar.startOfDay(for: moved)
    }

    /// The start of the day one or more periods away: 31 January moves to the last day of February.
    public static func move(_ date: Date, by count: Int, in mode: ScheduleViewMode, calendar: Calendar) -> Date {
        let start = calendar.startOfDay(for: date)
        return calendar.startOfDay(for: calendar.date(byAdding: mode.component, value: count, to: start) ?? start)
    }

    /// What a view shows and loads. A month includes the days of its neighbors in its first and last week.
    public static func range(of mode: ScheduleViewMode, containing date: Date, calendar: Calendar) -> Range<Date> {
        switch mode {
        case .day:
            let start = calendar.startOfDay(for: date)
            return start..<day(1, after: start, calendar: calendar)
        case .week:
            let start = weekStart(date, calendar: calendar)
            return start..<day(7, after: start, calendar: calendar)
        case .month:
            let month = period(.month, containing: date, calendar: calendar)
            let lastDay = day(-1, after: month.upperBound, calendar: calendar)
            return weekStart(month.lowerBound, calendar: calendar)
                ..< day(7, after: weekStart(lastDay, calendar: calendar), calendar: calendar)
        case .year:
            return period(.year, containing: date, calendar: calendar)
        }
    }

    /// The start of each day in a range of whole days.
    public static func days(in range: Range<Date>, calendar: Calendar) -> [Date] {
        var days: [Date] = []
        var day = calendar.startOfDay(for: range.lowerBound)
        while day < range.upperBound {
            days.append(day)
            let next = self.day(1, after: day, calendar: calendar)
            guard next > day else { break }
            day = next
        }
        return days
    }

    /// The first day of each month of the year: 12 in the Gregorian calendar.
    public static func months(inYearOf date: Date, calendar: Calendar) -> [Date] {
        let year = period(.year, containing: date, calendar: calendar)
        var months: [Date] = []
        var month = year.lowerBound
        while month < year.upperBound {
            months.append(month)
            let next = period(.month, containing: month, calendar: calendar).upperBound
            guard next > month else { break }
            month = next
        }
        return months
    }

    /// The days of a month in rows of seven, with the days of the neighboring months that complete the rows.
    public static func weeks(inMonthOf date: Date, calendar: Calendar) -> [[Date]] {
        let days = days(in: range(of: .month, containing: date, calendar: calendar), calendar: calendar)
        return stride(from: 0, to: days.count, by: 7).map { Array(days[$0..<min($0 + 7, days.count)]) }
    }

    /// How many events touch each day of the range. An event of several days counts on each of them.
    public static func eventCounts(_ events: [ScheduleEvent], in range: Range<Date>, calendar: Calendar) -> [ScheduleLocalDate: Int] {
        var counts: [ScheduleLocalDate: Int] = [:]
        for event in events where event.end > event.start && event.end > range.lowerBound && event.start < range.upperBound {
            var day = calendar.startOfDay(for: max(event.start, range.lowerBound))
            let end = min(event.end, range.upperBound)
            while day < end {
                counts[ScheduleLocalDate(day, calendar: calendar), default: 0] += 1
                let next = self.day(1, after: day, calendar: calendar)
                guard next > day else { break }
                day = next
            }
        }
        return counts
    }

    private static func weekStart(_ date: Date, calendar: Calendar) -> Date {
        period(.weekOfYear, containing: date, calendar: calendar).lowerBound
    }

    private static func period(_ component: Calendar.Component, containing date: Date, calendar: Calendar) -> Range<Date> {
        guard let interval = calendar.dateInterval(of: component, for: date) else {
            let start = calendar.startOfDay(for: date)
            return start..<day(1, after: start, calendar: calendar)
        }
        return calendar.startOfDay(for: interval.start)..<calendar.startOfDay(for: interval.end)
    }
}

/// One copy of a timed event in a day column of Week. Minutes are what a wall clock shows, 0 to 1440,
/// so the hour lines of the seven columns match also when the clocks change.
public struct ScheduleTimelineBlock: Identifiable, Equatable, Sendable {
    /// `ScheduleDay.rowID(for:)`: each day of a longer event is its own copy.
    public let id: String
    public let event: ScheduleEvent
    public let startMinute: Double
    public let endMinute: Double
    /// Overlapping events stand side by side: this one is in lane `lane` of `laneCount`.
    public let lane: Int
    public let laneCount: Int
}

public enum ScheduleTimeline {
    public static let minutesPerDay: Double = 1_440
    /// A shorter event is drawn this long, so it can still be seen and clicked.
    public static let minimumMinutes: Double = 24

    /// The wall-clock minute of a moment within the day that starts at `day`.
    public static func minute(of date: Date, day: Date, calendar: Calendar) -> Double {
        if date <= day { return clock(day, calendar) }
        if date >= ScheduleDates.day(1, after: day, calendar: calendar) { return minutesPerDay }
        return clock(date, calendar)
    }

    /// The day's timed events, placed so that no two of them cover each other.
    public static func blocks(for day: ScheduleDay, calendar: Calendar) -> [ScheduleTimelineBlock] {
        struct Span { var event: ScheduleEvent; var start: Double; var end: Double; var lane = 0; var count = 1 }
        var spans = day.events.filter { !$0.isAllDay }.map { event -> Span in
            let start = minute(of: event.start, day: day.date, calendar: calendar)
            var end = minute(of: event.end, day: day.date, calendar: calendar)
            // The repeated hour of autumn: 1:50 to 1:10 on the clock lasts 20 minutes.
            if end <= start { end = start + event.end.timeIntervalSince(max(event.start, day.date)) / 60 }
            let shownStart = min(start, minutesPerDay - minimumMinutes)
            return Span(event: event, start: shownStart, end: min(max(end, shownStart + minimumMinutes), minutesPerDay))
        }
        spans.sort { $0.start != $1.start ? $0.start < $1.start : $0.end > $1.end }
        var group = 0
        while group < spans.count {
            // A group is a chain of overlapping events; all of them share the column's width.
            var laneEnds: [Double] = []
            var groupEnd = spans[group].end
            var index = group
            while index < spans.count, index == group || spans[index].start < groupEnd {
                let lane = laneEnds.firstIndex { $0 <= spans[index].start } ?? laneEnds.count
                if lane == laneEnds.count { laneEnds.append(spans[index].end) } else { laneEnds[lane] = spans[index].end }
                spans[index].lane = lane
                groupEnd = max(groupEnd, spans[index].end)
                index += 1
            }
            for member in group..<index { spans[member].count = laneEnds.count }
            group = index
        }
        return spans.map {
            ScheduleTimelineBlock(id: day.rowID(for: $0.event), event: $0.event, startMinute: $0.start, endMinute: $0.end,
                                  lane: $0.lane, laneCount: $0.count)
        }
    }

    private static func clock(_ date: Date, _ calendar: Calendar) -> Double {
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        return Double(parts.hour ?? 0) * 60 + Double(parts.minute ?? 0) + Double(parts.second ?? 0) / 60
    }
}
