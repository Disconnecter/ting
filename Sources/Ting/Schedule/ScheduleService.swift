import AppKit
import EventKit
import Foundation
import Observation
import TingCore

protocol ScheduleServing: Sendable {
    var mayUseCachedEvents: Bool { get }
    func load(from start: Date, to end: Date, calendarIDs: [String]?, meetingHosts: [ScheduleMeetingHost]) async throws -> ScheduleData
    func requestAccess() async throws -> ScheduleAccess
}

extension ScheduleServing {
    var mayUseCachedEvents: Bool { true }
    func load(from start: Date, to end: Date, calendarIDs: [String]?) async throws -> ScheduleData {
        try await load(from: start, to: end, calendarIDs: calendarIDs, meetingHosts: [])
    }
}

actor EventKitScheduleService: ScheduleServing {
    private let store = EKEventStore()

    nonisolated var mayUseCachedEvents: Bool { Self.access().canRead }

    func requestAccess() async throws -> ScheduleAccess {
        _ = try await store.requestFullAccessToEvents()
        return Self.access()
    }

    func load(from start: Date, to end: Date, calendarIDs: [String]?, meetingHosts: [ScheduleMeetingHost]) async throws -> ScheduleData {
        // Fast browsing cancels the reads it has overtaken; those still waiting for the actor end here.
        try Task.checkCancellation()
        let access = Self.access()
        guard access.canRead else { return ScheduleData(access: access) }
        let eventCalendars = store.calendars(for: .event)
        let calendars = eventCalendars.map(Self.calendarInfo).sorted {
            if $0.source != $1.source { return $0.source.localizedCaseInsensitiveCompare($1.source) == .orderedAscending }
            return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
        let selected: [EKCalendar]
        if let calendarIDs {
            let ids = Set(calendarIDs)
            selected = eventCalendars.filter { ids.contains($0.calendarIdentifier) }
        } else {
            selected = eventCalendars
        }
        guard !selected.isEmpty else { return ScheduleData(access: access, calendars: calendars) }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: selected)
        let events = store.events(matching: predicate)
            .filter { $0.status != .canceled }
            .map { Self.event($0, meetingHosts: meetingHosts) }
        return ScheduleData(access: access, calendars: calendars, events: events)
    }

    private static func access() -> ScheduleAccess {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .notDetermined: .notDetermined
        case .restricted: .restricted
        case .denied: .denied
        case .writeOnly: .writeOnly
        case .fullAccess: .fullAccess
        @unknown default: .denied
        }
    }

    private static func calendarInfo(_ calendar: EKCalendar) -> ScheduleCalendarInfo {
        ScheduleCalendarInfo(id: calendar.calendarIdentifier, title: calendar.title,
                             source: calendar.source.title, colorHex: colorHex(calendar.cgColor))
    }

    private static func event(_ event: EKEvent, meetingHosts: [ScheduleMeetingHost]) -> ScheduleEvent {
        let calendar = event.calendar
        let baseID = event.eventIdentifier ?? event.calendarItemIdentifier
        let occurrence = Int(event.startDate.timeIntervalSinceReferenceDate)
        let location = event.location?.trimmingCharacters(in: .whitespacesAndNewlines)
        let meeting = ScheduleMeetingDetector.find(eventURL: event.url, location: location, notes: event.notes,
                                                   meetingHosts: meetingHosts)
        let participantStatus = event.attendees?.first(where: \.isCurrentUser)?.participantStatus
        let rsvp = response(for: participantStatus)
        // No `travelDuration`: EventKit has no public property for travel time.
        return ScheduleEvent(
            id: "\(baseID)-\(occurrence)", calendarID: calendar?.calendarIdentifier ?? "",
            calendarTitle: calendar?.title ?? "Calendar",
            calendarColorHex: calendar.map { colorHex($0.cgColor) } ?? "888888",
            title: event.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "Untitled event",
            location: location?.nilIfEmpty, meeting: meeting, start: event.startDate, end: event.endDate,
            isAllDay: event.isAllDay, isBusy: event.availability != .free, rsvp: rsvp,
            calendarItemID: event.calendarItemIdentifier, eventURL: event.url, isDeclined: participantStatus == .declined)
    }

    static func response(for status: EKParticipantStatus?) -> ScheduleRSVP? {
        switch status {
        case .accepted: .accepted
        case .tentative: .tentative
        case .pending: .pending
        case .declined: .declined
        default: nil
        }
    }

    private static func colorHex(_ cgColor: CGColor) -> String {
        guard let color = NSColor(cgColor: cgColor)?.usingColorSpace(.sRGB) else { return "888888" }
        return String(format: "%02X%02X%02X", Int((color.redComponent * 255).rounded()),
                      Int((color.greenComponent * 255).rounded()), Int((color.blueComponent * 255).rounded()))
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// Tests and offscreen previews never touch the person's Calendar database.
struct ScheduleUnavailableService: ScheduleServing {
    func load(from start: Date, to end: Date, calendarIDs: [String]?, meetingHosts: [ScheduleMeetingHost]) async throws -> ScheduleData {
        ScheduleData(access: .notDetermined)
    }

    func requestAccess() async throws -> ScheduleAccess { .denied }
}

/// What My Schedule shows, and the snapshot selecta reads. Both come from one load path with one serial:
/// the events of the view follow the browsed date, the snapshot always covers the days from the real today.
@MainActor
@Observable
final class ScheduleModel {
    typealias Row = (id: String, event: ScheduleEvent, day: Date)

    /// The panel's width less its margins: a large `textScale` widens the card only this far.
    var maxCardWidth: CGFloat = .infinity
    private(set) var access: ScheduleAccess = .notDetermined
    private(set) var calendars: [ScheduleCalendarInfo] = []
    /// Events of the shown range, which starts and ends with the view.
    private(set) var events: [ScheduleEvent] = []
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var now = Date()
    private(set) var isOpen = false
    /// A row ID (`ScheduleDay.rowID(for:)`), so each day's copy of a multi-day event is its own stop.
    private(set) var selectedRowID: String?
    private(set) var notice: ScheduleNotice?
    private(set) var viewMode = ScheduleViewMode.week
    /// Only in memory: a new Ting starts with titles visible.
    private(set) var titlesHidden = false
    private(set) var calendar = Calendar.autoupdatingCurrent
    private(set) var viewRange: Range<Date>
    /// The days of Day, Week and Month; Year has only `eventCounts`.
    private(set) var days: [ScheduleDay] = []
    private(set) var eventCounts: [ScheduleLocalDate: Int] = [:]
    /// Event rows that ↑ and ↓ walk, in the order the view shows them.
    private(set) var navigableRows: [Row] = []
    private(set) var availability = ScheduleAvailability.free(until: nil)
    var showHeader = true
    var selectedCalendarIDs: [String]?
    var meetingHosts: [ScheduleMeetingHost] = []

    private var selectedDay: ScheduleLocalDate
    @ObservationIgnored private var followsToday = true
    /// The events from today on that availability and selecta use, whatever date the panel shows.
    @ObservationIgnored private var glanceEvents: [ScheduleEvent] = []
    @ObservationIgnored private var selectaCurrentPercent = SelectaCurrentEventPercent.half
    @ObservationIgnored private let service: any ScheduleServing
    @ObservationIgnored private var refreshSerial = 0
    @ObservationIgnored private var loadingRange: Range<Date>?
    // A successful load can report denied access without producing a glance snapshot.
    @ObservationIgnored private var loadedRange: Range<Date>?
    @ObservationIgnored private var snapshotRange: Range<Date>?
    @ObservationIgnored private var loadingViewRange: Range<Date>?
    private var loadedViewRange: Range<Date>?
    /// A refresh that browsing overtook still owes selecta a new snapshot: the next load brings it.
    @ObservationIgnored private var needsGlanceReload = false
    @ObservationIgnored private var storeRevision = 0
    @ObservationIgnored private(set) var isSnapshotStale = false
    @ObservationIgnored private(set) var isViewStale = false

    init(service: any ScheduleServing) {
        self.service = service
        let calendar = Calendar.autoupdatingCurrent
        let now = Date()
        selectedDay = ScheduleLocalDate(now, calendar: calendar)
        viewRange = ScheduleDates.range(of: .week, containing: now, calendar: calendar)
        rebuild()
    }

    var presentation: SchedulePresentation { SchedulePresentation(hidesTitles: titlesHidden) }
    var message: String? { notice.map(presentation.text(of:)) }
    /// The start of the date the views show and Back, Forward and Today move.
    var selectedDate: Date { selectedDay.start(in: calendar) }
    var isViewLoaded: Bool { loadedViewRange == viewRange }

    var selectedEvent: ScheduleEvent? { selectedRow?.event }
    var selectedEventID: String? { selectedEvent?.id }
    var selectedRow: Row? {
        guard let selectedRowID else { return nil }
        return navigableRows.first { $0.id == selectedRowID }
    }

    func configure(_ config: Config) {
        showHeader = config.showPanelHeader
        selectaCurrentPercent = config.schedule.selectaCurrentPercent
        if selectedCalendarIDs != config.schedule.calendars || meetingHosts != config.schedule.meetingHosts {
            invalidateLoads()
            selectedCalendarIDs = config.schedule.calendars
            meetingHosts = config.schedule.meetingHosts
            rebuild()
            reconcileSelection()
        }
    }

    private func invalidateLoads() {
        loadingRange = nil
        loadedRange = nil
        snapshotRange = nil
        loadingViewRange = nil
        loadedViewRange = nil
        refreshSerial += 1
        isLoading = false
    }

    func calendarStoreDidChange() {
        // Keep the last rows for display, but do not use them for actions.
        storeRevision += 1
        isSnapshotStale = true
        isViewStale = true
    }

    func glance(at date: Date) -> ScheduleGlance? {
        guard access.canRead, service.mayUseCachedEvents, let snapshotRange, snapshotRange.contains(date),
              calendars.contains(where: { calendarIsSelected($0.id) }) else { return nil }
        return ScheduleGlance(events: glanceEvents.filter { calendarIsSelected($0.calendarID) }, now: date,
                              currentPercent: selectaCurrentPercent)
    }

    // MARK: Clock and view

    /// The real clock. The shown date follows it over midnight only while it is today.
    func updateNow(_ date: Date = Date(), calendar: Calendar = .autoupdatingCurrent) {
        guard now != date || self.calendar != calendar else { return }
        now = date
        self.calendar = calendar
        if followsToday { selectedDay = ScheduleLocalDate(date, calendar: calendar) }
        viewDidChange()
    }

    func setOpen(_ open: Bool) {
        isOpen = open
        guard open else { return }
        notice = nil
        // The panel opens on today, in the view and with the title setting it was closed with.
        setSelectedDay(ScheduleLocalDate(now, calendar: calendar))
        viewDidChange()
    }

    func perform(_ command: ScheduleCommand) {
        switch command {
        case .show(let mode):
            guard mode != viewMode else { return }
            viewMode = mode
            viewDidChange()
        case .movePeriod(let count):
            moveDate(to: ScheduleDates.move(selectedDate, by: count, in: viewMode, calendar: calendar))
        case .today: moveDate(to: now)
        case .moveDay(let count): moveDate(to: ScheduleDates.day(count, after: selectedDate, calendar: calendar))
        case .selectDate(let date): moveDate(to: date)
        case .openDate(let date):
            viewMode = .day
            moveDate(to: date)
        case .toggleTitles: titlesHidden.toggle()
        }
    }

    private func moveDate(to date: Date) {
        setSelectedDay(ScheduleLocalDate(date, calendar: calendar))
        notice = nil
        // An event of the new date stays selected; another date starts with its own events.
        if let row = selectedRow, ScheduleLocalDate(row.day, calendar: calendar) != selectedDay { selectedRowID = nil }
        viewDidChange()
    }

    private func setSelectedDay(_ day: ScheduleLocalDate) {
        selectedDay = day
        followsToday = day == ScheduleLocalDate(now, calendar: calendar)
    }

    private func viewDidChange() {
        let range = ScheduleDates.range(of: viewMode, containing: selectedDate, calendar: calendar)
        if range != viewRange {
            viewRange = range
            loadedViewRange = nil
            error = nil
            // What is already known shows at once; the load completes it.
            var seen = Set<String>()
            events = Self.events(events + glanceEvents, in: range).filter { seen.insert($0.id).inserted }
        }
        rebuild()
        reconcileSelection()
    }

    private func rebuild() {
        let shown = events.filter { calendarIsSelected($0.calendarID) }
        availability = SchedulePlanner.availability(events: glanceEvents.filter { calendarIsSelected($0.calendarID) },
                                                    now: now, calendar: calendar)
        if viewMode == .year {
            days = []
            eventCounts = ScheduleDates.eventCounts(shown, in: viewRange, calendar: calendar)
        } else {
            days = SchedulePlanner.days(events: shown, dates: ScheduleDates.days(in: viewRange, calendar: calendar),
                                        now: now, calendar: calendar)
            eventCounts = [:]
        }
        // Month lists the events of the selected date under its grid.
        let listed = viewMode == .month ? days.filter { $0.date == selectedDate } : days
        navigableRows = listed.flatMap { day in day.events.map { (day.rowID(for: $0), $0, day.date) } }
    }

    // MARK: Selection

    func select(_ rowID: String) {
        guard let row = navigableRows.first(where: { $0.id == rowID }) else { return }
        select(row)
    }

    private func select(_ row: Row) {
        selectedRowID = row.id
        // The row is in the shown range, so only the highlighted date moves with it.
        setSelectedDay(ScheduleLocalDate(row.day, calendar: calendar))
        notice = nil
    }

    /// Shows a loaded event wherever it is: selecta's event can be outside the browsed dates.
    func selectEvent(_ eventID: String) {
        let copies = navigableRows.filter { $0.event.id == eventID }
        if let row = copies.first(where: { $0.day == calendar.startOfDay(for: now) }) ?? copies.first { return select(row) }
        guard let event = (glanceEvents + events).first(where: { $0.id == eventID }) else { return }
        if viewMode == .year { viewMode = .day }
        let today = calendar.startOfDay(for: now)
        moveDate(to: event.start < today && event.end > today ? today : event.start)
        if let row = navigableRows.first(where: { $0.event.id == eventID && $0.day == selectedDate }) { select(row) }
    }

    /// ↑ and ↓: events, or weeks in Year, which has no event rows.
    func moveSelection(by delta: Int) {
        if viewMode == .year {
            // Page Up and Page Down come as 8 rows.
            return moveDate(to: ScheduleDates.day(delta * 7, after: selectedDate, calendar: calendar))
        }
        let rows = navigableRows
        guard !rows.isEmpty else { return }
        if let current = rows.firstIndex(where: { $0.id == selectedRowID }) {
            select(rows[min(max(current + delta, 0), rows.count - 1)])
        } else if delta > 0 {
            select(rows.first { $0.day >= selectedDate } ?? rows[rows.count - 1])
        } else {
            select(rows.last { $0.day <= selectedDate } ?? rows[0])
        }
    }

    private func reconcileSelection() {
        if let selectedRowID, navigableRows.contains(where: { $0.id == selectedRowID }) { return }
        let onDate = navigableRows.filter { $0.day == selectedDate }
        let upcoming = onDate.first { $0.event.end > now }
            // Nothing more today: ↩ stays with the next event of the week.
            ?? (followsToday ? navigableRows.first { $0.day > selectedDate && $0.event.end > now } : nil)
        selectedRowID = (upcoming ?? onDate.first)?.id
    }

    func show(_ notice: ScheduleNotice) { self.notice = notice }

    // MARK: Loading

    /// The view shows another range than the one that is loaded or on its way.
    var needsViewLoad: Bool { loadedViewRange != viewRange && loadingViewRange != viewRange }

    /// A new day or time zone moved selecta's window, or a load failed.
    var needsLoad: Bool {
        let window = Self.glanceWindow(at: now, calendar: calendar)
        return needsViewLoad || (loadedRange != window && loadingRange != window)
    }

    private static func glanceWindow(at date: Date, calendar: Calendar) -> Range<Date> {
        let start = calendar.startOfDay(for: date)
        return start..<ScheduleDates.day(SchedulePlanner.defaultDayCount, after: start, calendar: calendar)
    }

    private static func events(_ events: [ScheduleEvent], in range: Range<Date>) -> [ScheduleEvent] {
        events.filter { $0.end > range.lowerBound && $0.start < range.upperBound }
    }

    /// Reads selecta's days again and, unless the panel is closed, the shown range.
    func refresh(at date: Date = Date(), calendar: Calendar = .autoupdatingCurrent, includingView: Bool = true) async {
        updateNow(date, calendar: calendar)
        needsGlanceReload = true
        await load(includingView: includingView)
    }

    /// Reads the shown range after browsing. Selecta's snapshot stays, unless it is missing or stale.
    func loadView() async { await load(includingView: true) }

    private func load(includingView: Bool) async {
        refreshSerial += 1
        let serial = refreshSerial
        let revision = storeRevision
        // Only the newest load of an unchanged calendar may change anything, whether it succeeds or fails.
        var isCurrent: Bool { serial == refreshSerial && revision == storeRevision && !Task.isCancelled }
        let window = Self.glanceWindow(at: now, calendar: calendar)
        let view = viewRange
        let readsGlance = needsGlanceReload || isSnapshotStale || loadedRange != window
        isLoading = true
        loadingRange = readsGlance ? window : nil
        loadingViewRange = includingView ? view : nil
        defer {
            if serial == refreshSerial {
                loadingRange = nil
                loadingViewRange = nil
                isLoading = false
            }
        }
        func read(_ range: Range<Date>) async throws -> ScheduleData {
            try await service.load(from: range.lowerBound, to: range.upperBound, calendarIDs: selectedCalendarIDs,
                                   meetingHosts: meetingHosts)
        }
        do {
            // Ranges that touch are one read. A distant one is its own, and its failure keeps the snapshot.
            let together = includingView && view.lowerBound <= window.upperBound && window.lowerBound <= view.upperBound
            if readsGlance {
                let data = try await read(together ? min(view.lowerBound, window.lowerBound)..<max(view.upperBound, window.upperBound)
                                          : window)
                guard isCurrent else { return }
                takeGlance(data, window: window)
                if together || !data.access.canRead {
                    if includingView { takeView(data, range: view) }
                    return finishLoad()
                }
            }
            if includingView {
                let data = try await read(view)
                guard isCurrent else { return }
                takeView(data, range: view)
            }
            finishLoad()
        } catch {
            guard isCurrent, !(error is CancellationError) else { return }
            let description = error.localizedDescription
            if self.error != description { self.error = description }
        }
    }

    private func takeAccess(_ data: ScheduleData) {
        if access != data.access { access = data.access }
        if calendars != data.calendars { calendars = data.calendars }
    }

    private func takeGlance(_ data: ScheduleData, window: Range<Date>) {
        takeAccess(data)
        glanceEvents = Self.events(data.events, in: window)
        loadedRange = window
        snapshotRange = data.access.canRead ? window : nil
        isSnapshotStale = false
        needsGlanceReload = false
        rebuild()
    }

    private func takeView(_ data: ScheduleData, range: Range<Date>) {
        takeAccess(data)
        let shown = Self.events(data.events, in: range)
        if events != shown { events = shown }
        loadedViewRange = range
        isViewStale = false
        rebuild()
        reconcileSelection()
    }

    private func finishLoad() {
        if notice != nil { notice = nil }
        if error != nil { error = nil }
    }

    func requestAccess() async {
        isLoading = true
        do {
            access = try await service.requestAccess()
            error = nil
            await refresh()
        } catch {
            self.error = error.localizedDescription
            isLoading = false
        }
    }

    func calendarIsSelected(_ id: String) -> Bool {
        selectedCalendarIDs?.contains(id) ?? true
    }
}
