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
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        Button(action: action) {
            PickerRow(selected: selected, palette: TingPickerStyle.palette) {
                HStack(spacing: PickerMetrics.columnSpacing) {
                    statusIcon
                    Text(title)
                        .scaledFont(size: 13, weight: .medium)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(relativeTime)
                        .scaledFont(size: 10, weight: .semibold, design: .monospaced)
                        .foregroundStyle(timeColor)
                        .fixedSize()
                    if row.event.selectaJoinURL != nil {
                        Image(systemName: row.event.meeting == nil ? "link" : "video.fill")
                            .scaledFont(size: 11, weight: .semibold)
                            .foregroundStyle(Color.tingAmber)
                            .frame(width: 16 * scale)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .help("\(title)\n\(shortcutHelp)")
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint(shortcutHelp)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var title: String {
        hideTitles ? (row.kind == .current ? "In an event" : "Event") : row.event.title
    }

    /// Selecta marks only an answer that keeps the event: accepted or tentative.
    private var response: ScheduleRSVP? {
        row.event.rsvp.flatMap { $0 == .accepted || $0 == .tentative ? $0 : nil }
    }

    private var statusIcon: some View {
        let rgb = RGB(hex: "#" + row.event.calendarColorHex) ?? RGB(hex: 0x888888)
        let color = Color(red: rgb.r, green: rgb.g, blue: rgb.b)
        let current = row.kind == .current
        let glyphColor: Color = current
            ? (rgb.contrast(with: RGB(hex: 0)) >= rgb.contrast(with: RGB(hex: 0xffffff)) ? .black : .white)
            : .tingInk
        return ZStack {
            if current { Circle().fill(color) } else { Circle().strokeBorder(color, lineWidth: 1.5) }
            if let response {
                Image(systemName: response == .accepted ? "checkmark" : "questionmark")
                    .scaledFont(size: 8, weight: .bold)
                    .foregroundStyle(glyphColor)
            }
        }
        .frame(width: 18 * scale, height: 18 * scale)
    }

    private var relativeTime: String {
        switch row.relativeStart {
        case .upcoming(let minutes): "in \(minutes) min"
        case .now: "now"
        case .started(let minutes): "\(minutes) min ago"
        }
    }

    private var timeColor: Color {
        switch row.relativeStart {
        case .upcoming(let minutes) where minutes <= 5: .tingAmber
        case .now: .tingDanger
        case .started(let minutes) where minutes < 5: .tingDanger
        default: .tingMuted
        }
    }

    private var accessibilityLabel: String {
        [title, row.kind == .current ? "In progress" : "Upcoming", relativeTime,
         hideTitles ? nil : row.event.calendarTitle, response?.title]
            .compactMap { $0 }.joined(separator: ", ")
    }

    private var shortcutHelp: String {
        let open = "\(openShortcut.display) opens \(openTarget.title)."
        guard row.event.selectaJoinURL != nil else { return open }
        return open + (row.event.meeting == nil
            ? " \(joinShortcut.display) opens the event link."
            : " \(joinShortcut.display) joins the meeting.")
    }
}
