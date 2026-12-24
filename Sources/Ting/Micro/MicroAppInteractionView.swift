import BobukCore
import BobukUI
import SwiftUI
import TingCore

@MainActor
@Observable
final class MicroAppInteractionModel {
    let request: MicroAppInteraction
    var text: String
    var query = "" {
        didSet {
            let matches = query.isEmpty ? choices : MicroAppInteraction.filterChoices(choices, matching: query)
            filteredChoices = ordered(matches)
            // The list keeps the chosen order, but ↩ takes the best match.
            selectedID = (query.isEmpty ? filteredChoices : matches).first?.id
        }
    }
    struct Sort: Equatable {
        var column: String
        var ascending: Bool
    }
    /// The columns of the list that have values, and the one that orders it now.
    private(set) var sortColumns: [String] = []
    private(set) var sort: Sort?
    var selectedID: Int?
    var error: String?
    /// The choices matching `query`, filtered once per change of the query: the view reads
    /// them several times per keystroke, and fuzzy matching a long list on each read lags typing.
    private(set) var filteredChoices: [MicroAppInteraction.Choice] = []
    /// The marked options of a `multiple` list; a mark stays while the filter hides its option.
    private(set) var marked: Set<Int> = []
    /// One icon or trailing text gives every row the place for it, so the texts stay in line.
    private(set) var hasIcons = false
    private(set) var hasTrailing = false

    init(_ request: MicroAppInteraction) {
        self.request = request
        if case .ask(_, let initial, _, _, _) = request { text = initial } else { text = "" }
        if case .choose(_, let choices, _, _, let columns) = request {
            sortColumns = columns.filter { column in choices.contains { $0.sort[column] != nil } }
            sort = sortColumns.first.map { Sort(column: $0, ascending: MicroAppInteraction.startsAscending(choices, by: $0)) }
        }
        filteredChoices = ordered(choices)
        hasIcons = choices.contains { $0.icon != nil }
        hasTrailing = choices.contains { $0.trailing != nil }
        selectedID = filteredChoices.first?.id
    }

    private func ordered(_ list: [MicroAppInteraction.Choice]) -> [MicroAppInteraction.Choice] {
        guard let sort else { return list }
        return MicroAppInteraction.sorted(list, by: sort.column, ascending: sort.ascending)
    }

    /// Orders the list by a column; the column that orders it already turns the order around.
    func sort(at index: Int) {
        guard sortColumns.indices.contains(index) else { return }
        let column = sortColumns[index]
        if sort?.column == column {
            sort?.ascending.toggle()
        } else {
            sort = Sort(column: column, ascending: MicroAppInteraction.startsAscending(choices, by: column))
        }
        // From the original order, so equal values never depend on the sort before.
        let shown = Set(filteredChoices.map(\.id))
        filteredChoices = ordered(choices.filter { shown.contains($0.id) })
        selectedID = filteredChoices.first?.id
    }

    var choices: [MicroAppInteraction.Choice] {
        if case .choose(_, let choices, _, _, _) = request { return choices }
        return []
    }

    var isChoice: Bool { if case .choose = request { return true }; return false }
    var isPreview: Bool { if case .preview = request { return true }; return false }
    /// The choose step asked for `details`: the selected value is shown beside the list.
    var showsDetails: Bool { if case .choose(_, _, let details, _, _) = request { return details }; return false }
    var isMultiple: Bool { if case .choose(_, _, _, let multiple, _) = request { return multiple }; return false }
    private var markedChoices: [MicroAppInteraction.Choice] { choices.filter { marked.contains($0.id) } }

    /// What ⌘↩ copies: the `copy` text of the selected option, or of every marked one by line.
    var copyText: String? {
        guard !marked.isEmpty else { return selectedChoice?.copy }
        let texts = markedChoices.compactMap(\.copy)
        return texts.isEmpty ? nil : texts.joined(separator: "\n")
    }

    func toggleMark(_ id: Int) {
        guard isMultiple else { return }
        if marked.remove(id) == nil { marked.insert(id) }
    }

    /// Tab: marks the selected option, or takes its mark away, and selects the next one.
    func markAndMoveOn() {
        guard isMultiple, let choice = selectedChoice else { return }
        toggleMark(choice.id)
        move(1)
    }
    var selectedChoice: MicroAppInteraction.Choice? { filteredChoices.first { $0.id == selectedID } }
    var multiline: Bool { if case .ask(_, _, _, let value, _) = request { return value }; return false }

    func move(_ delta: Int) {
        let list = filteredChoices
        guard !list.isEmpty else { selectedID = nil; return }
        let index = list.firstIndex { $0.id == selectedID } ?? 0
        selectedID = list[max(0, min(list.count - 1, index + delta))].id
    }

    func answer() -> String? {
        let value: String
        if isMultiple {
            // Nothing marked: the selected option alone, as in a plain list.
            let picked = marked.isEmpty ? selectedChoice.map { [$0] } ?? [] : markedChoices
            guard !picked.isEmpty else { return nil }
            value = MicroAppInteraction.answer(of: picked)
        } else if isChoice {
            guard let choice = selectedChoice else { return nil }
            value = choice.value
        } else { value = text }
        do { return try request.validate(value) }
        catch { self.error = String(describing: error); return nil }
    }
}

struct MicroAppInteractionBody: View {
    @Bindable var model: MicroAppInteractionModel
    var textSize: CGFloat = CGFloat(MicroAppsSettings.defaultResultTextSize)
    var cardWidth: CGFloat = CGFloat(MicroAppPanelLayout.defaultCardWidth)
    let onSubmit: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !model.request.prompt.isEmpty {
                Text(model.request.prompt).font(.headline).fixedSize(horizontal: false, vertical: true)
            }
            if case .preview(let text, let style) = model.request {
                SelectableText(text: MicroAppOutputRenderer.render(text, style: style, bodySize: textSize),
                               plainText: text, takesFocus: false,
                               textWidth: CGFloat(MicroAppPanelLayout.textWidth(cardWidth: Double(cardWidth))),
                               horizontalInset: 26)
                    // Reaches the card's edges; the text keeps its place and the scroller sits in the gutter.
                    .padding(.horizontal, -20)
                    .frame(height: 300).accessibilityLabel("Preview")
            } else if model.isChoice {
                TextField("Filter options", text: $model.query)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .accessibilityLabel("Filter options")
                if !model.sortColumns.isEmpty { sortBar }
                if model.showsDetails {
                    HStack(alignment: .top, spacing: 0) {
                        // The list's scroller sits in the gap before the divider.
                        choiceList(trailingGutter: 14)
                            .frame(width: CGFloat(model.hasIcons || model.hasTrailing ? MicroAppPanelLayout.choiceDetailsWideListWidth
                                                                          : MicroAppPanelLayout.choiceDetailsListWidth))
                            .padding(.trailing, 14)
                        Rectangle().fill(Color.tingStroke.opacity(0.5)).frame(width: 0.75)
                        ChoiceDetails(choice: model.selectedChoice, size: textSize)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .padding(.leading, 14)
                            .id(model.selectedID)
                    }
                    .frame(height: 300)
                } else {
                    choiceList(trailingGutter: 20)
                }
            } else if case .ask(_, _, let placeholder, let multiline, _) = model.request {
                if multiline {
                    ZStack(alignment: .topLeading) {
                        TextEditor(text: $model.text)
                            .font(.body)
                            .focused($focused)
                            .accessibilityLabel(model.request.prompt)
                        if model.text.isEmpty {
                            Text(placeholder).foregroundStyle(.secondary).padding(.horizontal, 6).padding(.top, 8)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .frame(height: 180)
                } else {
                    TextField(placeholder, text: $model.text)
                        .textFieldStyle(.roundedBorder)
                        .focused($focused)
                        .accessibilityLabel(model.request.prompt)
                }
            }
            if let error = model.error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .onAppear { focused = true }
    }

    private var sortBar: some View {
        HStack(spacing: 6) {
            Text("Sort").foregroundStyle(Color.tingMuted).accessibilityHidden(true)
            ForEach(Array(model.sortColumns.enumerated()), id: \.element) { index, column in
                let active = model.sort?.column == column
                let ascending = model.sort?.ascending == true
                Button { model.sort(at: index) } label: {
                    HStack(spacing: 4) {
                        Text(column).lineLimit(1)
                        // Always there, so the names do not move when the order changes.
                        Image(systemName: ascending ? "arrow.up" : "arrow.down")
                            .font(.system(size: 9, weight: .bold))
                            .opacity(active ? 1 : 0)
                    }
                    .foregroundStyle(active ? Color.tingAmber : Color.tingMuted)
                    .padding(.leading, 8)
                    .padding(.trailing, 5)
                    .padding(.vertical, 3)
                    .background(active ? Color.tingAmber.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Sort by \(column) (⌘\(index + 1)); again to turn the order around")
                .accessibilityLabel("Sort by \(column)")
                .accessibilityValue(active ? (ascending ? "ascending" : "descending") : "")
                .accessibilityAddTraits(active ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
    }

    /// Reaches the card's left edge and `trailingGutter` to the right, with the rows inset as
    /// before, so the scroller sits in the gutter rather than over the text.
    private func choiceList(trailingGutter: CGFloat) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(model.filteredChoices) { choice in
                        row(choice)
                        .id(choice.id)
                    }
                    if model.filteredChoices.isEmpty {
                        Text("No matching options").foregroundStyle(Color.tingMuted).padding(8)
                    }
                }
                .padding(.leading, 20)
                .padding(.trailing, trailingGutter)
            }
            .padding(.leading, -20)
            .padding(.trailing, -trailingGutter)
            .frame(height: min(300, max(70, CGFloat(model.filteredChoices.count) * 54)))
            .onChange(of: model.selectedID) { _, id in
                if let id { reader.scrollTo(id) }
            }
            // The same option can stay selected and move far away in the new order.
            .onChange(of: model.sort) {
                if let id = model.selectedID { reader.scrollTo(id) }
            }
        }
    }

    private func row(_ choice: MicroAppInteraction.Choice) -> some View {
        let selected = model.selectedID == choice.id
        let marked = model.marked.contains(choice.id)
        return HStack(spacing: 0) {
            if model.isMultiple {
                Button {
                    model.selectedID = choice.id
                    model.toggleMark(choice.id)
                } label: {
                    Image(systemName: marked ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 15))
                        .foregroundStyle(marked ? Color.tingAmber : Color.tingMuted)
                        .padding(.leading, 8)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(marked ? "Unmark \(choice.title)" : "Mark \(choice.title)")
            }
            Button {
                model.selectedID = choice.id
                // With marks a click goes on marking: it must not send the others by surprise.
                if model.marked.isEmpty { onSubmit() } else { model.toggleMark(choice.id) }
            } label: {
                HStack(spacing: 10) {
                    if model.hasIcons {
                        if let icon = choice.icon { IconView(icon, size: 28) } else { Color.clear.frame(width: 28, height: 28) }
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(choice.title).lineLimit(2)
                        if let subtitle = choice.subtitle {
                            Text(subtitle).font(.caption).foregroundStyle(Color.tingMuted).lineLimit(2)
                        }
                    }
                    .frame(minWidth: 80, alignment: .leading)
                    Spacer(minLength: 0)
                    if let trailing = choice.trailing {
                        Text(trailing).monospacedDigit().foregroundStyle(Color.tingMuted).lineLimit(1).layoutPriority(1)
                    }
                    if !model.isMultiple, selected || model.hasTrailing {
                        Image(systemName: "checkmark").foregroundStyle(Color.tingAmber).opacity(selected ? 1 : 0)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(selected ? Color.tingAmber.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 6))
    }
}

/// The selected option beside the list, like Clipbawd's preview: its `detail` as markdown, or else
/// its value as monospaced text.
private struct ChoiceDetails: View {
    let choice: MicroAppInteraction.Choice?
    let size: CGFloat

    var body: some View {
        if let detail = choice?.detail, !detail.isEmpty {
            let text = MicroAppOutputRenderer.markdown(detail, bodySize: size)
            SelectableText(text: text, plainText: text.textWithIconNames(in: NSRange(location: 0, length: text.length)),
                           takesFocus: false, textWidth: 360, horizontalInset: 0)
                // Reaches the card's right edge, as below.
                .padding(.trailing, -20)
                .accessibilityLabel("Preview")
        } else if let text = choice?.value, !text.isEmpty {
            ScrollView(.vertical) {
                Text(text)
                    .font(.system(size: CGFloat(MicroAppPanelLayout.monoSize(forBodySize: Double(size))), design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
                    .padding(.trailing, 20)
            }
            // Reaches the card's right edge, so the scroller sits in the gutter, not over the text.
            .padding(.trailing, -20)
            .accessibilityLabel("Preview")
        } else {
            Text("No preview").font(.caption).foregroundStyle(Color.tingMuted).padding(.top, 8)
        }
    }
}
