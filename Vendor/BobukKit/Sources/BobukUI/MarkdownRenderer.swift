import AppKit
import BobukCore

/// Markdown as an attributed string for a text view: headings, lists, quotes, code, links, icons, and
/// tables as aligned columns. The app gives the sizes and colours.
///
/// Icons load in the background: call `loadIcons()` on the text storage after it got the text.
/// For copied text use `textWithIconNames(in:)`, as an icon is one attachment character.
public struct MarkdownRenderer {
    public var bodySize: CGFloat
    /// The size of code blocks.
    public var monoSize: CGFloat
    /// The size of a heading of level 1…6.
    public var headingSize: (Int) -> CGFloat
    public var ink: NSColor
    public var muted: NSColor
    public var codeBackground: NSColor

    /// The space between two table columns.
    private static let columnGap: CGFloat = 18

    /// Without `headingSize`: 7, 4, 2 and 1 points over the body, and the body size from level 5.
    public init(bodySize: CGFloat = 13, monoSize: CGFloat? = nil, ink: NSColor = .labelColor,
                muted: NSColor = .secondaryLabelColor, codeBackground: NSColor? = nil,
                headingSize: ((Int) -> CGFloat)? = nil) {
        self.bodySize = bodySize
        self.monoSize = monoSize ?? max(10, bodySize - 1)
        self.ink = ink
        self.muted = muted
        self.codeBackground = codeBackground ?? ink.withAlphaComponent(0.08)
        self.headingSize = headingSize ?? { level in bodySize + [7, 4, 2, 1, 0, 0][min(max(level, 1), 6) - 1] }
    }

    public func render(_ text: String, options: MarkdownOptions = .output) -> NSAttributedString {
        render(MarkdownText.parse(text, options: options))
    }

    public func render(_ blocks: [MarkdownBlock]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, block) in blocks.enumerated() {
            let isLast = index == blocks.count - 1
            let piece = NSMutableAttributedString()
            switch block {
            case .heading(let level, let content):
                let size = headingSize(level)
                piece.append(spans(content, size: size, weight: .bold))
                piece.addAttribute(.paragraphStyle, value: paragraph(spacing: 6, before: index == 0 ? 0 : 6),
                                   range: NSRange(location: 0, length: piece.length))
            case .paragraph(let content):
                piece.append(spans(content, size: bodySize))
                piece.addAttribute(.paragraphStyle, value: paragraph(spacing: 8), range: NSRange(location: 0, length: piece.length))
            case .quote(let content):
                piece.append(spans(content, size: bodySize, color: muted))
                let style = paragraph(spacing: 8)
                style.firstLineHeadIndent = 14
                style.headIndent = 14
                piece.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: piece.length))
            case .list(let items):
                for (itemIndex, item) in items.enumerated() {
                    let marker: String
                    switch item.marker {
                    case .bullet: marker = item.depth % 2 == 0 ? "•" : "◦"
                    case .number(let n): marker = "\(n)."
                    }
                    let indent = CGFloat(item.depth) * 18
                    let line = NSMutableAttributedString(string: "\t\(marker)\t",
                                                         attributes: [.font: NSFont.systemFont(ofSize: bodySize), .foregroundColor: muted])
                    line.append(spans(item.spans, size: bodySize))
                    if itemIndex < items.count - 1 { line.append(NSAttributedString(string: "\n")) }
                    let style = paragraph(spacing: itemIndex == items.count - 1 ? 8 : 2)
                    style.tabStops = [NSTextTab(textAlignment: .right, location: indent + 14),
                                      NSTextTab(textAlignment: .left, location: indent + 22)]
                    style.headIndent = indent + 22
                    line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
                    piece.append(line)
                }
            case .code(let language, let code):
                if language == "links" {
                    // Spans in code style carry the code font and background, links included.
                    piece.append(spans(MarkdownText.codeLinks(code), size: bodySize))
                } else {
                    piece.append(NSAttributedString(string: code, attributes: [.font: NSFont.monospacedSystemFont(ofSize: monoSize, weight: .regular), .foregroundColor: ink,
                                                                                .backgroundColor: codeBackground]))
                }
                piece.addAttribute(.paragraphStyle, value: paragraph(spacing: 8), range: NSRange(location: 0, length: piece.length))
            case .table(let table):
                piece.append(tableText(table))
            case .rule:
                piece.append(NSAttributedString(string: String(repeating: "─", count: 40),
                                                attributes: [.font: NSFont.systemFont(ofSize: max(9, bodySize - 4)), .foregroundColor: muted,
                                                             .paragraphStyle: paragraph(spacing: 8)]))
            }
            if !isLast { piece.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: bodySize)])) }
            result.append(piece)
        }
        return result
    }

    private func paragraph(spacing: CGFloat, before: CGFloat = 0) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = spacing
        style.paragraphSpacingBefore = before
        return style
    }

    /// Inline text in one size, by default `bodySize`.
    public func spans(_ spans: [MarkdownSpan], size: CGFloat? = nil, weight: NSFont.Weight = .regular,
                      color: NSColor? = nil) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let size = size ?? bodySize
        for span in spans {
            var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: color ?? ink]
            if span.code {
                let base = NSFont.monospacedSystemFont(ofSize: max(10, size - 1), weight: span.bold ? .bold : weight)
                attributes[.font] = span.italic ? NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask) : base
                attributes[.backgroundColor] = codeBackground
            } else {
                var font = NSFont.systemFont(ofSize: size, weight: span.bold ? .bold : weight)
                if span.italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
                attributes[.font] = font
            }
            if span.strikethrough { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let icon = span.icon {
                result.append(iconText(icon, name: span.text, size: size, attributes: attributes))
                continue
            }
            if let link = span.link {
                attributes[.link] = link
                // Every link is underlined. A web or mail link has the link colour; a file link keeps the
                // colour of the text around it with a faint underline, so a list of files stays readable.
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                if link.isFileURL {
                    attributes[.underlineColor] = muted.withAlphaComponent(0.6)
                } else {
                    attributes[.foregroundColor] = NSColor.linkColor
                }
                attributes[.toolTip] = link.isFileURL ? link.path : link.absoluteString
            }
            result.append(NSAttributedString(string: span.text, attributes: attributes))
        }
        return result
    }

    /// A table as aligned columns: one line per row, the cells separated by tabs, and tab stops at the
    /// measured column widths (right and centre aligned columns get right and centre tab stops).
    private func tableText(_ table: MarkdownTable) -> NSAttributedString {
        var rows: [[NSAttributedString]] = []
        if table.hasHeader { rows.append(table.header.map { spans($0, size: bodySize, weight: .semibold) }) }
        rows += table.rows.map { $0.map { spans($0, size: bodySize) } }
        let columns = table.alignments.count
        var widths = [CGFloat](repeating: 0, count: columns)
        for row in rows {
            for (column, cell) in row.enumerated() where column < columns {
                widths[column] = max(widths[column], ceil(cell.size().width))
            }
        }
        var tabs: [NSTextTab] = []
        // A tab stop at 0 would be skipped: the columns start a little to the right.
        var x: CGFloat = 4
        for column in 0..<columns {
            let width = widths[column]
            switch table.alignments[column] {
            case .left: tabs.append(NSTextTab(textAlignment: .left, location: x))
            case .right: tabs.append(NSTextTab(textAlignment: .right, location: x + width))
            case .center: tabs.append(NSTextTab(textAlignment: .center, location: x + width / 2))
            }
            x += width + Self.columnGap
        }
        let result = NSMutableAttributedString()
        for (index, row) in rows.enumerated() {
            let line = NSMutableAttributedString()
            for cell in row {
                // A tab before every cell moves it to its column's tab stop.
                line.append(NSAttributedString(string: "\t", attributes: [.font: NSFont.systemFont(ofSize: bodySize)]))
                line.append(cell)
            }
            if index < rows.count - 1 { line.append(NSAttributedString(string: "\n")) }
            let style = paragraph(spacing: index == rows.count - 1 ? 8 : 3)
            style.tabStops = tabs
            style.defaultTabInterval = 0
            style.lineBreakMode = .byClipping
            line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
            result.append(line)
        }
        return result
    }

    private func iconText(_ icon: IconSource, name: String, size: CGFloat,
                          attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        if case .symbol(let symbol) = icon, NSImage(systemSymbolName: symbol, accessibilityDescription: nil) == nil {
            // Not an icon after all, such as `![logo](logo.png)`: the text as it was written.
            return NSAttributedString(string: "![\(name)](\(symbol))", attributes: attributes)
        }
        let text = NSMutableAttributedString(attachment: IconAttachment(icon, name: name, textSize: size, color: ink))
        text.addAttributes(attributes, range: NSRange(location: 0, length: text.length))
        return text
    }
}
