import Foundation

/// A line the panel shows under the availability. The text is made when it is shown, so hiding titles
/// also changes a message that is already there.
public enum ScheduleNotice: Equatable, Sendable {
    case calendarChanged
    case noMeetingLink(eventTitle: String)
    case couldNotOpen(platform: String)
}

/// Every text of the My Schedule panel that could name an event: rows, tooltips, accessibility labels,
/// the availability line, messages and errors all come from here. With titles hidden none of them carries
/// the title, the location or the calendar's name; times, colors and statuses stay.
public struct SchedulePresentation: Equatable, Sendable {
    public static let hiddenTitle = "Event"

    public var hidesTitles: Bool

    public init(hidesTitles: Bool = false) {
        self.hidesTitles = hidesTitles
    }

    public func title(of event: ScheduleEvent) -> String {
        hidesTitles ? Self.hiddenTitle : event.title
    }

    /// The calendar and the location.
    public func detail(of event: ScheduleEvent) -> String? {
        guard !hidesTitles else { return nil }
        let text = [event.calendarTitle, event.location].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return text.isEmpty ? nil : text
    }

    public func availabilityTitle(_ availability: ScheduleAvailability) -> String {
        switch availability {
        case .busy(let event): hidesTitles ? "Busy" : "Busy · \(event.title)"
        case .free: "Available"
        }
    }

    public func accessibilityLabel(of event: ScheduleEvent, time: String) -> String {
        [time, Self.travel(of: event), title(of: event), hidesTitles ? nil : event.calendarTitle, event.rsvp?.title,
         event.isBusy ? nil : "Free", hidesTitles ? nil : event.location, event.meeting?.platform.title]
            .compactMap { $0 }.joined(separator: ", ")
    }

    /// The tooltip of an event that has no room for its text in the grid.
    public func tooltip(of event: ScheduleEvent, time: String) -> String {
        [title(of: event), [time, Self.travel(of: event), event.rsvp?.title].compactMap { $0 }.joined(separator: " · "),
         detail(of: event), event.meeting.map { "Double-click to join \($0.platform.title)" }]
            .compactMap { $0 }.joined(separator: "\n")
    }

    public func text(of notice: ScheduleNotice) -> String {
        switch notice {
        case .calendarChanged: "Calendar changed. Try again after it refreshes."
        case .noMeetingLink(let title): "No meeting link found in \(hidesTitles ? "this event" : title)."
        case .couldNotOpen(let platform): "Could not open the \(platform) meeting."
        }
    }

    /// The system wrote the error, so with titles hidden its text is not trusted to leave them out.
    public func errorDetail(_ description: String) -> String {
        hidesTitles ? "Details are hidden together with event titles." : description
    }

    /// `25m travel`, or nil without a valid travel time.
    public static func travel(of event: ScheduleEvent) -> String? {
        event.validTravelDuration.map { "\(duration(max(60, $0.rounded(.up)))) travel" }
    }

    /// `45m`, `2h` or `1h 30m`.
    public static func duration(_ seconds: TimeInterval) -> String {
        // The upper bound keeps an absurd but finite value convertible.
        let minutes = Int(min(max(0, seconds), 1e9) / 60)
        let (hours, rest) = (minutes / 60, minutes % 60)
        if hours == 0 { return "\(rest)m" }
        return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }
}
