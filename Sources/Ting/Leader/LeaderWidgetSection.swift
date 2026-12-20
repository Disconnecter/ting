// The Widga section of Selecta: live rows of `selecta: true` widgets, next to the My Schedule
// rows and on the same side. Rows are view only; arrows reach only locked rows, whose Return
// opens the approval (or Accessibility, or reloads a stopped Widga).
import BobukUI
import SwiftUI
import TingCore
import TingWidga

extension LeaderSession {
    /// The section shows only at the root of the menu.
    var widgetRows: [WidgetPanelRow] { path.isEmpty ? widgetPanelRows : [] }
    var selectableWidgetRows: [WidgetPanelRow] { widgetRows.filter(\.isSelectable) }
    /// Selectable rows of the schedule and widget sections, which sit together.
    var sectionCount: Int { scheduleRows.count + selectableWidgetRows.count }

    var selectedWidgetRow: WidgetPanelRow? {
        guard let selection else { return nil }
        let index = (schedulePosition == .top ? selection : selection - items.count) - scheduleRows.count
        let rows = selectableWidgetRows
        return rows.indices.contains(index) ? rows[index] : nil
    }

    func selectionIndex(forWidgetRowID id: String?) -> Int? {
        guard let id, let index = selectableWidgetRows.firstIndex(where: { $0.id == id }) else { return nil }
        return (schedulePosition == .top ? 0 : items.count) + scheduleRows.count + index
    }
}

extension LeaderController {
    /// New rows from memory while the menu is open. Keeps the selected row; the panel grows or
    /// shrinks only when the number of rows changes, since every row has a fixed height.
    func setWidgetRows(_ rows: [WidgetPanelRow]) {
        guard session.widgetPanelRows != rows else { return }
        let resize = session.widgetPanelRows.count != rows.count
        let selectedKey = session.selectedItem?.key
        let selectedEvent = session.selectedScheduleRow?.event.id
        let selectedWidget = session.selectedWidgetRow?.id
        let selection = session.selection
        session.widgetPanelRows = rows
        if let selection {
            session.selection = session.selectionIndex(forWidgetRowID: selectedWidget)
                ?? session.selectionIndex(forScheduleEventID: selectedEvent)
                ?? session.selectionIndex(forItemKey: selectedKey) ?? selection
            session.clampSelection()
        }
        if resize && isOpen { resizePanel() }
    }

    func openWidgetRow(_ row: WidgetPanelRow) {
        guard isOpen, row.isSelectable else { return }
        close()
        onOpenWidgetRow?(row)
    }
}

/// One widget of the section: the widget itself, scaled to fit, or its lock.
struct LeaderWidgetRowView: View {
    static let height: CGFloat = 44
    let row: WidgetPanelRow
    let selected: Bool
    let action: () -> Void
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        if row.isSelectable {
            Button(action: action) { content }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityHint(hint)
        } else {
            content.accessibilityElement(children: .combine)
        }
    }

    private var content: some View {
        PickerRow(selected: selected, palette: TingPickerStyle.palette) {
            HStack(spacing: PickerMetrics.columnSpacing) {
                if let message = row.message {
                    Image(systemName: row.lock == .stopped ? "exclamationmark.triangle.fill" : "lock.fill")
                        .scaledFont(size: 12).foregroundStyle(row.lock == .stopped ? Color.tingDanger : Color.yellow)
                        .frame(width: 18 * scale)
                    Text(message).scaledFont(size: 13, weight: .medium).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                } else {
                    if row.isWaiting {
                        Text(row.id).scaledFont(size: 12).foregroundStyle(Color.tingMuted).lineLimit(1).fixedSize()
                    }
                    WidgetPanelPreview(row: row, maxHeight: Self.height * scale - 4)
                        .opacity(row.isStale ? 0.5 : 1)
                    if let age = row.age {
                        Text(WidgetPanels.ageText(age))
                            .scaledFont(size: 10, weight: .semibold, design: .monospaced)
                            .foregroundStyle(Color.tingMuted).fixedSize()
                    }
                    if row.hasFailure {
                        Circle().fill(Color.orange).frame(width: 7 * scale, height: 7 * scale)
                            .accessibilityLabel("Source failed")
                    }
                }
            }
            .frame(height: Self.height * scale)
        }
        .help(row.message ?? row.id)
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        if let message = row.message { return "Widget \(row.id). \(message)" }
        let text = row.blocks.compactMap { $0.snapshot?.text }.joined(separator: ", ")
        return [ "Widget \(row.id)", text.isEmpty ? nil : text, row.age.map(WidgetPanels.ageText) ]
            .compactMap { $0 }.joined(separator: ", ")
    }

    private var hint: String {
        switch row.lock {
        case .approval: "Opens the approval of the widget's micro-apps"
        case .accessibility: "Asks for Accessibility access"
        case .stopped: "Reloads Widga"
        case nil: ""
        }
    }
}
