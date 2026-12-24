// The leader menu in the Soundsystem style: graphite panel, amber top bar,
// solid amber keycaps, the typed sequence shown as a track.
import AppKit
import SwiftUI
import TingCore
import TingWidga
import BobukUI

struct LeaderMenuView: View {
    let session: LeaderSession
    let onSelect: (String) -> Void
    var onSelectSchedule: (String) -> Void = { _ in }
    /// A click on a footer command: `LeaderController.perform(_:)`, as its key.
    let onCommand: (LeaderCommand) -> Void
    var onSelectWidgetRow: (WidgetPanelRow) -> Void = { _ in }
    let onDismiss: () -> Void
    /// The gear: the actions menu.
    var onShowActions: (() -> Void)? = nil

    var body: some View {
        ZStack {
            // A click beside the menu closes it.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)
            SoundList(session: session, onSelect: onSelect, onSelectSchedule: onSelectSchedule,
                      footer: Self.footerCommands(session: session, onCommand: onCommand),
                      onSelectWidgetRow: onSelectWidgetRow, onShowActions: onShowActions)
                // With macOS keyboard navigation on, AppKit focuses a row or the gear when the panel
                // becomes key and draws its ring beside Ting's own selection, which ↑↓ move (#46).
                .focusEffectDisabled()
                .modifier(Shake(token: session.shakeToken))
        }
        .tingPanelTextScale()
    }
}

extension LeaderMenuView {
    /// The footer: what ↩ and the event shortcuts do for the selected row (#42 review), and Esc. The
    /// section jumps and ← are in the actions menu (#99). No ↑↓ hint: arrows in a list are expected (#98).
    static func footerCommands(session: LeaderSession, onCommand: @escaping (LeaderCommand) -> Void) -> [PanelFooterCommand] {
        session.panelActions(perform: onCommand).footerCommands
    }
}

private struct SoundList: View {
    let session: LeaderSession
    let onSelect: (String) -> Void
    let onSelectSchedule: (String) -> Void
    let footer: [PanelFooterCommand]
    let onSelectWidgetRow: (WidgetPanelRow) -> Void
    let onShowActions: (() -> Void)?
    @Environment(\.panelTextScale) private var scale

    private enum RowID: Hashable {
        case binding(String), schedule(String), widget(String)
    }

    private struct ScrollTarget: Equatable {
        let path: [String]
        let row: RowID?
        /// Every row in display order: rows that come, go or move can push the selected one out of view.
        let rows: [RowID]
    }

    private var scrollTarget: ScrollTarget? {
        guard session.isVisible else { return nil }
        let row = session.selectedItem.map { RowID.binding($0.key) }
            ?? session.selectedScheduleRow.map { RowID.schedule($0.id) }
            ?? session.selectedWidgetRow.map { RowID.widget($0.id) }
        return ScrollTarget(path: session.path, row: row, rows: rowIDs)
    }

    /// The rows in the order `rows` shows them.
    private var rowIDs: [RowID] {
        let bindings = session.items.map { RowID.binding($0.key) }
        let section = session.scheduleRows.map { RowID.schedule($0.id) } + session.widgetRows.map { RowID.widget($0.id) }
        return session.schedulePosition == .top ? section + bindings : bindings + section
    }

    /// My Schedule and the widgets form one section beside the bindings.
    private var hasSection: Bool { !session.scheduleRows.isEmpty || !session.widgetRows.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if session.showPanelHeader {
                HStack(spacing: 8) {
                    TingMark(size: 14)
                    MonoLabel("Ting  ·  selecta", size: 10, tracking: 2).foregroundStyle(Color.tingAmber)
                    Spacer()
                }
            }
            // The typed sequence as a track: leader, keys so far, blinking slot.
            HStack(spacing: 6) {
                LeaderToken(leader: session.leader)
                ForEach(Array(session.path.enumerated()), id: \.offset) { KeyCap(key: $0.element, style: .sound, large: true) }
                BlinkingSlot(isActive: session.isVisible)
                Spacer()
            }
            .padding(.vertical, 14)
            // NSHostingView's unconstrained fitting size stays compact. When the screen caps
            // the panel height, only the rows switch to a scroll viewport.
            ViewThatFits(in: .vertical) {
                rows.padding(.horizontal, -8)
                scrollingRows
            }
            PanelFooter(commands: footer, settings: onShowActions.map { PanelFooterSettings.actions($0) })
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Color.tingInk)
        .padding(.horizontal, 20)
        .padding(.top, session.showPanelHeader ? 20 : 4)
        .padding(.bottom, 20)
        .frame(width: LeaderController.width * scale)
        .pickerPanel(palette: TingPickerStyle.palette)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Ting menu")
    }

    private var scrollingRows: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                // Leave room for the scrollbar without shifting rows from their compact layout.
                rows.padding(.horizontal, 12)
            }
            .scrollIndicators(.automatic)
            .padding(.horizontal, -20)
            .onChange(of: scrollTarget, initial: true) {
                if let row = scrollTarget?.row { proxy.scrollTo(row) }
            }
        }
    }

    private var rows: some View {
        VStack(spacing: 1) {
            if session.schedulePosition == .top { sectionRows }
            if session.schedulePosition == .top, hasSection, !session.items.isEmpty {
                ScheduleSectionDivider()
            }
            if session.items.isEmpty {
                Text("Nothing bound here yet. Add bindings in Settings.")
                    .scaledFont(size: 12).foregroundStyle(Color.tingMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8).padding(.vertical, 5)
            }
            ForEach(session.items, id: \.key) { item in
                Row(item: item, microApps: session.microApps, selected: session.selectedItem?.key == item.key) { onSelect(item.key) }
                    .id(RowID.binding(item.key))
            }
            if session.schedulePosition == .bottom, hasSection, !session.items.isEmpty {
                ScheduleSectionDivider()
            }
            if session.schedulePosition == .bottom { sectionRows }
        }
    }

    @ViewBuilder private var sectionRows: some View {
        scheduleRows
        if !session.scheduleRows.isEmpty, !session.widgetRows.isEmpty { ScheduleSectionDivider() }
        ForEach(session.widgetRows) { row in
            LeaderWidgetRowView(row: row, selected: session.selectedWidgetRow?.id == row.id) {
                onSelectWidgetRow(row)
            }
            .id(RowID.widget(row.id))
        }
    }

    private var scheduleRows: some View {
        ForEach(session.scheduleRows) { row in
            LeaderScheduleRowView(row: row, hideTitles: session.hideScheduleTitles,
                                  openTarget: session.scheduleOpenTarget,
                                  openShortcut: session.openScheduleShortcut,
                                  joinShortcut: session.joinScheduleShortcut,
                                  selected: session.selectedScheduleRow?.id == row.id) {
                onSelectSchedule(row.event.id)
            }
            .id(RowID.schedule(row.id))
        }
    }
}

private struct ScheduleSectionDivider: View {
    var body: some View {
        Rectangle().fill(Color.tingAmber.opacity(0.18)).frame(height: 1)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .accessibilityHidden(true)
    }
}

private struct Row: View {
    let item: Item
    let microApps: MicroAppCatalog
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            PickerRow(selected: selected, palette: TingPickerStyle.palette) {
            HStack(spacing: PickerMetrics.columnSpacing) {
                KeyCap(key: item.key, style: .sound)
                ItemIcon(item: item, size: 16, microIcon: microIcon)
                Text(title)
                    .scaledFont(size: 13, weight: .medium).lineLimit(1)
                    .foregroundStyle(isBrokenMicro ? Color.tingMuted : Color.tingInk)
                    .strikethrough(isBrokenMicro, color: Color.tingMuted)
                Spacer(minLength: 8)
                if isBrokenMicro {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .scaledFont(size: 10).foregroundStyle(Color.tingAmber)
                        .help("Not working: press the key to see why")
                }
                if let children = item.children {
                    Text(String(format: "%02d", children.count))
                        .scaledFont(size: 10, design: .monospaced).foregroundStyle(Color.tingAmber)
                }
                Image(systemName: arrow)
                    .scaledFont(size: 10, weight: .semibold)
                    .foregroundStyle(Color.tingAmber)
            }
            }

        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(SequenceKey.spoken(item.key)), \(title)\(item.isGroup ? ", group" : "")\(isBrokenMicro ? ", not working" : "")")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var title: String {
        if case .micro(let id) = item.action { return microApps.bindingName(label: item.label, id: id) }
        if !item.label.isEmpty { return item.label }
        switch item.action {
        case .group: return "Group"
        case .app(let target):
            return Item.appPath(target).map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? target
        case .url(let url): return url
        case .micro(let id): return id
        case .open(let panel): return panel.rawValue
        case .window(let command): return command.title
        case .layout(let name): return name
        case .widget(let id): return id == WidgaSettings.allWidgets ? "All widgets" : id
        case .unsupported(_, let value): return value
        }
    }

    private var microIcon: MicroIcon? {
        if case .micro(let id) = item.action { return microApps.icon(id) }
        return nil
    }

    /// A micro-app binding whose micro-app is missing or broken.
    private var isBrokenMicro: Bool {
        if case .micro(let id) = item.action { return !microApps.resolve(id).isWorking }
        return false
    }

    private var arrow: String {
        switch item.action {
        case .group: "chevron.right"
        case .url: "arrow.up.right"
        case .app: "arrow.right"
        case .micro: "play"
        case .open: "arrow.right"
        case .window: "rectangle.inset.filled"
        case .layout, .widget: "rectangle.3.group"
        case .unsupported: "exclamationmark.triangle"
        }
    }
}

private struct BlinkingSlot: View {
    let isActive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        // Unmounting the pulsing view when the panel hides guarantees zero display-link work
        // while ordered out, and animating layer opacity avoids per-frame stroke rasterization.
        Group {
            if isActive && !reduceMotion {
                PulsingSlot()
            } else {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.tingAmber, lineWidth: 1.5)
                    .opacity(0.9)
            }
        }
        .frame(width: 30 * scale, height: 30 * scale)
        .accessibilityHidden(true)
    }

    private struct PulsingSlot: View {
        @State private var dimmed = false

        var body: some View {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.tingAmber, lineWidth: 1.5)
                .opacity(dimmed ? 0.25 : 0.9)
                .onAppear {
                    withAnimation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true)) {
                        dimmed = true
                    }
                }
        }
    }
}

/// Unknown key: a short shake, or a beep with Reduce Motion.
private struct Shake: ViewModifier {
    let token: Int
    @State private var offset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .offset(x: offset)
            .onChange(of: token) {
                guard !reduceMotion else { NSSound.beep(); return }
                withAnimation(.spring(response: 0.08, dampingFraction: 0.2)) { offset = 8 }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) {
                    withAnimation(.spring(response: 0.2, dampingFraction: 0.4)) { offset = 0 }
                }
            }
    }
}
