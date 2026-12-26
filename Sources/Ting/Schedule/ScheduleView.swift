import BobukUI
import SwiftUI
import TingCore

struct ScheduleView: View {
    let model: ScheduleModel
    let onRefresh: () -> Void
    let onRequestAccess: () -> Void
    let onOpenPrivacy: () -> Void
    let onSelect: (String) -> Void
    let onJoin: (String) -> Void
    /// ↩: join the selected event's meeting.
    let onJoinSelected: () -> Void
    let onClose: () -> Void
    /// The gear: the actions menu.
    let onShowActions: () -> Void
    /// The view switch, the period buttons, dates and the title switch.
    var perform: (ScheduleCommand) -> Void = { _ in }

    var body: some View {
        ScheduleCard(model: model, onRefresh: onRefresh, onRequestAccess: onRequestAccess,
                     onOpenPrivacy: onOpenPrivacy, onSelect: onSelect, onJoin: onJoin,
                     onShowActions: onShowActions, perform: perform,
                     footer: Self.actions(model: model, onJoinSelected: onJoinSelected, onRefresh: onRefresh,
                                          onClose: onClose, perform: perform).footerCommands)
            .environment(\.calendar, model.calendar)
            .tingPanelTextScale()
    }

    /// What My Schedule and its selected event can do (`PanelActions.schedule`), each with the handler
    /// its key calls: ↩ `onJoinSelected`, ⌘R `onRefresh`, H `perform(.toggleTitles)`, Esc `onClose`.
    static func actions(model: ScheduleModel, onJoinSelected: @escaping () -> Void, onRefresh: @escaping () -> Void,
                        onClose: @escaping () -> Void,
                        perform: @escaping (ScheduleCommand) -> Void = { _ in }) -> [PanelMenuAction] {
        let state = PanelActions.ScheduleState(hasSelection: model.selectedEvent != nil,
                                               canJoin: model.selectedEvent?.meeting != nil,
                                               opensDay: model.viewMode == .year, titlesHidden: model.titlesHidden)
        return PanelMenuAction.list(PanelActions.schedule(state)) { id in
            switch id {
            case .join, .openDay: onJoinSelected()
            case .toggleTitles: perform(.toggleTitles)
            case .refresh: onRefresh()
            case .close: onClose()
            default: break
            }
        }
    }

    /// The footer: ↩ and Esc. ⌘R is in the actions menu (#99) and on the header's refresh button.
    static func footerCommands(model: ScheduleModel, onJoinSelected: @escaping () -> Void, onRefresh: @escaping () -> Void,
                               onClose: @escaping () -> Void) -> [PanelFooterCommand] {
        actions(model: model, onJoinSelected: onJoinSelected, onRefresh: onRefresh, onClose: onClose).footerCommands
    }
}

private struct ScheduleCard: View {
    @Bindable var model: ScheduleModel
    let onRefresh: () -> Void
    let onRequestAccess: () -> Void
    let onOpenPrivacy: () -> Void
    let onSelect: (String) -> Void
    let onJoin: (String) -> Void
    let onShowActions: () -> Void
    let perform: (ScheduleCommand) -> Void
    let footer: [PanelFooterCommand]
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.showHeader {
                HStack(spacing: 8) {
                    TingMark(size: 14)
                    MonoLabel("Ting  ·  My Schedule", size: 10, tracking: 2).foregroundStyle(Color.tingAmber)
                    Spacer(minLength: 0)
                    if model.isLoading { ProgressView().controlSize(.small) }
                    GlyphButton(.reload, label: "Refresh", help: "Refresh · ⌘R", palette: TingPickerStyle.palette,
                                width: 22, height: 22, glyphSize: 13, action: onRefresh)
                }
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 14)
            }
            if model.error != nil || model.access.canRead {
                ScheduleToolbar(mode: model.viewMode, date: model.selectedDate, range: model.viewRange,
                                titlesHidden: model.titlesHidden, perform: perform)
                    .padding(.bottom, 10)
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            PanelFooter(commands: footer, settings: .actions(onShowActions))
        }
        .foregroundStyle(Color.tingInk)
        .padding(.horizontal, 20)
        .padding(.top, model.showHeader ? 20 : 18)
        .padding(.bottom, 16)
        // The panel sets the width on open and while it is dragged; offscreen renders use the narrowest one.
        .frame(width: model.maxCardWidth.isFinite ? model.maxCardWidth : SchedulePanelSize.minimumWidth(textScale: scale))
        .pickerPanel(palette: TingPickerStyle.palette)
        .background {
            RoundedRectangle(cornerRadius: PickerMetrics.panelRadius, style: .continuous)
                .fill(Color.tingPanel)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("My Schedule")
    }

    @ViewBuilder private var content: some View {
        if let error = model.error {
            ScheduleMessage(symbol: "exclamationmark.triangle", title: "Calendar could not be loaded",
                            detail: model.presentation.errorDetail(error),
                            button: "Try Again", action: onRefresh)
        } else {
            switch model.access {
            case .notDetermined:
                ScheduleMessage(symbol: "calendar.badge.plus", title: "See your schedule in Ting",
                                detail: "Allow read access to macOS Calendar. Ting does not change events or store their contents.",
                                button: "Allow Calendar Access", action: onRequestAccess)
            case .denied, .restricted, .writeOnly:
                ScheduleMessage(symbol: "calendar.badge.exclamationmark", title: "Calendar access is off",
                                detail: "Give Ting full Calendar access in System Settings to show events and availability.",
                                button: "Open Calendar Privacy", action: onOpenPrivacy)
            case .fullAccess:
                ScheduleContent(model: model, onSelect: onSelect, onJoin: onJoin, perform: perform)
            }
        }
    }
}

private struct ScheduleMessage: View {
    let symbol: String
    let title: String
    let detail: String
    let button: String
    let action: () -> Void
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).scaledFont(size: 28, weight: .light).foregroundStyle(Color.tingAmber)
                .accessibilityHidden(true)
            Text(title).scaledFont(size: 16, weight: .semibold)
            Text(detail).scaledFont(size: 12).foregroundStyle(Color.tingMuted).multilineTextAlignment(.center)
                .frame(maxWidth: 380 * scale)
            Button(button, action: action).buttonStyle(.tingQuiet(prominent: true))
        }
        .frame(maxWidth: .infinity, minHeight: 300)
        .accessibilityElement(children: .contain)
    }
}

private struct ScheduleContent: View {
    let model: ScheduleModel
    let onSelect: (String) -> Void
    let onJoin: (String) -> Void
    let perform: (ScheduleCommand) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AvailabilityCard(availability: model.availability, now: model.now, presentation: model.presentation)
            if let message = model.message {
                Label(message, systemImage: "exclamationmark.circle")
                    .scaledFont(size: 11.5).foregroundStyle(Color.tingAmber)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.updatesFrequently)
            }
            if model.calendars.isEmpty {
                empty("No calendars are available in macOS Calendar.")
            } else if model.selectedCalendarIDs?.isEmpty == true {
                empty("No calendars are selected. Choose calendars in Settings › My Schedule.")
            } else {
                Group {
                    switch model.viewMode {
                    case .day, .month: ScheduleListView(model: model, onSelect: onSelect, onJoin: onJoin, perform: perform)
                    case .week: ScheduleWeekView(model: model, onSelect: onSelect, onJoin: onJoin, perform: perform)
                    case .year: ScheduleYearView(model: model, perform: perform)
                    }
                }
                .frame(minHeight: 200, maxHeight: .infinity)
            }
        }
    }

    private func empty(_ text: String) -> some View {
        Text(text).scaledFont(size: 12).foregroundStyle(Color.tingMuted)
            .frame(maxWidth: .infinity, minHeight: 160, alignment: .center)
    }
}

/// Day: the events of the selected date. Month: its grid, then the same list for the date picked in it.
private struct ScheduleListView: View {
    let model: ScheduleModel
    let onSelect: (String) -> Void
    let onJoin: (String) -> Void
    let perform: (ScheduleCommand) -> Void

    @State private var rowFrames = RowFrames()

    private var day: ScheduleDay? { model.days.first { $0.date == model.selectedDate } }
    private var firstRowID: String? { day.flatMap { day in day.events.first.map(day.rowID(for:)) } }

    /// A row already in full view never moves the list. The first event brings the day's header along.
    private func scrollTarget(for rowID: String) -> String {
        guard let day, rowID == firstRowID, !rowFrames.isFullyVisible(rowID) else { return rowID }
        return ScheduleDayView.headID(day)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    if model.viewMode == .month {
                        ScheduleMonthGrid(model: model, onSelectDate: { perform(.selectDate($0)) })
                    }
                    if let day {
                        ScheduleDayView(day: day, now: model.now, isLoaded: model.isViewLoaded, selectedRowID: model.selectedRowID,
                                        presentation: model.presentation, onSelect: onSelect, onJoin: onJoin,
                                        onFirstRowFrame: { rowFrames.frames[$0] = $1 })
                    }
                }
                .padding(.vertical, 2)
                // Days keep their place; the scroller sits in the gutter at the card's edge.
                .padding(.horizontal, 20)
            }
            .scrollIndicators(.automatic)
            .coordinateSpace(name: ScheduleDayView.scrollSpace)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowFrames.viewportHeight = $0 }
            // Another date or a refresh replaces the first event: drop frames of rows that are gone.
            .onChange(of: firstRowID) { rowFrames.keep(Set([firstRowID].compactMap { $0 })) }
            .padding(.horizontal, -20)
            // Minimal scroll, as in native lists: rows already in view stay where they are.
            .onChange(of: model.selectedRowID) {
                if let id = model.selectedRowID { proxy.scrollTo(scrollTarget(for: id)) }
            }
            .accessibilityLabel(model.viewMode == .month ? "Month and events of the selected date" : "Events of the selected date")
        }
    }
}

/// Where each day's first event sits in the scroll view. A plain class, so a scroll does not redraw the list.
@MainActor
private final class RowFrames {
    var frames: [String: CGRect] = [:]
    var viewportHeight: CGFloat = 0

    func isFullyVisible(_ rowID: String) -> Bool {
        guard let frame = frames[rowID] else { return false }
        return frame.minY >= -0.5 && frame.maxY <= viewportHeight + 0.5
    }

    func keep(_ rowIDs: Set<String>) {
        frames = frames.filter { rowIDs.contains($0.key) }
    }
}

private struct AvailabilityCard: View {
    let availability: ScheduleAvailability
    let now: Date
    let presentation: SchedulePresentation
    @Environment(\.panelTextScale) private var scale
    @Environment(\.calendar) private var calendar

    var body: some View {
        // One line, so that the views keep the height; the time never gives way to a long title.
        HStack(spacing: 10) {
            Circle().fill(isBusy ? Color.tingAmber : Color.green.opacity(0.8)).frame(width: 9 * scale, height: 9 * scale)
                .accessibilityHidden(true)
            Text(title).scaledFont(size: 14, weight: .semibold).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            Text(detail).scaledFont(size: 11).foregroundStyle(Color.tingMuted).lineLimit(1).fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.tingInk.opacity(0.055)))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.tingStroke.opacity(0.55), lineWidth: 0.75))
        .help("\(title)\n\(detail)")
        .accessibilityElement(children: .combine)
    }

    private var isBusy: Bool {
        if case .busy = availability { return true }
        return false
    }

    private var title: String { presentation.availabilityTitle(availability) }

    private var detail: String {
        switch availability {
        case .busy(let event):
            return event.isAllDay ? "Busy all day" : "Until \(ScheduleFormat.time(event.end, calendar))"
        case .free(let until):
            guard let until else { return "Free for the rest of today" }
            return "Free for \(ScheduleFormat.duration(from: now, to: until)) · until \(ScheduleFormat.time(until, calendar))"
        }
    }
}

private struct ScheduleDayView: View {
    let day: ScheduleDay
    let now: Date
    /// False while the date's events are still being read.
    let isLoaded: Bool
    let selectedRowID: String?
    let presentation: SchedulePresentation
    let onSelect: (String) -> Void
    let onJoin: (String) -> Void
    let onFirstRowFrame: (String, CGRect) -> Void

    static let scrollSpace = "schedule-scroll"
    @Environment(\.calendar) private var calendar

    /// Scroll target for the header plus the rows up to the first event.
    static func headID(_ day: ScheduleDay) -> String {
        "day-head@\(Int(day.date.timeIntervalSinceReferenceDate))"
    }

    var body: some View {
        let rows = day.rows
        let headCount = (rows.firstIndex { if case .event = $0 { true } else { false } } ?? rows.count - 1) + 1
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(ScheduleFormat.day(day.date, now: now, calendar)).scaledFont(size: 12, weight: .semibold)
                    Rectangle().fill(Color.tingStroke.opacity(0.45)).frame(height: 0.75)
                }
                if rows.isEmpty {
                    Text(isLoaded ? "No events" : "Loading…").scaledFont(size: 11).foregroundStyle(Color.tingMuted).padding(.leading, 94)
                }
                // The head ends with the day's first event, the only row whose frame is needed.
                ForEach(rows.prefix(headCount)) { rowView($0, measured: true) }
            }
            .id(Self.headID(day))
            ForEach(rows.dropFirst(headCount)) { rowView($0, measured: false) }
        }
    }

    @ViewBuilder
    private func rowView(_ row: ScheduleDay.Row, measured: Bool) -> some View {
        switch row {
        case .event(let event):
            let rowID = day.rowID(for: event)
            let eventRow = ScheduleEventRow(event: event, now: now, selected: rowID == selectedRowID, presentation: presentation,
                                            onSelect: { onSelect(rowID) }, onJoin: { onJoin(rowID) })
                .id(rowID)
            if measured {
                eventRow.onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.scrollSpace)) } action: {
                    onFirstRowFrame(rowID, $0)
                }
            } else {
                eventRow
            }
        case .free(let slot): ScheduleFreeRow(slot: slot)
        }
    }
}

private struct ScheduleEventRow: View {
    let event: ScheduleEvent
    let now: Date
    let selected: Bool
    let presentation: SchedulePresentation
    let onSelect: () -> Void
    let onJoin: () -> Void
    @Environment(\.panelTextScale) private var scale
    @Environment(\.calendar) private var calendar

    var body: some View {
        Button(action: onSelect) {
            PickerRow(selected: selected, palette: TingPickerStyle.palette) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(event.isAllDay ? "all day" : ScheduleFormat.range(event.start, event.end, calendar))
                            .scaledFont(size: 10.5, design: .monospaced).foregroundStyle(Color.tingMuted)
                        if let travel = SchedulePresentation.travel(of: event) {
                            Text(travel).scaledFont(size: 9.5).foregroundStyle(Color.tingMuted).lineLimit(1)
                        }
                    }
                    .multilineTextAlignment(.trailing)
                    .frame(width: 84 * scale, alignment: .trailing)
                    RoundedRectangle(cornerRadius: 2).fill(ScheduleFormat.color(event.calendarColorHex))
                        .frame(width: 4, height: 30 * scale).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(presentation.title(of: event)).scaledFont(size: 12.5, weight: isCurrent ? .semibold : .medium).lineLimit(2)
                            if let response = event.rsvp {
                                ScheduleRSVPBadge(response: response).scaledFont(size: 10, weight: .medium)
                            }
                            if !event.isBusy {
                                Text("free").scaledFont(size: 9, weight: .semibold).foregroundStyle(Color.tingMuted)
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(Capsule().fill(Color.tingInk.opacity(0.06)))
                            }
                        }
                        if let detail = presentation.detail(of: event) {
                            Text(detail).scaledFont(size: 10.5).foregroundStyle(Color.tingMuted).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 6)
                    if let meeting = event.meeting {
                        HStack(spacing: 4) {
                            Image(systemName: "video.fill").accessibilityHidden(true)
                            Text(meeting.platform.title)
                        }
                        .scaledFont(size: 9.5, weight: .semibold)
                        .foregroundStyle(Color.tingAmber)
                        .lineLimit(1)
                    }
                    if selected {
                        Image(systemName: event.meeting == nil ? "checkmark" : "arrow.up.right")
                            .scaledFont(size: 10, weight: .semibold).foregroundStyle(Color.tingAmber)
                            .accessibilityHidden(true)
                    }
                }
                // A two-line title outgrows the row's minimum height; keep a margin inside the selection plate.
                .padding(.vertical, 4)
            }
        }
        .buttonStyle(.plain)
        // Arrows move the selection; with macOS keyboard navigation on, a focused row would draw a ring
        // that looks like a second selection.
        .focusable(false)
        .simultaneousGesture(TapGesture(count: 2).onEnded(onJoin))
        .help(event.meeting.map { "Join \($0.platform.title)" } ?? "No meeting link")
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(event.meeting == nil ? "Selects the event. Return reports that no meeting link was found."
                           : "Return or double-click joins the meeting.")
    }

    private var isCurrent: Bool { event.start <= now && event.end > now }

    private var accessibilityLabel: String {
        presentation.accessibilityLabel(of: event, time: event.isAllDay ? "All day" : ScheduleFormat.range(event.start, event.end, calendar))
    }
}

private struct ScheduleFreeRow: View {
    let slot: ScheduleFreeSlot
    @Environment(\.calendar) private var calendar
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        HStack(spacing: 10) {
            Text(ScheduleFormat.range(slot.start, slot.end, calendar))
                .scaledFont(size: 10.5, design: .monospaced).foregroundStyle(Color.tingMuted)
                .frame(width: 84 * scale, alignment: .trailing)
            Image(systemName: "circle.dotted").scaledFont(size: 11).foregroundStyle(Color.green.opacity(0.8))
                .frame(width: 4).accessibilityHidden(true)
            Text("Free · \(ScheduleFormat.duration(from: slot.start, to: slot.end))")
                .scaledFont(size: 11.5).foregroundStyle(Color.tingMuted)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

/// Dates in the person's language and in the calendar and time zone of the views.
@MainActor
enum ScheduleFormat {
    private enum Style: Hashable { case time, format(String), template(String) }
    private static var formatters: [Style: DateFormatter] = [:]
    private static var formattersKey: [String] = []

    private static func text(_ style: Style, _ date: Date, _ calendar: Calendar) -> String {
        let locale = calendar.locale ?? .autoupdatingCurrent
        let key = ["\(calendar.identifier)", calendar.timeZone.identifier, locale.identifier]
        if key != formattersKey {
            formatters = [:]
            formattersKey = key
        }
        let formatter = formatters[style] ?? {
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.locale = locale
            switch style {
            case .time: formatter.timeStyle = .short
            case .format(let format): formatter.dateFormat = format
            case .template(let template): formatter.setLocalizedDateFormatFromTemplate(template)
            }
            formatters[style] = formatter
            return formatter
        }()
        return formatter.string(from: date)
    }

    static func time(_ date: Date, _ calendar: Calendar) -> String { text(.time, date, calendar) }
    static func range(_ start: Date, _ end: Date, _ calendar: Calendar) -> String {
        "\(time(start, calendar))–\(time(end, calendar))"
    }
    /// The time of an event in a grid, with its days when it lasts longer than one.
    static func eventTime(_ event: ScheduleEvent, _ calendar: Calendar) -> String {
        if event.isAllDay { return "All day" }
        guard !calendar.isDate(event.start, inSameDayAs: event.end), event.end > ScheduleDates.day(1, after: event.start, calendar: calendar)
        else { return range(event.start, event.end, calendar) }
        return "\(shortDay(event.start, calendar)) \(time(event.start, calendar)) – \(shortDay(event.end, calendar)) \(time(event.end, calendar))"
    }

    static func hour(_ date: Date, _ calendar: Calendar) -> String { text(.template("j"), date, calendar) }
    static func dayNumber(_ date: Date, _ calendar: Calendar) -> String { text(.template("d"), date, calendar) }
    static func weekday(_ date: Date, _ calendar: Calendar) -> String { text(.format("EEE"), date, calendar) }
    static func weekdayLetter(_ date: Date, _ calendar: Calendar) -> String { text(.format("ccccc"), date, calendar) }
    static func shortDay(_ date: Date, _ calendar: Calendar) -> String { text(.template("EEEMMMd"), date, calendar) }
    static func fullDay(_ date: Date, _ calendar: Calendar) -> String { text(.template("EEEEMMMMdyyyy"), date, calendar) }
    static func month(_ date: Date, _ calendar: Calendar) -> String { text(.format("LLLL"), date, calendar) }

    /// The name of the shown period.
    static func period(_ mode: ScheduleViewMode, date: Date, range: Range<Date>, _ calendar: Calendar) -> String {
        switch mode {
        case .day: text(.template("EEEMMMdyyyy"), date, calendar)
        case .week:
            "\(text(.template("MMMd"), range.lowerBound, calendar)) – "
                + text(.template("MMMdyyyy"), ScheduleDates.day(-1, after: range.upperBound, calendar: calendar), calendar)
        case .month: text(.template("LLLLyyyy"), date, calendar)
        case .year: text(.template("yyyy"), date, calendar)
        }
    }

    static func day(_ date: Date, now: Date, _ calendar: Calendar) -> String {
        let name = text(.format("EEEE, MMM d"), date, calendar)
        if calendar.isDate(date, inSameDayAs: now) { return "Today · \(name)" }
        if calendar.isDate(date, inSameDayAs: ScheduleDates.day(1, after: now, calendar: calendar)) { return "Tomorrow · \(name)" }
        return name
    }

    static func events(_ count: Int) -> String { count == 0 ? "no events" : count == 1 ? "1 event" : "\(count) events" }

    static func duration(from start: Date, to end: Date) -> String {
        SchedulePresentation.duration(end.timeIntervalSince(start))
    }

    static func color(_ hex: String) -> Color {
        let clean = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard clean.count == 6, let value = Int(clean, radix: 16) else { return Color.tingMuted }
        return Color(red: Double((value >> 16) & 0xFF) / 255,
                     green: Double((value >> 8) & 0xFF) / 255,
                     blue: Double(value & 0xFF) / 255)
    }
}
