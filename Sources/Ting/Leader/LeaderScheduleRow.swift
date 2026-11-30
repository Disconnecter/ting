import BobukUI
import SwiftUI
import TingCore

struct LeaderScheduleRowView: View {
    let row: LeaderScheduleRow
    let hideTitles: Bool
    let openTarget: ScheduleOpenTarget
    let openShortcut: Hotkey
    let joinShortcut: Hotkey
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            PickerRow(selected: selected, palette: TingPickerStyle.palette) {
                HStack(spacing: PickerMetrics.columnSpacing) {
                    Text(row.title)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color.tingAmber)
                        .frame(width: 28, alignment: .leading)
                    Circle().fill(ScheduleFormat.color(row.event.calendarColorHex))
                        .frame(width: 8, height: 8)
                        .help(hideTitles ? "" : row.event.calendarTitle)
                        .accessibilityLabel(row.event.calendarTitle)
                        .accessibilityHidden(hideTitles)
                    Text(detail)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let response = row.event.rsvp {
                        ScheduleRSVPBadge(response: response, compact: true)
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 5) {
                        Text(openShortcut.display).help("Open in \(openTarget.title)")
                        if row.event.meeting != nil {
                            Text(joinShortcut.display).help("Join meeting")
                        }
                    }
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Color.tingAmber)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint(row.event.meeting == nil
            ? "\(openShortcut.display) opens \(openTarget.title)"
            : "\(openShortcut.display) opens \(openTarget.title). \(joinShortcut.display) joins the meeting.")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var detail: String {
        let title = hideTitles ? (row.kind == .current ? "In an event" : "Event") : row.event.title
        let time = (row.kind == .current ? row.event.end : row.event.start)
            .formatted(date: .omitted, time: .shortened)
        return row.kind == .current ? "\(title) · until \(time)" : "\(title) · \(time)"
    }

    private var accessibilityLabel: String {
        let title = hideTitles ? (row.kind == .current ? "In an event" : "Event") : row.event.title
        return "\(row.title), \(title)"
    }
}
