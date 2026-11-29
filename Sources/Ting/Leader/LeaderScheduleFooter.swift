import BobukUI
import SwiftUI
import TingCore

struct LeaderScheduleFooter: View {
    let glance: ScheduleGlance
    let hideTitles: Bool
    let onJoin: () -> Void

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
            row("Now", detail: currentDetail, isJoinTarget: glance.join?.isEarly == false)
            row("Next", detail: nextDetail, isJoinTarget: glance.join?.isEarly == true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("My Schedule")
    }

    private func row(_ label: String, detail: String, isJoinTarget: Bool) -> some View {
        GridRow {
            Text(label).foregroundStyle(Color.tingMuted)
            Text(detail).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            if isJoinTarget {
                let early = glance.join?.isEarly == true
                let title = (early ? glance.next : glance.current)?.title
                Button(early ? "⌘↵ Join early" : "⌘↵ Join", action: onJoin)
                    .buttonStyle(QuietButtonStyle(palette: TingPickerStyle.palette))
                    .accessibilityLabel(hideTitles ? (early ? "Join next meeting" : "Join current meeting") : "Join \(title ?? "meeting")")
                    .accessibilityHint("Command Return")
                    .help(hideTitles ? (early ? "Join next meeting" : "Join current meeting") : "Join \(title ?? "meeting")")
            }
        }
        .font(.system(size: 11))
    }

    private var currentDetail: String {
        if let current = glance.current {
            return "\(hideTitles ? "In an event" : current.title) · until \(current.end.formatted(date: .omitted, time: .shortened))"
        }
        guard let start = glance.next?.start else { return "Free" }
        let minutes = Int(ceil(start.timeIntervalSince(glance.now) / 60))
        let hours = minutes / 60
        let rest = minutes % 60
        let duration = hours == 0 ? "\(rest)m" : rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
        return "Free for \(duration)"
    }

    private var nextDetail: String {
        guard let next = glance.next else { return "No more events today" }
        return "\(hideTitles ? "Event" : next.title) · \(next.start.formatted(date: .omitted, time: .shortened))"
    }
}
