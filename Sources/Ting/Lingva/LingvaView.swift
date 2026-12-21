// The panel content: field, correction line, rows, detail pane and the shortcut footer.
import AppKit
import BobukUI
import TingCore
import SwiftUI

/// What the panel's keys and its footer do; the controller runs them.
struct LingvaViewActions {
    var primary: () -> Void
    var close: () -> Void
    var openSettings: () -> Void
    var showActions: () -> Void
    var scrollDetail: (Int) -> Void
    /// The footer: ↩, ⇥ and Esc. The rest are in the actions menu (⌘K).
    var footer: [PanelFooterCommand]
}

struct LingvaView: View {
    @ObservedObject var model: LingvaModel
    @ObservedObject var store: LingvaStore
    let focusToken: Int
    let showHeader: Bool
    let actions: LingvaViewActions

    /// One width with or without details, so the panel does not jump when ⌘D flips them.
    static let width: CGFloat = 900

    private var palette: PickerPalette { TingPickerStyle.palette }
    private var ink: Color { Color(nsColor: palette.text) }
    private var muted: Color { Color(nsColor: palette.secondary) }
    private var accent: Color { Color(nsColor: palette.accent) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showHeader {
                Text("Lingva")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(muted)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 20).padding(.top, 14)
            }
            LingvaInputField(text: $model.text, palette: palette, focusToken: focusToken,
                       onMove: model.move, onScroll: actions.scrollDetail, onReturn: actions.primary,
                       onOptionReturn: { model.translateNow(asTyped: true) },
                       onTab: model.takeCorrection, onCancel: actions.close)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                // The search box of launcha and Emojja: a lightly tinted, outlined field.
                .background(Color.tingInk.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.tingStroke.opacity(0.7), lineWidth: 0.75))
                .padding(.horizontal, 20).padding(.top, showHeader ? 10 : 18).padding(.bottom, 6)
            if let layoutFix = model.layoutFix {
                suggestionLine(label: model.correction == nil ? "Layout: " : "Layout, corrected: ",
                               segments: model.correction?.segments ?? [LingvaCorrection.Segment(layoutFix, changed: true)])
            } else if let correction = model.correction {
                suggestionLine(label: "Corrected: ", segments: correction.segments)
            }
            content
            PanelFooter(commands: actions.footer, settings: PanelFooterSettings.actions(actions.showActions))
                .padding(.horizontal, 20).padding(.bottom, 16)
        }
        .frame(width: Self.width)
        .foregroundStyle(ink)
        .pickerPanel(palette: palette)
        .background {
            RoundedRectangle(cornerRadius: PickerMetrics.panelRadius, style: .continuous)
                .fill(Color.tingPanel)
                .windowShadowFollowsSize()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Lingva")
    }

    @ViewBuilder private var content: some View {
        switch model.problem {
        case .noKey:
            VStack(spacing: 6) {
                Text("Add your \(store.settings.engine.title) key").font(.system(size: 14, weight: .semibold))
                Text("Lingva needs a \(store.settings.engine.title) API key to translate. Ting keeps it in the Keychain.")
                    .foregroundStyle(muted)
                Button("Open Settings", action: actions.openSettings)
                    .buttonStyle(QuietButtonStyle(palette: palette, prominent: true, height: 26))
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 22)
        case .other(let message):
            Text(message).foregroundStyle(Color(nsColor: .systemRed))
                .padding(.horizontal, 20).padding(.vertical, 12)
        case nil where !model.rows.isEmpty:
            HStack(alignment: .top, spacing: 10) {
                VStack(spacing: 2) { ForEach(model.rows) { row($0) } }
                if model.showsDetail {
                    Divider()
                    detail.frame(width: 360)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
        case nil:
            EmptyView()
        }
    }

    private func suggestionLine(label: String, segments: [LingvaCorrection.Segment]) -> some View {
        var line = AttributedString(label)
        line.foregroundColor = muted
        for segment in segments {
            var piece = AttributedString(segment.text)
            piece.foregroundColor = ink
            if segment.changed { piece.backgroundColor = accent.opacity(0.22) }
            line += piece
        }
        return HStack(spacing: 8) {
            Text(line).font(.system(size: 12)).lineLimit(1)
            Text("⇥ take · ⌥↩ translate as typed").font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(accent)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20).padding(.top, 8)
    }

    private func row(_ row: LingvaModel.Row) -> some View {
        PickerRow(selected: row.language == model.selected, palette: palette) {
            HStack(spacing: PickerMetrics.columnSpacing) {
                switch row.state {
                case .failed(let message):
                    Text(message).foregroundStyle(Color(nsColor: .systemRed)).lineLimit(1)
                case .loading where row.text.isEmpty:
                    ProgressView().controlSize(.small)
                default:
                    // Synonyms on the same line, so a row keeps its height.
                    (Text(row.text).font(.system(size: 13))
                        + Text(synonymText(row.language)).font(.system(size: 12)).foregroundColor(muted))
                        .lineLimit(1).truncationMode(.tail)
                        .opacity(row.state == .loading ? 0.45 : 1)
                }
                Spacer(minLength: 0)
                // By the source, not the state: the badge stays while an edited text waits for its run.
                if row.language == model.source {
                    Text("TYPED").font(.system(size: 9, weight: .semibold, design: .monospaced)).foregroundStyle(muted)
                        .padding(.horizontal, 4)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color(nsColor: palette.border)))
                }
                if isLearned(row) {
                    Text("● learned").font(.system(size: 11, weight: .bold)).foregroundStyle(accent)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.select(row.language) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(row.language == model.selected ? .isSelected : [])
    }

    private func synonymText(_ language: LingvaLanguage) -> String {
        guard let list = model.synonyms[language], !list.isEmpty else { return "" }
        return "   ≈ " + list.joined(separator: ", ")
    }

    private func isLearned(_ row: LingvaModel.Row) -> Bool {
        guard store.settings.learnEnabled, let entry = model.learnEntry else { return false }
        let front = LingvaLearnCSV.front(entry, store.settings.learnFront)
        return row.language == entry.frontLanguage(store.settings.learnFront) && store.learnedFronts.contains(front)
    }

    @ViewBuilder private var detail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                if let entry = model.entry {
                    Text(entry.dictionary.uppercased())
                        .font(.system(size: 9, weight: .semibold, design: .monospaced)).foregroundStyle(muted)
                    Text(entry.headword).font(.system(size: 17, weight: .semibold))
                    if let pronunciation = entry.pronunciation {
                        Text("| \(pronunciation) |").font(.system(size: 14)).foregroundStyle(accent)
                    }
                    Text(entry.body).font(.system(size: 12)).textSelection(.enabled)
                } else if let row = model.selectedRow {
                    Text(row.language.badge).font(.system(size: 9, weight: .semibold, design: .monospaced)).foregroundStyle(muted)
                    Text(row.text).font(.system(size: 13)).textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 4).padding(.vertical, 4)
        }
        // One height for every row and language, so the panel does not jump while you move between rows.
        .frame(height: 280)
    }
}
