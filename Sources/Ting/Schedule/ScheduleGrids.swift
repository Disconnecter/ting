import BobukUI
import SwiftUI
import TingCore

/// The view switch, the shown period with Back, Today and Forward, and the title switch.
struct ScheduleToolbar: View {
    let mode: ScheduleViewMode
    let date: Date
    let range: Range<Date>
    let titlesHidden: Bool
    let perform: (ScheduleCommand) -> Void
    @Environment(\.panelTextScale) private var scale
    @Environment(\.calendar) private var calendar

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 0) {
                ForEach(ScheduleViewMode.allCases) { item in
                    Button { perform(.show(item)) } label: {
                        Text(item.title)
                            .scaledFont(size: 11, weight: item == mode ? .semibold : .medium)
                            .foregroundStyle(item == mode ? Color.tingInk : Color.tingMuted)
                            .padding(.horizontal, 8 * scale)
                            .frame(height: 22 * scale)
                            .background(RoundedRectangle(cornerRadius: 5).fill(Color.tingInk.opacity(item == mode ? 0.13 : 0)))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(item.title) view")
                    .accessibilityAddTraits(item == mode ? .isSelected : [])
                }
            }
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.tingInk.opacity(0.05)))
            .fixedSize()
            Text(ScheduleFormat.period(mode, date: date, range: range, calendar))
                .scaledFont(size: 12.5, weight: .semibold).lineLimit(1).minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, alignment: .center)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 2) {
                step(.back, "Back", -1)
                Button("Today") { perform(.today) }
                    .buttonStyle(QuietButtonStyle(palette: TingPickerStyle.palette, height: 22))
                    .help("Go to today")
                step(.forward, "Forward", 1)
            }
            .fixedSize()
            Button { perform(.toggleTitles) } label: {
                HStack(spacing: 4) {
                    Image(systemName: titlesHidden ? "eye.slash" : "eye").frame(width: 16 * scale)
                    Text(titlesHidden ? "Hidden" : "Titles")
                }
                .scaledFont(size: 11, weight: .medium)
                .foregroundStyle(titlesHidden ? Color.tingAmber : Color.tingMuted)
                .frame(width: 66 * scale, height: 22 * scale)
                .background(RoundedRectangle(cornerRadius: 6).fill(titlesHidden ? Color.tingAmber.opacity(0.14) : Color.tingInk.opacity(0.05)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(titlesHidden ? "Event titles are hidden. Show them · H" : "Event titles are visible. Hide them · H")
            .accessibilityLabel("Hide event titles")
            .accessibilityValue(titlesHidden ? "On" : "Off")
        }
    }

    private func step(_ glyph: Glyph, _ name: String, _ count: Int) -> some View {
        GlyphButton(glyph, label: "\(name) one \(mode.rawValue)", palette: TingPickerStyle.palette, width: 22, height: 22,
                    glyphSize: 11) { perform(.movePeriod(count)) }
    }
}

// MARK: Week

/// Seven day columns over one time scale. All-day events have their own area above it.
struct ScheduleWeekView: View {
    let model: ScheduleModel
    let onSelect: (String) -> Void
    let onJoin: (String) -> Void
    let perform: (ScheduleCommand) -> Void
    @Environment(\.panelTextScale) private var scale
    @Environment(\.calendar) private var calendar

    /// The hours are narrower than the panel while a scroll bar stands beside them; the days above follow.
    @State private var gridWidth: CGFloat?

    private var gutter: CGFloat { 42 * scale }
    private var hourHeight: CGFloat { 42 * scale }
    private var chipHeight: CGFloat { 19 * scale }

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { geometry in
                // Large text in a low panel: the all-day events scroll with the hours.
                let pinned = geometry.size.height >= 250 * scale
                ScrollViewReader { proxy in
                    VStack(spacing: 0) {
                        dayNames
                        if pinned { allDayArea(scrolls: true) }
                        ScrollView(.vertical) {
                            VStack(spacing: 0) {
                                if !pinned { allDayArea(scrolls: false) }
                                timeline.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
                            }
                        }
                        .scrollIndicators(.automatic)
                    }
                    .onAppear { proxy.scrollTo(firstHourID, anchor: .top) }
                    .onChange(of: model.viewRange) { proxy.scrollTo(firstHourID, anchor: .top) }
                    .onChange(of: model.selectedRowID) {
                        if let id = model.selectedRowID { proxy.scrollTo(id) }
                    }
                }
            }
            if let row = model.selectedRow {
                ScheduleSelectionStrip(row: row, isStale: model.isViewStale, presentation: model.presentation, onJoin: { onJoin(row.id) })
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Week")
    }

    /// An hour before the selected event or the time of day, so that the working day is in view.
    private var firstHourID: String {
        var hour = 8
        if let row = model.selectedRow, !row.event.isAllDay {
            hour = Int(ScheduleTimeline.minute(of: row.event.start, day: row.day, calendar: calendar)) / 60 - 1
        } else if model.viewRange.contains(model.now) {
            hour = calendar.component(.hour, from: model.now) - 1
        }
        return Self.hourID(min(max(hour, 0), 23))
    }

    private static func hourID(_ hour: Int) -> String { "schedule-hour-\(hour)" }

    private var dayNames: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: gutter, height: 1)
            ForEach(model.days) { dayHeader($0) }
        }
        .frame(width: gridWidth)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 3)
    }

    private func allDayArea(scrolls: Bool) -> some View {
        VStack(spacing: 3) {
            let rows = max(1, model.days.map { $0.events.filter(\.isAllDay).count }.max() ?? 0)
            Group {
                if scrolls, rows > 2 {
                    // Half a row shows that there is more; a scroll bar would move the columns.
                    ScrollView(.vertical) { allDay }.scrollIndicators(.never).frame(height: chipHeight * 2.5)
                } else {
                    allDay
                }
            }
            // Beside the hours it has their width already; a stored one would hold the scroll view too wide.
            .frame(width: scrolls ? gridWidth : nil)
            .frame(maxWidth: .infinity, alignment: .leading)
            Rectangle().fill(Color.tingStroke.opacity(0.6)).frame(height: 0.75)
        }
    }

    private func dayHeader(_ day: ScheduleDay) -> some View {
        let selected = day.date == model.selectedDate
        let today = calendar.isDate(day.date, inSameDayAs: model.now)
        return Button { perform(.selectDate(day.date)) } label: {
            HStack(spacing: 4) {
                Text(ScheduleFormat.weekday(day.date, calendar)).scaledFont(size: 10, weight: .medium)
                    .foregroundStyle(today ? Color.tingAmber : Color.tingMuted)
                Text(ScheduleFormat.dayNumber(day.date, calendar)).scaledFont(size: 12, weight: today || selected ? .bold : .medium)
                    .foregroundStyle(today ? Color.tingAmber : Color.tingInk)
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity).frame(height: 20 * scale)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.tingInk.opacity(selected ? 0.12 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .accessibilityLabel("\(ScheduleFormat.fullDay(day.date, calendar)), \(ScheduleFormat.events(day.events.count))")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var allDay: some View {
        HStack(alignment: .top, spacing: 0) {
            Text("all day").scaledFont(size: 9).foregroundStyle(Color.tingMuted).lineLimit(1)
                .frame(width: gutter - 5 * scale, height: chipHeight, alignment: .trailing).padding(.trailing, 5 * scale)
            ForEach(model.days) { day in
                VStack(spacing: 1) {
                    ForEach(day.events.filter(\.isAllDay)) { event in
                        eventButton(event, rowID: day.rowID(for: event)).frame(height: chipHeight - 1)
                    }
                }
                .padding(.horizontal, 1)
                .frame(maxWidth: .infinity, minHeight: chipHeight, alignment: .top)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("All-day events")
    }

    private var timeline: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0) {
                ForEach(0..<24, id: \.self) { hour in
                    // The label stands just under its line, so the first one is not cut off.
                    Text(hourLabel(hour)).scaledFont(size: 9, design: .monospaced).foregroundStyle(Color.tingMuted)
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .frame(width: gutter - 5 * scale, height: hourHeight, alignment: .topTrailing)
                        .padding(.trailing, 5 * scale)
                        .id(Self.hourID(hour))
                        .accessibilityHidden(true)
                }
            }
            ForEach(model.days) { day in
                ScheduleTimelineLayout(hourHeight: hourHeight) {
                    ForEach(ScheduleTimeline.blocks(for: day, calendar: calendar)) { block in
                        eventButton(block.event, rowID: block.id)
                            .layoutValue(key: ScheduleBlockKey.self, value: block)
                    }
                }
                .frame(maxWidth: .infinity)
                // Behind the events, so that it never crosses their text; the dot stays in front.
                .background(alignment: .topLeading) { nowMark(day) { Rectangle().fill(Color.tingAmber).frame(height: 1.5) } }
                .background { if day.date == model.selectedDate { Color.tingInk.opacity(0.035) } }
                .overlay(alignment: .topLeading) {
                    nowMark(day) { Circle().fill(Color.tingAmber).frame(width: 7, height: 7).offset(x: -3.5, y: -2.75) }
                }
                .overlay(alignment: .leading) { Rectangle().fill(Color.tingStroke.opacity(0.3)).frame(width: 1) }
            }
        }
        .background(alignment: .topLeading) { hourLines }
    }

    private var hourLines: some View {
        VStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { _ in
                Rectangle().fill(Color.tingStroke.opacity(0.35)).frame(height: 1)
                    .frame(height: hourHeight, alignment: .top)
            }
        }
        .padding(.leading, gutter)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func nowMark(_ day: ScheduleDay, @ViewBuilder _ mark: () -> some View) -> some View {
        if calendar.isDate(day.date, inSameDayAs: model.now) {
            let minute = ScheduleTimeline.minute(of: model.now, day: day.date, calendar: calendar)
            mark()
                .offset(y: minute / 60 * hourHeight)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private func hourLabel(_ hour: Int) -> String {
        // Any day without a clock change names the hours.
        var plain = calendar
        plain.timeZone = .gmt
        return ScheduleFormat.hour(Date(timeIntervalSince1970: Double(hour) * 3_600), plain)
    }

    private func eventButton(_ event: ScheduleEvent, rowID: String) -> some View {
        ScheduleBlockView(event: event, selected: rowID == model.selectedRowID, presentation: model.presentation,
                          onSelect: { onSelect(rowID) }, onJoin: { onJoin(rowID) })
            .id(rowID)
    }
}

private struct ScheduleBlockKey: LayoutValueKey {
    static let defaultValue: ScheduleTimelineBlock? = nil
}

/// Gives each block its real frame, so that scrolling to one, a click and VoiceOver find it there.
private struct ScheduleTimelineLayout: Layout {
    let hourHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 60, height: hourHeight * 24)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            guard let block = subview[ScheduleBlockKey.self] else { continue }
            let lane = (bounds.width - 2) / CGFloat(block.laneCount)
            let top = CGFloat(block.startMinute) / 60 * hourHeight
            let height = CGFloat(block.endMinute - block.startMinute) / 60 * hourHeight
            subview.place(at: CGPoint(x: bounds.minX + 1 + lane * CGFloat(block.lane), y: bounds.minY + top),
                          proposal: ProposedViewSize(width: max(1, lane - 1), height: max(1, height - 1)))
        }
    }
}

/// An event in Week: its text when there is room for it, always its color, tooltip and VoiceOver label.
private struct ScheduleBlockView: View {
    let event: ScheduleEvent
    let selected: Bool
    let presentation: SchedulePresentation
    let onSelect: () -> Void
    let onJoin: () -> Void
    @Environment(\.panelTextScale) private var scale
    @Environment(\.calendar) private var calendar

    var body: some View {
        Button(action: onSelect) {
            GeometryReader { geometry in
                HStack(alignment: .top, spacing: 0) {
                    Rectangle().fill(color).frame(width: min(3, geometry.size.width / 3))
                    if geometry.size.width >= 20 * scale {
                        label(geometry.size).padding(.leading, 3).padding(.top, 1.5 * scale)
                    }
                    Spacer(minLength: 0)
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            }
            .background(color.opacity(event.isBusy ? 0.24 : 0.1))
            // Opaque, so that the hour lines do not cross the text.
            .background(Color.tingPanel)
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .overlay(RoundedRectangle(cornerRadius: 3)
                .strokeBorder(selected ? Color.tingAmber : color.opacity(0.5), lineWidth: selected ? 2 : 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .simultaneousGesture(TapGesture(count: 2).onEnded(onJoin))
        .help(presentation.tooltip(of: event, time: time))
        .accessibilityLabel(presentation.accessibilityLabel(of: event, time: time))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var color: Color { ScheduleFormat.color(event.calendarColorHex) }
    private var time: String { ScheduleFormat.eventTime(event, calendar) }

    private func label(_ size: CGSize) -> some View {
        let hasTimeLine = !event.isAllDay && size.height >= 30 * scale
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 2) {
                if let response = event.rsvp, size.width >= 32 * scale {
                    ScheduleRSVPBadge(response: response, compact: true).scaledFont(size: 8.5, weight: .semibold)
                }
                Text(presentation.title(of: event)).scaledFont(size: 10, weight: .medium).lineLimit(1)
                    .strikethrough(event.isDeclined)
            }
            if hasTimeLine {
                Text([ScheduleFormat.time(event.start, calendar), SchedulePresentation.travel(of: event)].compactMap { $0 }.joined(separator: " · "))
                    .scaledFont(size: 9).foregroundStyle(Color.tingMuted).lineLimit(size.height >= 44 * scale ? 2 : 1)
            }
        }
    }
}

/// The selected event of Week in full: a narrow block cannot hold its title, time and status.
private struct ScheduleSelectionStrip: View {
    let row: ScheduleModel.Row
    let isStale: Bool
    let presentation: SchedulePresentation
    let onJoin: () -> Void
    @Environment(\.panelTextScale) private var scale
    @Environment(\.calendar) private var calendar

    var body: some View {
        let event = row.event
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(ScheduleFormat.color(event.calendarColorHex)).frame(width: 4, height: 16 * scale)
            Text(time).scaledFont(size: 10.5, design: .monospaced).foregroundStyle(Color.tingMuted).lineLimit(1).fixedSize()
            Text(presentation.title(of: event)).scaledFont(size: 12, weight: .semibold).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let response = event.rsvp { ScheduleRSVPBadge(response: response).scaledFont(size: 10, weight: .medium) }
            if let meeting = event.meeting {
                Button("Join \(meeting.platform.title)", action: onJoin)
                    .buttonStyle(.plain).focusable(false).disabled(isStale)
                    .scaledFont(size: 10, weight: .semibold).foregroundStyle(Color.tingAmber).lineLimit(1).fixedSize()
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 28 * scale)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.tingInk.opacity(0.055)))
        .help(presentation.tooltip(of: event, time: ScheduleFormat.eventTime(event, calendar)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Selected event")
    }

    private var time: String {
        let event = row.event
        let day = ScheduleFormat.weekday(row.day, calendar)
        let time = event.isAllDay ? "all day" : ScheduleFormat.range(event.start, event.end, calendar)
        return ["\(day) \(time)", SchedulePresentation.travel(of: event)].compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: Month

/// The weeks of the month. A dot per event, up to three, in its calendar's color, then how many more.
struct ScheduleMonthGrid: View {
    let model: ScheduleModel
    let onSelectDate: (Date) -> Void
    @Environment(\.panelTextScale) private var scale
    @Environment(\.calendar) private var calendar

    private var weeks: [[ScheduleDay]] {
        stride(from: 0, to: model.days.count, by: 7).map { Array(model.days[$0..<min($0 + 7, model.days.count)]) }
    }

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 2) {
                ForEach(model.days.prefix(7)) { day in
                    Text(ScheduleFormat.weekday(day.date, calendar)).scaledFont(size: 9.5, weight: .medium)
                        .foregroundStyle(Color.tingMuted).lineLimit(1).frame(maxWidth: .infinity)
                }
            }
            .accessibilityHidden(true)
            ForEach(weeks, id: \.first?.id) { week in
                HStack(spacing: 2) { ForEach(week) { cell($0) } }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Month")
    }

    private func cell(_ day: ScheduleDay) -> some View {
        let selected = day.date == model.selectedDate
        let today = calendar.isDate(day.date, inSameDayAs: model.now)
        let inMonth = calendar.isDate(day.date, equalTo: model.selectedDate, toGranularity: .month)
        return Button { onSelectDate(day.date) } label: {
            VStack(spacing: 2) {
                Text(ScheduleFormat.dayNumber(day.date, calendar)).scaledFont(size: 11.5, weight: today || selected ? .bold : .regular)
                    .foregroundStyle(today ? Color.tingAmber : inMonth ? Color.tingInk : Color.tingMuted.opacity(0.7))
                HStack(spacing: 2.5) {
                    ForEach(day.events.prefix(3)) { event in
                        Circle().fill(ScheduleFormat.color(event.calendarColorHex)).frame(width: 5 * scale, height: 5 * scale)
                    }
                    if day.events.count > 3 {
                        Text("+\(day.events.count - 3)").scaledFont(size: 8, weight: .semibold).foregroundStyle(Color.tingMuted)
                    }
                }
                .frame(height: 8 * scale)
            }
            .frame(maxWidth: .infinity).frame(height: 30 * scale)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.tingInk.opacity(selected ? 0.13 : 0.03)))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.tingAmber.opacity(selected ? 0.9 : 0), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .accessibilityLabel("\(ScheduleFormat.fullDay(day.date, calendar)), \(ScheduleFormat.events(day.events.count))")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: Year

/// All months of the year. A date with events has a mark; a click opens the date in Day.
struct ScheduleYearView: View {
    let model: ScheduleModel
    let perform: (ScheduleCommand) -> Void
    @Environment(\.panelTextScale) private var scale
    @Environment(\.calendar) private var calendar

    var body: some View {
        let months = ScheduleDates.months(inYearOf: model.selectedDate, calendar: calendar)
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: 4), spacing: 12) {
                    ForEach(months, id: \.self) { month in
                        ScheduleMiniMonth(month: month, selectedDate: model.selectedDate, now: model.now, counts: model.eventCounts,
                                          onOpen: { perform(.openDate($0)) })
                            .id(month)
                    }
                }
                .padding(.vertical, 2)
                .padding(.horizontal, 20)
            }
            .padding(.horizontal, -20)
            .onAppear { scroll(proxy, months) }
            .onChange(of: model.selectedDate) { scroll(proxy, months) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Year")
    }

    private func scroll(_ proxy: ScrollViewProxy, _ months: [Date]) {
        if let month = months.last(where: { $0 <= model.selectedDate }) { proxy.scrollTo(month) }
    }
}

private struct ScheduleMiniMonth: View {
    let month: Date
    let selectedDate: Date
    let now: Date
    let counts: [ScheduleLocalDate: Int]
    let onOpen: (Date) -> Void
    @Environment(\.panelTextScale) private var scale
    @Environment(\.calendar) private var calendar

    var body: some View {
        let weeks = ScheduleDates.weeks(inMonthOf: month, calendar: calendar)
        VStack(alignment: .leading, spacing: 1) {
            Text(ScheduleFormat.month(month, calendar)).scaledFont(size: 11, weight: .semibold)
                .foregroundStyle(isMonth(of: now) ? Color.tingAmber : Color.tingInk).lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 0) {
                ForEach(weeks.first ?? [], id: \.self) { day in
                    Text(ScheduleFormat.weekdayLetter(day, calendar)).scaledFont(size: 8).foregroundStyle(Color.tingMuted)
                        .frame(maxWidth: .infinity)
                }
            }
            .accessibilityHidden(true)
            ForEach(weeks, id: \.first) { week in
                HStack(spacing: 0) {
                    ForEach(week, id: \.self) { day in
                        if calendar.isDate(day, equalTo: month, toGranularity: .month) {
                            cell(day)
                        } else {
                            Color.clear.frame(maxWidth: .infinity).frame(height: 16 * scale)
                        }
                    }
                }
            }
        }
    }

    private func isMonth(of date: Date) -> Bool { calendar.isDate(date, equalTo: month, toGranularity: .month) }

    private func cell(_ day: Date) -> some View {
        let count = counts[ScheduleLocalDate(day, calendar: calendar)] ?? 0
        let today = calendar.isDate(day, inSameDayAs: now)
        let selected = day == selectedDate
        return Button { onOpen(day) } label: {
            Text(ScheduleFormat.dayNumber(day, calendar)).scaledFont(size: 9.5, weight: today || selected ? .bold : .regular)
                .foregroundStyle(today ? Color.tingAmber : Color.tingInk)
                .lineLimit(1).minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity).frame(height: 16 * scale)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.tingInk.opacity(selected ? 0.16 : 0)))
                .overlay(alignment: .bottom) {
                    if count > 0 { Capsule().fill(Color.tingAmber).frame(width: 8 * scale, height: 1.5 * scale) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .accessibilityLabel("\(ScheduleFormat.fullDay(day, calendar)), \(ScheduleFormat.events(count))")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
