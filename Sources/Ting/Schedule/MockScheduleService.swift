import Foundation
import TingCore

enum SchedulePreview {
    static func service(environment: [String: String] = ProcessInfo.processInfo.environment) -> (any ScheduleServing)? {
        #if DEBUG
        if environment["TING_MOCK_CALENDAR"] == "1" { return MockScheduleService() }
        #endif
        return nil
    }

    /// Exercise the Join flow without opening a real URL, in either schedule panel.
    static let simulateJoin: ScheduleController.OpenMeeting = { _ in true }
}

#if DEBUG
struct MockScheduleService: ScheduleServing {
    static let calendar = ScheduleCalendarInfo(id: "preview", title: "Preview Calendar", source: "Mock Data", colorHex: "EABF62")
    let startedAt: Date

    init(startedAt: Date = Date()) { self.startedAt = startedAt }

    func load(from start: Date, to end: Date, calendarIDs: [String]?) async throws -> ScheduleData {
        let events: [ScheduleEvent]
        if calendarIDs?.contains(Self.calendar.id) ?? true {
            events = [meeting("design-review", "Design review", starts: -120, ends: 480),
                      meeting("workshop", "Workshop", starts: -120, ends: 900),
                      meeting("team-sync", "Team sync", starts: 600, ends: 2_400),
                      meeting("writing-block", "Writing block", starts: 600, ends: 1_800),
                      meeting("planning", "Planning", starts: 4_200, ends: 6_000)]
                .filter { $0.start < end && $0.end > start }
        } else {
            events = []
        }
        return ScheduleData(access: .fullAccess, calendars: [Self.calendar], events: events)
    }

    func requestAccess() async throws -> ScheduleAccess { .fullAccess }

    private func meeting(_ id: String, _ title: String, starts: TimeInterval, ends: TimeInterval) -> ScheduleEvent {
        // A placeholder used only to exercise join eligibility; the preview never opens it.
        let link = ScheduleMeetingLink(url: URL(string: "https://example.invalid/preview-meeting")!, platform: .googleMeet)
        return ScheduleEvent(id: id, calendarID: Self.calendar.id, calendarTitle: Self.calendar.title,
                             calendarColorHex: Self.calendar.colorHex, title: title, meeting: link,
                             start: startedAt.addingTimeInterval(starts), end: startedAt.addingTimeInterval(ends))
    }
}
#endif
