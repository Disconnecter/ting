import SwiftUI
import TingCore

struct ScheduleRSVPBadge: View {
    let response: ScheduleRSVP
    var compact = false

    var body: some View {
        Label(response.title, systemImage: response.symbol)
            .labelStyle(ScheduleRSVPLabelStyle(compact: compact))
            .foregroundStyle(Color.tingMuted)
            .fixedSize()
            .help(response.title)
            .accessibilityLabel(response.title)
    }
}

private struct ScheduleRSVPLabelStyle: LabelStyle {
    let compact: Bool

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon
            if !compact { configuration.title }
        }
    }
}

extension ScheduleRSVP {
    var symbol: String {
        switch self {
        case .accepted: "checkmark.circle.fill"
        case .tentative: "questionmark.circle"
        case .pending: "clock"
        case .declined: "xmark.circle"
        }
    }
}
