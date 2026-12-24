// The launcha panel in the Ting style: graphite card, amber top rule, a search input and a
// list of apps (or files when no app matches) with their real icons.
import AppKit
import SwiftUI
import TingCore
import TingWidga
import BobukUI

struct LaunchaView: View {
    let model: LaunchaModel
    let chrome: LaunchaChrome
    let onActivate: (_ reveal: Bool) -> Void
    let onDismiss: () -> Void
    var onEditShortcut: (LaunchaRow) -> Void = { _ in }
    /// The gear: the actions menu.
    var onShowActions: (() -> Void)? = nil
    /// The card's height, whenever it changes: the panel fits its window to it.
    var onCardHeight: (CGFloat) -> Void = { _ in }

    var body: some View {
        ZStack(alignment: .top) {
            // A click beside the card (its shadow margin) closes launcha.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)
            // Its own height, not the window's: the window follows the card.
            LaunchaCardHeight(limit: chrome.maxCardHeight) {
                LaunchaCard(model: model, chrome: chrome, onActivate: onActivate, onDismiss: onDismiss,
                            onEditShortcut: onEditShortcut, onShowActions: onShowActions)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onCardHeight($0) }
            .padding(.top, LaunchaController.cardTop)
        }
        // A card taller than the window, until the window follows it, keeps its top in place.
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
        .tingPanelTextScale()
    }
}

/// The card at its own height whatever the window's, up to `limit`: above it the result list gives
/// way, so the explanation of folder access never pushes the footer out of the window.
private struct LaunchaCardHeight: Layout {
    let limit: CGFloat

    private func proposal(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: proposal.width, height: limit.isFinite ? limit : nil)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(self.proposal(proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: self.proposal(proposal))
    }
}

extension LaunchaView {
    /// What launcha and its selected row can do (`PanelActions.launcha`), each with the handler its key calls:
    /// ↩ and ⌘↩ `onActivate`, ⇧⌘K `onEditShortcut`, ⌘↓ `selectFirstFile`, Esc `onDismiss`.
    static func actions(model: LaunchaModel, onActivate: @escaping (_ reveal: Bool) -> Void,
                        onEditShortcut: @escaping (LaunchaRow) -> Void,
                        onDismiss: @escaping () -> Void) -> [PanelMenuAction] {
        let state = PanelActions.LaunchaState(hasSelection: model.selectedRow != nil,
                                              canReveal: model.selectedRow?.revealURL != nil,
                                              canJumpToFiles: model.canJumpToFiles,
                                              canEditShortcut: model.selectedRow?.shortcutTarget != nil)
        return PanelMenuAction.list(PanelActions.launcha(state)) { id in
            switch id {
            case .open: onActivate(false)
            case .reveal: onActivate(true)
            case .jumpToFiles: model.selectFirstFile()
            case .editShortcut: if let row = model.selectedRow { onEditShortcut(row) }
            case .close: onDismiss()
            default: break
            }
        }
    }

    /// The footer: ↩ and Esc. ⌘↩, ⌘↓ and ⌘⇧K are in the actions menu (#99).
    static func footerCommands(model: LaunchaModel, onActivate: @escaping (_ reveal: Bool) -> Void,
                               onEditShortcut: @escaping (LaunchaRow) -> Void,
                               onDismiss: @escaping () -> Void) -> [PanelFooterCommand] {
        actions(model: model, onActivate: onActivate, onEditShortcut: onEditShortcut, onDismiss: onDismiss).footerCommands
    }
}

private struct LaunchaCard: View {
    @Bindable var model: LaunchaModel
    let chrome: LaunchaChrome
    let onActivate: (_ reveal: Bool) -> Void
    let onDismiss: () -> Void
    let onEditShortcut: (LaunchaRow) -> Void
    let onShowActions: (() -> Void)?
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let editor = chrome.shortcutEditor {
                LaunchaShortcutEditorView(editor: editor)
            } else {
            if chrome.showHeader {
                HStack(spacing: 8) {
                    TingMark(size: 14)
                    MonoLabel("Ting  ·  launcha", size: 10, tracking: 2).foregroundStyle(Color.tingAmber)
                    Spacer()
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                HStack(spacing: 10) {
                    LeaderToken(leader: chrome.leader, taps: 2, description: chrome.tokenDescription)
                    searchBox(trailingToken: false)
                }
                .padding(.top, 14)
            } else {
                searchBox(trailingToken: true)
            }
            results
            if let row = model.selectedRow, let problem = chrome.appShortcutProblems[row.id] {
                notice(problem, symbol: "exclamationmark.triangle", color: .tingAmber)
            }
            notices
            PanelFooter(commands: LaunchaView.footerCommands(model: model, onActivate: onActivate,
                                                             onEditShortcut: onEditShortcut, onDismiss: onDismiss),
                        settings: onShowActions.map { PanelFooterSettings.actions($0) })
            }
        }
        .foregroundStyle(Color.tingInk)
        .padding(.horizontal, 20)
        .padding(.top, chrome.showHeader ? 20 : 18)
        .padding(.bottom, 16)
        .frame(width: LaunchaController.cardWidth * scale)
        .pickerPanel(palette: TingPickerStyle.palette)
        .background {
            RoundedRectangle(cornerRadius: PickerMetrics.panelRadius, style: .continuous)
                .fill(Color.tingPanel)
                .windowShadowFollowsSize()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("launcha")
    }

    private func searchBox(trailingToken: Bool) -> some View {
        HStack(spacing: 8) {
            LaunchaSearchField(text: $model.query, placeholder: "Search apps and files",
                               focusToken: chrome.focusToken,
                               onMove: { model.moveSelection(by: $0) },
                               onSubmit: { onActivate(false) },
                               onCancel: onDismiss)
            if trailingToken {
                LeaderToken(leader: chrome.leader, taps: 2, boxed: false, description: chrome.tokenDescription)
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .frame(height: 40 * scale)
        .background(Color.tingInk.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.tingStroke.opacity(0.7), lineWidth: 0.75))
    }

    @ViewBuilder private var results: some View {
        if model.rows.isEmpty {
            if let message = model.statusMessage {
                Label {
                    Text(message.text).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    if case .problem = message { Image(systemName: "exclamationmark.triangle") }
                }
                .scaledFont(size: 12)
                .foregroundStyle(messageColor(message))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 12)
                .accessibilityAddTraits(.updatesFrequently)
            }
        } else {
            ResultList(model: model, chrome: chrome, onActivate: onActivate)
                .padding(.top, 10)
        }
    }

    private func messageColor(_ message: LaunchaModel.Message) -> Color {
        if case .problem = message { return .tingAmber }
        return .tingMuted
    }

    @ViewBuilder private var notices: some View {
        if let incomplete = model.incompleteMessage {
            notice(incomplete, symbol: "exclamationmark.triangle", color: .tingAmber)
        }
        if let problem = model.consentError ?? model.historyIssue {
            notice(problem, symbol: "exclamationmark.triangle", color: .tingAmber)
        }
        if model.isExplainingConsent {
            ConsentExplanation(onAllow: {
                model.allowProtectedFolders()
                chrome.focusToken += 1
            }, onCancel: {
                model.isExplainingConsent = false
                chrome.focusToken += 1
            })
            .padding(.top, 10)
        } else if model.showsConsentNotice {
            HStack(spacing: 6) {
                Image(systemName: "lock").scaledFont(size: 10)
                Text("Desktop, Documents and Downloads were not searched.")
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                Button("Search Them…") { model.isExplainingConsent = true }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.tingAmber)
                    .help("Explains what changes and which macOS prompts may appear")
            }
            .scaledFont(size: 11)
            .foregroundStyle(Color.tingMuted)
            .padding(.top, 10)
        }
    }

    private func notice(_ text: String, symbol: String, color: Color) -> some View {
        Label(text, systemImage: symbol)
            .scaledFont(size: 11)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 10)
    }
}

private struct ConsentExplanation: View {
    let onAllow: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Search Desktop, Documents and Downloads?")
                .scaledFont(size: 12, weight: .semibold)
            Text("launcha will also list apps on your Desktop and find files in these folders. macOS may ask you to allow Ting to access each folder; launcha closes while macOS asks. You can turn this off in Settings.")
                .scaledFont(size: 11)
                .foregroundStyle(Color.tingMuted)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Not Now", action: onCancel).buttonStyle(.tingQuiet())
                Button("Allow Access", action: onAllow).buttonStyle(.tingQuiet(prominent: true))
            }
        }
        .padding(12)
        .background(Color.tingInk.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}

private struct ResultList: View {
    let model: LaunchaModel
    let chrome: LaunchaChrome
    let onActivate: (_ reveal: Bool) -> Void

    static let rowHeight = PickerMetrics.rowHeight
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        let rows = model.rows
        let selection = model.selection
        let preparedQuery = model.query.isEmpty ? nil : FuzzyQuery(model.query)
        let fileLayouts = model.fileLayouts(of: model.query.trimmingCharacters(in: .whitespacesAndNewlines))
        let shortcuts = chrome.hotkeys
        let running = model.running
        let previews = model.widgetPreviews
        let contentHeight = LaunchaRow.listHeight(rows, previews: previews) * scale
        // Less only when the card would outgrow its window (`LaunchaCardHeight`).
        let listHeight = min(contentHeight, chrome.maxListHeight)
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        ResultRow(row: row, preparedQuery: preparedQuery, fileLayouts: fileLayouts, selected: index == selection, icons: chrome.icons,
                                  shortcut: row.shortcutTarget.flatMap { shortcuts[$0] }, running: row.isApp && running.contains(row.id),
                                  preview: row.widgetPreview(in: previews)) {
                            model.select(row.id)
                            onActivate(false)
                        }
                        .id(row.id)
                    }
                }
                // Rows keep their place; the scroller sits in the gutter at the card's edge.
                .padding(.horizontal, 12)
            }
            .scrollIndicators(contentHeight > chrome.maxListHeight ? .automatic : .never)
            .frame(minHeight: min(contentHeight, Self.rowHeight * scale), idealHeight: listHeight, maxHeight: listHeight)
            .padding(.horizontal, -20)
            .onChange(of: selection) {
                // No animation: also right for Reduce Motion.
                if rows.indices.contains(selection) { proxy.scrollTo(rows[selection].id) }
            }
            .onChange(of: model.rowsVersion) {
                // Refreshes preserve the selected result; keep it visible after reordering too.
                if rows.indices.contains(selection) {
                    proxy.scrollTo(rows[selection].id, anchor: selection == 0 ? .top : nil)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(rows.contains { $0.isApp || $0.isMicro } || rows.allSatisfy(\.isCalculation) ? "Apps" : "Files")
    }
}

extension LaunchaRow {
    /// A widget row with a live preview is this tall (unscaled): its name and the preview below.
    static let widgetPreviewRowHeight: CGFloat = 52

    /// The live preview of a widget row; a locked one shows its lock as the detail instead.
    func widgetPreview(in previews: [String: WidgetPanelRow]) -> WidgetPanelRow? {
        guard case .widget(let id) = kind else { return nil }
        return previews[id]
    }

    /// The unscaled height of the list: preview rows are taller than the others.
    static func listHeight(_ rows: [LaunchaRow], previews: [String: WidgetPanelRow]) -> CGFloat {
        rows.reduce(0) { total, row in
            total + (row.widgetPreview(in: previews)?.lock == nil && row.widgetPreview(in: previews) != nil
                ? widgetPreviewRowHeight : PickerMetrics.rowHeight)
        }
    }

    /// Character offsets of the first of `layouts` in `name`, matched as the file search does; nil
    /// when `name` contains none of them.
    static func literalPositions(of layouts: [String], in name: String) -> [Int]? {
        guard let range = LaunchaSpotlight.nameRange(of: layouts, in: name) else { return nil }
        let start = name.distance(from: name.startIndex, to: range.lowerBound)
        return Array(start..<(start + name.distance(from: range.lowerBound, to: range.upperBound)))
    }
}

private struct ResultRow: View {
    let row: LaunchaRow
    /// Prepared once per list so rows do not re-parse the query or keyboard layout variants.
    let preparedQuery: FuzzyQuery?
    /// The query as typed, and on the other keyboard layouts with `launcha.fileLayoutSwap`: files
    /// are found by name containing one of them, so they highlight it as is.
    let fileLayouts: [String]
    let selected: Bool
    let icons: LaunchaIconCache
    let shortcut: Hotkey?
    /// An app that is already open: a dot under its icon, as in the Dock.
    let running: Bool
    /// The live preview of a widget row.
    var preview: WidgetPanelRow?
    let action: () -> Void
    @Environment(\.panelTextScale) private var scale

    /// Files highlight the typed text, punctuation included; other rows the fuzzy match.
    private var title: AttributedString {
        if row.isCalculation { return AttributedString(row.name) }
        if case .file = row.kind, let positions = LaunchaRow.literalPositions(of: fileLayouts, in: row.name) {
            return .highlighting(row.name, positions: positions, color: .tingAmber)
        }
        return preparedQuery.map { .highlighting(row.name, query: $0, color: .tingAmber) } ?? AttributedString(row.name)
    }

    var body: some View {
        Button(action: action) {
            PickerRow(selected: selected, palette: TingPickerStyle.palette) {
            HStack(spacing: PickerMetrics.columnSpacing) {
                if case .widget = row.kind {
                    Image(systemName: "rectangle.3.group").scaledFont(size: 16).frame(width: 24, height: 24)
                } else if case .clipbawd = row.kind {
                    Image(systemName: "list.clipboard").scaledFont(size: 16).frame(width: 24, height: 24)
                } else if case .schedule = row.kind {
                    Image(systemName: "calendar").scaledFont(size: 16).foregroundStyle(Color.tingAmber).frame(width: 24, height: 24)
                } else if case .chatta = row.kind {
                    Image(systemName: "sparkles").scaledFont(size: 16).foregroundStyle(Color.tingAmber).frame(width: 24, height: 24)
                } else if case .chattaWithoutHistory = row.kind {
                    Image(systemName: TingPanel.chattaWithoutHistory.symbol).scaledFont(size: 16).foregroundStyle(Color.tingAmber).frame(width: 24, height: 24)
                } else if case .emojja = row.kind {
                    Image(systemName: "face.smiling").scaledFont(size: 16).foregroundStyle(Color.tingAmber).frame(width: 24, height: 24)
                } else if case .lingva = row.kind {
                    Image(systemName: TingPanel.lingva.symbol).scaledFont(size: 16).foregroundStyle(Color.tingAmber).frame(width: 24, height: 24)
                } else if case .scratchpad = row.kind {
                    Image(systemName: TingPanel.scratchpad.symbol).scaledFont(size: 16).foregroundStyle(Color.tingAmber).frame(width: 24, height: 24)
                } else if case .poppa = row.kind {
                    Image(systemName: TingPanel.poppa.symbol).scaledFont(size: 16).foregroundStyle(Color.tingAmber).frame(width: 24, height: 24)
                } else if case .windowSwitch = row.kind {
                    Image(systemName: TingPanel.windows.symbol).scaledFont(size: 16).foregroundStyle(Color.tingAmber).frame(width: 24, height: 24)
                } else if case .gallery = row.kind {
                    Image(systemName: "square.stack.3d.up").scaledFont(size: 16).foregroundStyle(Color.tingAmber).frame(width: 24, height: 24)
                } else if case .window(let window) = row.kind {
                    if let url = window.appURL {
                        RowIcon(url: url, icons: icons)
                    } else {
                        Image(systemName: "macwindow").scaledFont(size: 16).frame(width: 24 * scale, height: 24 * scale)
                    }
                } else if row.isLowkeySite {
                    Image(systemName: "globe").scaledFont(size: 16).frame(width: 24, height: 24)
                } else if case .settingsPane = row.kind, let app = ResultRow.systemSettingsApp {
                    RowIcon(url: app, icons: icons)
                } else if case .quicklink(let link, _) = row.kind {
                    if let url = Self.iconURL(of: link) {
                        RowIcon(url: url, icons: icons)
                    } else {
                        Image(systemName: "link").scaledFont(size: 16).foregroundStyle(Color.tingAmber).frame(width: 24 * scale, height: 24 * scale)
                    }
                } else if row.isShortcut {
                    Image(systemName: "square.2.layers.3d").scaledFont(size: 16).frame(width: 24 * scale, height: 24 * scale)
                } else if row.isMicro {
                    MicroRowIcon(isWorking: row.isWorking, icon: row.microIcon)
                } else if row.isCalculation {
                    CalculationRowIcon()
                } else if let url = row.url {
                    RowIcon(url: url, icons: icons)
                        .overlay(alignment: .bottom) { if running { RunningDot() } }
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .scaledFont(size: row.isCalculation ? 15 : 13, weight: row.isCalculation ? .semibold : .medium,
                                    design: row.isCalculation ? .monospaced : nil)
                        .lineLimit(1).truncationMode(.middle)
                        .textSelection(.disabled)
                    if let preview, preview.lock == nil {
                        LaunchaWidgetPreview(row: preview)
                    } else if let message = preview?.message {
                        Label(message, systemImage: "lock.fill").scaledFont(size: 10.5)
                            .foregroundStyle(Color.tingAmber).lineLimit(1).truncationMode(.middle)
                    } else if !row.detail.isEmpty {
                        Text(row.detail).scaledFont(size: 10.5)
                            .foregroundStyle(row.isWorking ? Color.tingMuted : Color.tingAmber)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
                .frame(height: preview.map { $0.lock == nil ? LaunchaRow.widgetPreviewRowHeight * scale : nil } ?? nil)
                Spacer(minLength: 8)
                if let shortcut {
                    Text(shortcut.display).scaledFont(size: 10, design: .monospaced)
                        .foregroundStyle(Color.tingMuted)
                        .accessibilityLabel("Global shortcut \(shortcut.display)")
                }
                if selected {
                    Image(systemName: row.isCalculation ? "doc.on.doc" : row.isApp || row.isWindow || row.isMicro || row.isLowkeySite || row.isSettingsPane || row.isShortcut ? "arrow.right" : "arrow.up.right")
                        .scaledFont(size: 10, weight: .semibold)
                        .foregroundStyle(Color.tingAmber)
                        .accessibilityHidden(true)
                }
            }
            }

        }
        .buttonStyle(.plain)
        // Focus stays in the search field: with macOS keyboard navigation on, a focused row would
        // draw a ring that looks like a second selection (#46).
        .focusable(false)
        .help(help)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(accessibilityHint)
        .contextMenu {
            if row.shortcutTarget != nil {
                Button(shortcut == nil ? "Set Global Shortcut…" : "Change Global Shortcut…",
                       systemImage: "keyboard") {
                    NotificationCenter.default.post(name: .launchaEditShortcut, object: row.id)
                }
                if shortcut != nil {
                    Button("Remove Global Shortcut", systemImage: "keyboard.badge.ellipsis", role: .destructive) {
                        NotificationCenter.default.post(name: .launchaRemoveShortcut, object: row.id)
                    }
                }
            }
        }
    }

    /// A local file shows its own icon; a link the icon of the app that opens it.
    private static func iconURL(of link: Quicklink) -> URL? {
        guard let url = link.url else { return nil }
        if url.isFileURL { return url }
        if let app = link.openWith { return ActionRunner.appURL(app) }
        return NSWorkspace.shared.urlForApplication(toOpen: url)
    }

    /// System Settings: its icon stands for every pane.
    private static let systemSettingsApp = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences")

    private var help: String {
        if case .widget = row.kind { return "Toggle widget \(row.name)" }
        if row.isMicro { return row.detail.isEmpty ? row.name : "\(row.name): \(row.detail)" }
        if row.isCalculation { return row.name }
        if row.isLowkeySite { return "\(row.name): \(row.detail)" }
        if row.isShortcut { return "Run the shortcut \(row.name)" }
        if case .quicklink(let link, _) = row.kind { return "\(row.name): \(link.link)" }
        if case .clipbawd = row.kind { return "Open Clipbawd clipboard history" }
        if case .schedule = row.kind { return "Open My Schedule calendar" }
        if case .chatta = row.kind { return "Open Chatta agent chat" }
        if case .chattaWithoutHistory = row.kind { return "Open an agent chat that Ting does not save" }
        if row.isSettingsPane { return "Open \(row.name) in System Settings" }
        if case .emojja = row.kind { return "Open Emojja emoji and symbols" }
        if case .lingva = row.kind { return "Open Lingva translator" }
        if case .scratchpad = row.kind { return "Open Scratchpad notes" }
        if case .poppa = row.kind { return "Fire Poppa confetti" }
        if case .windowSwitch = row.kind { return "Open Switch Window" }
        if case .gallery = row.kind { return "Open the App Gallery" }
        if row.isWindow { return "Switch to \(row.name) in \(row.detail)" }
        return row.isApp ? row.name : row.url?.path ?? row.name
    }

    private var accessibilityLabel: String {
        switch row.kind {
        case .app: running ? "\(row.name), app, running" : "\(row.name), app"
        case .file: "\(row.name), file in \(row.detail)"
        case .micro(_, _, let isWorking):
            isWorking ? "\(row.name), micro-app" : "\(row.name), micro-app, not working. \(row.detail)"
        case .calculation: "Result \(row.name)"
        case .widget: "\(row.name), Widga widget"
        case .clipbawd: "Clipbawd, clipboard history"
        case .schedule: "My Schedule, calendar events and availability"
        case .chatta: "Chatta, AI agent chat"
        case .chattaWithoutHistory: "Chatta Without History, AI agent chat that is not saved"
        case .emojja: "Emojja, emoji and symbols"
        case .lingva: "Lingva, translator"
        case .scratchpad: "Scratchpad, quick notes"
        case .poppa: "Poppa, confetti"
        case .windowSwitch: "Switch Window, open windows"
        case .gallery: "App Gallery, micro-apps to install"
        case .window(let window): window.isOnOtherSpace ? "\(window.appName), on another Space" : "\(row.name), window of \(row.detail)"
        case .lowkeySite: "\(row.name), lowkey site. \(row.detail)"
        case .settingsPane: "\(row.name), System Settings pane"
        case .shortcut: "\(row.name), shortcut"
        case .quicklink: "\(row.name), quicklink. \(row.detail)"
        }
    }

    private var accessibilityHint: String {
        switch row.kind {
        case .app: "Opens the app"
        case .file: "Opens the file with its usual app"
        case .micro(_, _, let isWorking): isWorking ? "Starts the micro-app" : "Shows the error of the file"
        case .calculation: "Copies the result"
        case .widget: "Toggles widget visibility"
        case .clipbawd: "Opens clipboard history"
        case .schedule: "Opens upcoming calendar events and availability"
        case .chatta: "Opens Chatta agent chat"
        case .chattaWithoutHistory: "Opens an agent chat that Ting does not save"
        case .emojja: "Opens the emoji and symbols picker"
        case .lingva: "Opens the translator"
        case .scratchpad: "Opens your notes"
        case .poppa: "Fires confetti over the screen"
        case .windowSwitch: "Lists the open windows to switch to"
        case .gallery: "Lists the micro-apps you can install"
        case .window: "Switches to the window"
        case .lowkeySite: "Opens the site in its lowkey profile"
        case .settingsPane: "Opens the pane in System Settings"
        case .shortcut: "Runs the shortcut"
        case .quicklink(let link, _): link.openWith == nil ? "Opens the link" : "Opens the link with its app"
        }
    }
}

/// A calculation: an equals sign in the amber of Ting.
private struct CalculationRowIcon: View {
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        Image(systemName: "equal")
            .scaledFont(size: 13, weight: .bold)
            .foregroundStyle(Color.tingAmber)
            .frame(width: 24 * scale, height: 24 * scale)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.tingAmber.opacity(0.14)))
            .accessibilityHidden(true)
    }
}

/// A micro-app has no app icon: its own `icon`, else a terminal symbol, or a warning for a broken file.
private struct MicroRowIcon: View {
    let isWorking: Bool
    let icon: MicroIcon?
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        Group {
            if isWorking, icon != nil {
                MicroIconView(icon: icon, size: 16)
            } else {
                Image(systemName: isWorking ? MicroIcon.defaultSymbol : "exclamationmark.triangle")
                    .scaledFont(size: 13, weight: .medium)
            }
        }
            .foregroundStyle(isWorking ? Color.tingInk.opacity(0.75) : Color.tingAmber)
            .frame(width: 24 * scale, height: 24 * scale)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.tingInk.opacity(0.06)))
            .accessibilityHidden(true)
    }
}

/// Below the 24-point icon, inside the 40-point row, so it costs no layout.
private struct RunningDot: View {
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        Circle().fill(Color.tingMuted).frame(width: 2.5 * scale, height: 2.5 * scale).offset(y: 4.5 * scale).accessibilityHidden(true)
    }
}

private struct RowIcon: View {
    let url: URL
    let icons: LaunchaIconCache
    @State private var image: NSImage?
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: 5).fill(Color.tingInk.opacity(0.06))
            }
        }
        .frame(width: 24 * scale, height: 24 * scale)
        .accessibilityHidden(true)
        .task(id: url) { image = await icons.icon(for: url) }
    }
}

/// A Launcha widget row shows the widget under its name, at most 32 points high.
private struct LaunchaWidgetPreview: View {
    static let height: CGFloat = 32
    let row: WidgetPanelRow
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        HStack(spacing: 6) {
            WidgetPanelPreview(row: row, maxHeight: Self.height * scale)
                .opacity(row.isStale ? 0.5 : 1)
            if let age = row.age {
                Text(WidgetPanels.ageText(age)).scaledFont(size: 10, weight: .semibold, design: .monospaced)
                    .foregroundStyle(Color.tingMuted).fixedSize()
            }
            if row.hasFailure {
                Circle().fill(Color.orange).frame(width: 7 * scale, height: 7 * scale)
                    .accessibilityLabel("Source failed")
            }
        }
        .frame(height: Self.height * scale)
    }
}
