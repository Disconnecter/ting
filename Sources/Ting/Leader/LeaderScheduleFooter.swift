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
                row("Now", detail: "\(title) · until \(end)", isJoinTarget: glance.join?.isEarly == false)
            }
            if let next = glance.next {
                let title = hideTitles ? "Event" : next.title
                let start = next.start.formatted(date: .omitted, time: .shortened)
                row("Next", detail: "\(title) · \(start)", isJoinTarget: glance.join?.isEarly == true)
            }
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

}
