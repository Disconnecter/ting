import AppKit
import BobukCore
import SwiftUI

/// Copies plain raw text (never RTF/HTML) to the macOS pasteboard.
@MainActor enum PlainPasteboard {
    static func copy(_ raw: String, to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(raw, forType: .string)
    }
}

struct ChatMarkdownView: View, Equatable {
    let rawMarkdown: String
    let ink: Color
    let muted: Color
    let accent: Color
    let elevated: Color
    let line: Color
    /// Multiplies every font size; see `ChatTextScale`.
    var scale: CGFloat = 1
    @State private var copiedCodeIndex: Int?
    /// Pictures of the icons in the text, once loaded; nil for one that cannot be shown.
    @State private var icons: [IconSource: NSImage?] = [:]

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rawMarkdown == rhs.rawMarkdown
            && lhs.ink == rhs.ink
            && lhs.muted == rhs.muted
            && lhs.accent == rhs.accent
            && lhs.elevated == rhs.elevated
            && lhs.line == rhs.line
            && lhs.scale == rhs.scale
    }

    private func scaled(_ size: CGFloat) -> CGFloat { size * scale }

    var body: some View {
        let blocks = MarkdownText.parse(rawMarkdown, options: .chat)
        let sources = Self.pictures(in: blocks)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { idx, block in
                blockView(block, index: idx)
            }
        }
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            // A reply can name any file: it is shown in Finder, never opened.
            MarkdownLinkAction.follow(url)
            return .handled
        })
        .task(id: sources) {
            for source in sources where icons[source] == nil {
                let image = await IconStore.shared.image(for: source)
                icons.updateValue(image, forKey: source)
            }
        }
    }

    /// The icons whose pictures have to be loaded.
    static func pictures(in blocks: [MarkdownBlock]) -> Set<IconSource> {
        let spans = blocks.flatMap { block -> [MarkdownSpan] in
            switch block {
            case .heading(_, let spans), .paragraph(let spans), .quote(let spans): spans
            case .list(let items): items.flatMap(\.spans)
            case .table(let table): (table.header + table.rows.flatMap { $0 }).flatMap { $0 }
            case .code, .rule: []
            }
        }
        return Set(spans.compactMap(\.icon).filter {
            switch $0 {
            case .app, .file, .picture: true
            case .glyph, .symbol, .placeholder: false
            }
        })
    }

    @ViewBuilder private func blockView(_ block: MarkdownBlock, index: Int) -> some View {
        switch block {
        case let .heading(level, spans):
            let size = scaled(level == 1 ? 16 : (level == 2 ? 14.5 : 13.5))
            inlineText(spans, size: size)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(ink)
                .padding(.top, level <= 2 ? 4 : 2)

        case let .paragraph(spans):
            inlineText(spans, size: scaled(13.5))
                .font(.system(size: scaled(13.5)))
                .lineSpacing(4)
                .foregroundStyle(ink)

        case let .quote(spans):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(accent.opacity(0.6))
                    .frame(width: 2)
                inlineText(spans, size: scaled(13))
                    .font(.system(size: scaled(13)))
                    .lineSpacing(3.5)
                    .foregroundStyle(muted)
            }
            .padding(.vertical, 2)

        case let .list(items):
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    listItem(item)
                }
            }

        case let .code(language, code):
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    if !language.isEmpty {
                        Text(language.uppercased())
                            .font(.system(size: scaled(10), weight: .medium, design: .monospaced))
                            .foregroundStyle(muted)
                    }
                    Spacer()
                    Button {
                        PlainPasteboard.copy(code)
                        copiedCodeIndex = index
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(1.2))
                            if copiedCodeIndex == index { copiedCodeIndex = nil }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: copiedCodeIndex == index ? "checkmark" : "doc.on.doc")
                                .font(.system(size: scaled(10)))
                            Text(copiedCodeIndex == index ? "Copied" : "Copy")
                                .font(.system(size: scaled(10.5), weight: .medium))
                        }
                        .foregroundStyle(copiedCodeIndex == index ? accent : muted)
                    }
                    .buttonStyle(.plain)
                    .help("Copy raw code")
                }
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 4)

                ScrollView(.horizontal, showsIndicators: false) {
                    Text(code)
                        .font(.system(size: scaled(12), design: .monospaced))
                        .lineSpacing(3.5)
                        .foregroundStyle(ink)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 9)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(line, lineWidth: 1)
            }

        case .rule:
            Rectangle()
                .fill(line)
                .frame(height: 1)
                .padding(.vertical, 4)

        case let .table(table):
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 0) {
                    if table.hasHeader {
                        GridRow {
                            ForEach(Array(table.header.enumerated()), id: \.offset) { column, header in
                                inlineText(header, size: scaled(12))
                                    .font(.system(size: scaled(12), weight: .semibold))
                                    .foregroundStyle(ink)
                                    .padding(.vertical, 7)
                                    .gridColumnAlignment(Self.alignment(table.alignments[column]))
                            }
                        }
                        Divider().gridCellUnsizedAxes(.horizontal)
                    }
                    ForEach(Array(table.rows.enumerated()), id: \.offset) { rowIdx, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { column, cell in
                                inlineText(cell, size: scaled(12.5))
                                    .font(.system(size: scaled(12.5)))
                                    .foregroundStyle(ink)
                                    .padding(.vertical, 6)
                                    .gridColumnAlignment(Self.alignment(table.alignments[column]))
                            }
                        }
                        if rowIdx < table.rows.count - 1 {
                            Rectangle()
                                .fill(line.opacity(0.6))
                                .frame(height: 1)
                                .gridCellUnsizedAxes(.horizontal)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 2)
            }
            .background(elevated.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(line, lineWidth: 1)
            }
        }
    }

    private func listItem(_ item: MarkdownListItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: item.marker == .bullet ? 8 : 6) {
            switch item.marker {
            case .bullet:
                Text(item.depth % 2 == 0 ? "•" : "◦")
                    .font(.system(size: scaled(13.5), weight: .semibold))
                    .foregroundStyle(muted)
            case .number(let number):
                Text(verbatim: "\(number).")
                    .font(.system(size: scaled(12.5), weight: .medium, design: .monospaced))
                    .foregroundStyle(muted)
            }
            inlineText(item.spans, size: scaled(13.5))
                .font(.system(size: scaled(13.5)))
                .lineSpacing(3.5)
                .foregroundStyle(ink)
        }
        .padding(.leading, 4 + CGFloat(item.depth) * scaled(16))
    }

    private static func alignment(_ alignment: MarkdownTable.Alignment) -> HorizontalAlignment {
        switch alignment {
        case .left: .leading
        case .center: .center
        case .right: .trailing
        }
    }

    /// Text with its icons between. The runs without icons stay one `AttributedString` each.
    private func inlineText(_ spans: [MarkdownSpan], size: CGFloat) -> Text {
        var text = Text(verbatim: "")
        var plain: [MarkdownSpan] = []
        for span in spans {
            guard let icon = span.icon else { plain.append(span); continue }
            text = text + Text(Self.attributed(plain)) + iconText(icon, name: span.text, size: size)
            plain = []
        }
        return text + Text(Self.attributed(plain))
    }

    private func iconText(_ icon: IconSource, name: String, size: CGFloat) -> Text {
        switch icon {
        case .symbol(let symbol):
            guard NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil else {
                return Text(verbatim: "![\(name)](\(symbol))")
            }
            return Text(Image(systemName: symbol)).accessibilityLabel(Text(verbatim: name))
        case .placeholder, .glyph:
            return Text(Image(systemName: IconStore.placeholderSymbol)).accessibilityLabel(Text(verbatim: name))
        case .app, .file, .picture:
            let side = (size * 1.15).rounded()
            let picture: NSImage
            if let image = IconStore.shared.cached(icon) ?? icons[icon] ?? nil {
                picture = image.fitted(side)
            } else if icons[icon] != nil {
                return Text(Image(systemName: IconStore.placeholderSymbol)).accessibilityLabel(Text(verbatim: name))
            } else {
                picture = NSImage(size: NSSize(width: side, height: side))
            }
            return Text(Image(nsImage: picture)).baselineOffset(-size * 0.18).accessibilityLabel(Text(verbatim: name))
        }
    }

    /// The styles and links of spans without icons.
    static func attributed(_ spans: [MarkdownSpan]) -> AttributedString {
        spans.reduce(into: AttributedString()) { result, span in
            var piece = AttributedString(span.text)
            var intent: InlinePresentationIntent = []
            if span.bold { intent.insert(.stronglyEmphasized) }
            if span.italic { intent.insert(.emphasized) }
            if span.code { intent.insert(.code) }
            if span.strikethrough { intent.insert(.strikethrough) }
            if !intent.isEmpty { piece.inlinePresentationIntent = intent }
            piece.link = span.link
            result += piece
        }
    }
}

/// How the user asked a chat reply for its Markdown source.
enum ChatReplyCopyTrigger: CaseIterable {
    case doubleClick
    /// The hover button and the context-menu item.
    case copyMarkdown
}

/// One assistant reply of a chat transcript, shared by every chat UI (ACP `AgentChatView` and app
/// chats over other providers) so replies look and copy the same everywhere:
/// - Markdown through `ChatMarkdownView` (headings, lists, tables, quotes, inline bold/italic/code,
///   fenced code with its own Copy), at `.chatTextScale(_:)`, with text selection;
/// - **double-click**, hover **Copy Markdown** and right-click **Copy Markdown** copy the exact
///   `markdown` source as plain text (`.string` only, never RTF/HTML);
/// - `status` (for example `"GENERATING · MODEL"`) shows the streaming line instead of the actions;
/// - `onRegenerate` adds **Regenerate** to the hover row and the context menu (pass it only for the
///   last reply, when the chat can regenerate);
/// - `activity` is shown above the text (ACP tool and thought disclosure).
/// An empty `markdown` shows "…" until the first text arrives.
public struct ChatAssistantReply<Activity: View>: View {
    private let markdown: String
    private let status: String?
    private let onRegenerate: (() -> Void)?
    private let pasteboard: NSPasteboard
    private let colors: ChatColors
    private let activity: Activity
    @Environment(\.chatTextScale) private var textScale
    @State private var hovered = false
    @State private var copiedSerial: Int?
    @State private var copySerial = 0

    public init(markdown: String, status: String? = nil, tokens: ThemeTokens, pasteboard: NSPasteboard = .general,
                onRegenerate: (() -> Void)? = nil, @ViewBuilder activity: () -> Activity) {
        self.init(markdown: markdown, status: status, colors: ChatColors(tokens: tokens), pasteboard: pasteboard,
                  onRegenerate: onRegenerate, activity: activity)
    }

    init(markdown: String, status: String?, colors: ChatColors, pasteboard: NSPasteboard = .general,
         onRegenerate: (() -> Void)?, @ViewBuilder activity: () -> Activity) {
        self.markdown = markdown
        self.status = status
        self.colors = colors
        self.pasteboard = pasteboard
        self.onRegenerate = onRegenerate
        self.activity = activity()
    }

    private func scaled(_ size: CGFloat) -> CGFloat { size * CGFloat(textScale) }

    /// Every copy action of the reply (double-click, hover and context-menu Copy Markdown):
    /// the exact Markdown source as plain text. Returns false when there is nothing to copy yet.
    @discardableResult
    func copy(_ trigger: ChatReplyCopyTrigger) -> Bool {
        guard !markdown.isEmpty else { return false }
        PlainPasteboard.copy(markdown, to: pasteboard)
        copySerial += 1
        let serial = copySerial
        copiedSerial = serial
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.3))
            if copiedSerial == serial { copiedSerial = nil }
        }
        return true
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            activity

            if markdown.isEmpty {
                Text("…")
                    .font(.system(size: scaled(13.5)))
                    .foregroundStyle(colors.muted)
            } else {
                ChatMarkdownView(
                    rawMarkdown: markdown,
                    ink: colors.ink,
                    muted: colors.muted,
                    accent: colors.accent,
                    elevated: colors.elevated,
                    line: colors.line,
                    scale: CGFloat(textScale)
                )
                .equatable()
            }

            if let status {
                StreamingStatusView(text: status, accent: colors.accent, ink: colors.ink, muted: colors.muted)
                    .padding(.top, 2)
            } else if copiedSerial != nil {
                ChatCopiedPill(colors: colors, scale: CGFloat(textScale))
            } else if hovered, !markdown.isEmpty {
                HStack(spacing: 6) {
                    ChatPillButton(title: "Copy Markdown", systemImage: "doc.on.doc", colors: colors,
                                   scale: CGFloat(textScale)) { copy(.copyMarkdown) }
                    if let onRegenerate {
                        ChatPillButton(title: "Regenerate", systemImage: "arrow.clockwise", colors: colors,
                                       scale: CGFloat(textScale), action: onRegenerate)
                    }
                }
            }
        }
        .padding(.leading, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture(count: 2) { copy(.doubleClick) }
        .contextMenu {
            Button("Copy Markdown") { copy(.copyMarkdown) }
            if let onRegenerate {
                Button("Regenerate", action: onRegenerate)
            }
        }
        .help("Double-click to copy raw Markdown")
    }
}

extension ChatAssistantReply where Activity == EmptyView {
    public init(markdown: String, status: String? = nil, tokens: ThemeTokens, pasteboard: NSPasteboard = .general,
                onRegenerate: (() -> Void)? = nil) {
        self.init(markdown: markdown, status: status, tokens: tokens, pasteboard: pasteboard,
                  onRegenerate: onRegenerate) { EmptyView() }
    }
}

/// The small capsule action under a chat message (Copy Markdown, Regenerate).
struct ChatPillButton: View {
    let title: String
    let systemImage: String
    let colors: ChatColors
    let scale: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 9.5 * scale))
                Text(title)
                    .font(.system(size: 10.5 * scale, weight: .medium))
            }
            .foregroundStyle(colors.muted)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(colors.elevated, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// The confirmation that replaces a message's actions for a moment after a copy.
struct ChatCopiedPill: View {
    let colors: ChatColors
    let scale: CGFloat

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark")
                .font(.system(size: 9.5 * scale, weight: .semibold))
            Text("Copied Markdown")
                .font(.system(size: 10.5 * scale, weight: .medium))
        }
        .foregroundStyle(colors.accent)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(colors.accentSurface, in: Capsule())
    }
}
