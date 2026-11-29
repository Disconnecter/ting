import BobukUI
import SwiftUI
import TingCore

struct LeaderScheduleFooter: View {
    let glance: ScheduleGlance
    let hideTitles: Bool
    let onJoin: () -> Void

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
            if let current = glance.current {
                let title = hideTitles ? "In an event" : current.title
                let end = current.end.formatted(date: .omitted, time: .shortened)
                row("Now", event: current, detail: "\(title) · until \(end)", isJoinTarget: glance.join?.isEarly == false)
            }
            if let next = glance.next {
                let title = hideTitles ? "Event" : next.title
                let start = next.start.formatted(date: .omitted, time: .shortened)
                row("Next", event: next, detail: "\(title) · \(start)", isJoinTarget: glance.join?.isEarly == true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("My Schedule")
    }

    private func row(_ label: String, event: ScheduleEvent, detail: String, isJoinTarget: Bool) -> some View {
        GridRow {
            Text(label).foregroundStyle(Color.tingMuted)
            HStack(spacing: 5) {
                Circle().fill(ScheduleFormat.color(event.calendarColorHex))
                    .frame(width: 7, height: 7)
                    .help(hideTitles ? "" : event.calendarTitle)
                    .accessibilityLabel(event.calendarTitle)
                    .accessibilityHidden(hideTitles)
                Text(detail).lineLimit(1).truncationMode(.middle)
                if let response = event.rsvp { ScheduleRSVPBadge(response: response, compact: true) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isJoinTarget {
                let early = glance.join?.isEarly == true
                let joinLabel = hideTitles ? (early ? "Join next meeting" : "Join current meeting") : "Join \(event.title)"
                Button(early ? "⌘↵ Join early" : "⌘↵ Join", action: onJoin)
                    .buttonStyle(QuietButtonStyle(palette: TingPickerStyle.palette))
                    .accessibilityLabel(joinLabel)
                    .accessibilityHint("Command Return")
                    .help(joinLabel)
            }
        }
        .font(.system(size: 11))
    }
}
