import Foundation

/// A piece of inline markdown text in one style.
public struct MarkdownSpan: Equatable, Sendable {
    public var text: String
    public var bold: Bool
    public var italic: Bool
    public var code: Bool
    public var strikethrough: Bool
    /// The target of a `[text](target)` link, see `MarkdownText.linkURL(_:)`.
    public var link: URL?
    /// An `![text](icon)` icon, drawn as high as the line. `text` is its name for VoiceOver and for
    /// copied text, and can be empty.
    public var icon: IconSource?

    public init(_ text: String, bold: Bool = false, italic: Bool = false, code: Bool = false,
                strikethrough: Bool = false, link: URL? = nil, icon: IconSource? = nil) {
        self.text = text
        self.bold = bold
        self.italic = italic
        self.code = code
        self.strikethrough = strikethrough
        self.link = link
        self.icon = icon
    }
}

/// What a click on a link does. Markdown can carry text from the web or an AI, so a
/// file link never opens the file itself, which could run a script or start an app.
public enum MarkdownLinkAction: Equatable, Sendable {
    /// A web or mail link: opened by its app.
    case open(URL)
    /// A folder (not a package such as an `.app`): opened in Finder.
    case showFolder(URL)
    /// Any other file link: the file selected in its Finder folder.
    case revealFile(URL)

    /// `isFolder` tells whether a file URL is a folder that is not a package.
    public static func of(_ url: URL, isFolder: (URL) -> Bool) -> MarkdownLinkAction {
        guard url.isFileURL else { return .open(url) }
        return isFolder(url) ? .showFolder(url) : .revealFile(url)
    }
}

public struct MarkdownListItem: Equatable, Sendable {
    public enum Marker: Equatable, Sendable {
        case bullet
        case number(Int)
    }

    /// 0 for a top item, 1 for an item under it, and so on.
    public var depth: Int
    public var marker: Marker
    public var spans: [MarkdownSpan]

    public init(depth: Int = 0, marker: Marker, spans: [MarkdownSpan]) {
        self.depth = depth
        self.marker = marker
        self.spans = spans
    }
}

public struct MarkdownTable: Equatable, Sendable {
    public enum Alignment: Equatable, Sendable { case left, center, right }

    /// One entry per column.
    public var alignments: [Alignment]
    /// The header cells; every cell empty means a table without a shown header.
    public var header: [[MarkdownSpan]]
    /// Every row has exactly one cell per column.
    public var rows: [[[MarkdownSpan]]]

    public init(alignments: [Alignment], header: [[MarkdownSpan]], rows: [[[MarkdownSpan]]]) {
        self.alignments = alignments
        self.header = header
        self.rows = rows
    }

    public var hasHeader: Bool {
        header.contains { cell in cell.contains { !$0.text.isEmpty || $0.icon != nil } }
    }
}

public enum MarkdownBlock: Equatable, Sendable {
    case heading(level: Int, spans: [MarkdownSpan])
    /// The line breaks inside a paragraph stay: command output is line based.
    case paragraph([MarkdownSpan])
    case list([MarkdownListItem])
    case code(language: String, text: String)
    case quote([MarkdownSpan])
    case table(MarkdownTable)
    case rule
}

/// Which markdown a text gets beyond the common part.
public struct MarkdownOptions: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// A line of `=` or `-` under a paragraph makes it a heading.
    public static let setextHeadings = MarkdownOptions(rawValue: 1 << 0)
    /// `~~text~~`.
    public static let strikethrough = MarkdownOptions(rawValue: 1 << 1)
    /// `https://…`, `www.…` and `<https://…>` in the text are links.
    public static let bareLinks = MarkdownOptions(rawValue: 1 << 2)
    /// A link with a target that `linkURL(_:)` refuses shows its text only, not the markdown source.
    public static let namesOfRefusedLinks = MarkdownOptions(rawValue: 1 << 3)
    /// `&amp;`, `&lt;`, `&gt;`, `&quot;`, `&apos;`, `&#39;` and `&nbsp;`.
    public static let entities = MarkdownOptions(rawValue: 1 << 4)

    /// Output of a program: what is not clearly markdown stays as the program wrote it.
    public static let output: MarkdownOptions = [.setextHeadings]
    /// A reply of an AI. No setext headings: while a reply streams in, the first `-` of a list would
    /// turn the paragraph above into a heading for a moment.
    public static let chat: MarkdownOptions = [.strikethrough, .bareLinks, .namesOfRefusedLinks, .entities]
}

/// A small markdown reader for output panels and chats: ATX and setext headings, paragraphs, bullet and
/// numbered lists (nested by indent), fenced code blocks, block quotes, rules, GitHub tables, and inline
/// bold, italic, bold italic, code, links, icons and backslash escapes. Everything else stays literal text.
public enum MarkdownText {
    public static func parse(_ text: String, options: MarkdownOptions = .output) -> [MarkdownBlock] {
        func inline(_ text: String) -> [MarkdownSpan] { Self.inline(text, options: options) }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var items: [MarkdownListItem] = []
        var quote: [String] = []

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.paragraph(inline(paragraph.joined(separator: "\n"))))
            paragraph = []
        }
        func flushList() {
            guard !items.isEmpty else { return }
            blocks.append(.list(items))
            items = []
        }
        func flushQuote() {
            guard !quote.isEmpty else { return }
            blocks.append(.quote(inline(quote.joined(separator: "\n"))))
            quote = []
        }
        func flushAll() {
            flushParagraph()
            flushList()
            flushQuote()
        }

        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                flushAll()
                i += 1
                continue
            }
            if let fence = fence(trimmed) {
                flushAll()
                var body: [String] = []
                let indent = leadingSpaces(line)
                i += 1
                while i < lines.count {
                    let candidate = lines[i].trimmingCharacters(in: .whitespaces)
                    if candidate.hasPrefix(String(repeating: fence.char, count: fence.count)),
                       candidate.allSatisfy({ $0 == fence.char }) { i += 1; break }
                    body.append(String(lines[i].dropFirst(min(indent, leadingSpaces(lines[i])))))
                    i += 1
                }
                blocks.append(.code(language: fence.info, text: body.joined(separator: "\n")))
                continue
            }
            if let heading = atxHeading(trimmed) {
                flushAll()
                blocks.append(.heading(level: heading.level, spans: inline(heading.text)))
                i += 1
                continue
            }
            // A setext underline turns the paragraph above into a heading.
            if options.contains(.setextHeadings), !paragraph.isEmpty, quote.isEmpty, items.isEmpty,
               let level = setextLevel(trimmed) {
                let title = paragraph.joined(separator: "\n")
                paragraph = []
                blocks.append(.heading(level: level, spans: inline(title)))
                i += 1
                continue
            }
            if isRule(trimmed) {
                flushAll()
                blocks.append(.rule)
                i += 1
                continue
            }
            if i + 1 < lines.count, trimmed.contains("|"),
               let alignments = delimiterRow(lines[i + 1]),
               splitRow(trimmed).count == alignments.count {
                flushAll()
                let columns = alignments.count
                let header = splitRow(trimmed).map(inline)
                var rows: [[[MarkdownSpan]]] = []
                i += 2
                while i < lines.count {
                    let row = lines[i].trimmingCharacters(in: .whitespaces)
                    guard !row.isEmpty, row.contains("|") else { break }
                    var cells = splitRow(row).map(inline)
                    if cells.count > columns { cells = Array(cells.prefix(columns)) }
                    while cells.count < columns { cells.append([]) }
                    rows.append(cells)
                    i += 1
                }
                blocks.append(.table(MarkdownTable(alignments: alignments, header: header, rows: rows)))
                continue
            }
            if trimmed.hasPrefix(">") {
                flushParagraph()
                flushList()
                var body = trimmed.dropFirst()
                if body.first == " " { body = body.dropFirst() }
                quote.append(String(body))
                i += 1
                continue
            }
            if let item = listItem(line, inline: inline) {
                flushParagraph()
                flushQuote()
                items.append(item)
                i += 1
                continue
            }
            if !items.isEmpty, leadingSpaces(line) >= 2 {
                // An indented line under a list item continues it.
                let last = items.count - 1
                items[last].spans += [MarkdownSpan("\n")] + inline(trimmed)
                i += 1
                continue
            }
            if !quote.isEmpty {
                quote.append(trimmed)
                i += 1
                continue
            }
            flushList()
            paragraph.append(trimmed)
            i += 1
        }
        flushAll()
        return blocks
    }

    // MARK: Blocks

    private static func leadingSpaces(_ line: String) -> Int {
        var count = 0
        for char in line {
            if char == " " { count += 1 } else if char == "\t" { count += 4 } else { break }
        }
        return count
    }

    private static func fence(_ trimmed: String) -> (char: Character, count: Int, info: String)? {
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        let count = trimmed.prefix { $0 == first }.count
        guard count >= 3 else { return nil }
        let info = trimmed.dropFirst(count).trimmingCharacters(in: .whitespaces)
        if first == "`", info.contains("`") { return nil }
        return (first, count, info)
    }

    private static func atxHeading(_ trimmed: String) -> (level: Int, text: String)? {
        let level = trimmed.prefix { $0 == "#" }.count
        guard (1...6).contains(level) else { return nil }
        let rest = trimmed.dropFirst(level)
        guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        // A closing run of # after a space is not part of the title.
        let closing = text.reversed().prefix { $0 == "#" }.count
        if closing > 0 {
            let head = text.dropLast(closing)
            if head.isEmpty || head.last == " " { text = head.trimmingCharacters(in: .whitespaces) }
        }
        return (level, text)
    }

    private static func setextLevel(_ trimmed: String) -> Int? {
        if !trimmed.isEmpty, trimmed.allSatisfy({ $0 == "=" }) { return 1 }
        if !trimmed.isEmpty, trimmed.allSatisfy({ $0 == "-" }) { return 2 }
        return nil
    }

    private static func isRule(_ trimmed: String) -> Bool {
        let chars = trimmed.filter { $0 != " " && $0 != "\t" }
        guard let first = chars.first, "-*_".contains(first), chars.count >= 3 else { return false }
        return chars.allSatisfy { $0 == first }
    }

    private static func listItem(_ line: String, inline: (String) -> [MarkdownSpan]) -> MarkdownListItem? {
        let depth = leadingSpaces(line) / 2
        let trimmed = line.drop { $0 == " " || $0 == "\t" }
        if let first = trimmed.first, "-*+".contains(first) {
            let rest = trimmed.dropFirst()
            guard rest.first == " " || rest.first == "\t" else { return nil }
            return MarkdownListItem(depth: depth, marker: .bullet,
                                    spans: inline(rest.trimmingCharacters(in: .whitespaces)))
        }
        let digits = trimmed.prefix { $0.isASCII && $0.isNumber }
        guard (1...9).contains(digits.count), let number = Int(digits) else { return nil }
        let rest = trimmed.dropFirst(digits.count)
        guard let mark = rest.first, mark == "." || mark == ")" else { return nil }
        let body = rest.dropFirst()
        guard body.first == " " || body.first == "\t" else { return nil }
        return MarkdownListItem(depth: depth, marker: .number(number),
                                spans: inline(body.trimmingCharacters(in: .whitespaces)))
    }

    /// The cells of a table row: the outer pipes are dropped, `\|` is a pipe inside a cell.
    private static func splitRow(_ trimmed: String) -> [String] {
        var row = Substring(trimmed)
        if row.hasPrefix("|") { row = row.dropFirst() }
        if row.hasSuffix("|"), !row.hasSuffix("\\|") { row = row.dropLast() }
        var cells: [String] = []
        var cell = ""
        var escaped = false
        for char in row {
            if escaped {
                cell.append(char == "|" ? "|" : "\\\(char)")
                escaped = false
            } else if char == "\\" {
                escaped = true
            } else if char == "|" {
                cells.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
            } else {
                cell.append(char)
            }
        }
        if escaped { cell.append("\\") }
        cells.append(cell.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private static func delimiterRow(_ line: String) -> [MarkdownTable.Alignment]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-") else { return nil }
        var alignments: [MarkdownTable.Alignment] = []
        for cell in splitRow(trimmed) {
            guard !cell.isEmpty else { return nil }
            let left = cell.hasPrefix(":")
            let right = cell.hasSuffix(":")
            let dashes = cell.dropFirst(left ? 1 : 0).dropLast(right && cell.count > 1 ? 1 : 0)
            guard !dashes.isEmpty, dashes.allSatisfy({ $0 == "-" }) else { return nil }
            alignments.append(left && right ? .center : right ? .right : .left)
        }
        return alignments
    }

    // MARK: Inline

    /// Inline markdown: `code`, **bold**, *italic*, ***both***, the same with underscores (not inside a
    /// word), `[text](target)` links, `![text](icon)` icons and backslash escapes. Emphasis follows the CommonMark delimiter-run
    /// rules, so runs that close together (`**bold *italic***`) or open together (`***both** italic*`) are
    /// split between the nested pairs. A delimiter without its pair, and a link with a target that
    /// `linkURL(_:)` refuses, stay literal.
    ///
    /// An icon is an `IconSource` with a prefix (`app:`, `file:`, `base64:`) or an SF Symbol name; a path
    /// with spaces is written as `<file:/…>`. Pictures from web addresses are never loaded.
    public static func inline(_ text: String, options: MarkdownOptions = .output) -> [MarkdownSpan] {
        var tokens = tokenize(Array(text), options: options)
        let matches = matchEmphasis(&tokens)

        // How many bold and italic pairs cover each token: +1 after the opener, −1 at the closer.
        var boldDepth = [Int](repeating: 0, count: tokens.count + 1)
        var italicDepth = [Int](repeating: 0, count: tokens.count + 1)
        for match in matches {
            if match.strong {
                boldDepth[match.opener + 1] += 1
                boldDepth[match.closer] -= 1
            } else {
                italicDepth[match.opener + 1] += 1
                italicDepth[match.closer] -= 1
            }
        }
        var spans: [MarkdownSpan] = []
        var bold = 0
        var italic = 0
        for (index, token) in tokens.enumerated() {
            bold += boldDepth[index]
            italic += italicDepth[index]
            switch token.kind {
            case .text(let text):
                append(text, bold: bold > 0, italic: italic > 0, code: false, to: &spans)
            case .code(let text):
                append(text, bold: bold > 0, italic: italic > 0, code: true, to: &spans)
            case .link(let text, let url):
                for span in inline(text, options: options.subtracting(.bareLinks)) {
                    append(span.text, bold: bold > 0 || span.bold, italic: italic > 0 || span.italic, code: span.code,
                           strikethrough: span.strikethrough, link: url, to: &spans)
                }
            case .strikethrough(let text):
                for var span in inline(text, options: options) {
                    span.bold = span.bold || bold > 0
                    span.italic = span.italic || italic > 0
                    span.strikethrough = true
                    spans.append(span)
                }
            case .icon(let name, let icon):
                spans.append(MarkdownSpan(name, icon: icon))
            case .delimiter(let char):
                // The part of the run that no pair used stays literal.
                append(String(repeating: String(char), count: token.remaining), bold: bold > 0, italic: italic > 0,
                       code: false, to: &spans)
            }
        }
        return spans
    }

    /// The body of a code block fenced as `links`: monospaced text in which only `[text](target)` links
    /// are markdown (`\\` and `\]` escape in the text), so a tree drawn with `├──` lines stays aligned
    /// and its names stay clickable. Everything else, `*` and `_` included, is literal.
    public static func codeLinks(_ text: String) -> [MarkdownSpan] {
        let chars = Array(text)
        var spans: [MarkdownSpan] = []
        var literal = ""
        var i = 0
        while i < chars.count {
            if chars[i] == "[", let found = link(in: chars, at: i) {
                append(literal, bold: false, italic: false, code: true, to: &spans)
                literal = ""
                let name = found.text.replacingOccurrences(of: #"\\(.)"#, with: "$1", options: .regularExpression)
                append(name, bold: false, italic: false, code: true, link: found.url, to: &spans)
                i = found.end
            } else {
                literal.append(chars[i])
                i += 1
            }
        }
        append(literal, bold: false, italic: false, code: true, to: &spans)
        return spans
    }

    private static func append(_ text: String, bold: Bool, italic: Bool, code: Bool,
                               strikethrough: Bool = false, link: URL? = nil, to spans: inout [MarkdownSpan]) {
        guard !text.isEmpty else { return }
        if let last = spans.last, last.bold == bold, last.italic == italic, last.code == code,
           last.strikethrough == strikethrough, last.link == link, last.icon == nil {
            spans[spans.count - 1].text += text
        } else {
            spans.append(MarkdownSpan(text, bold: bold, italic: italic, code: code, strikethrough: strikethrough, link: link))
        }
    }

    /// The URL of a link target: `http`, `https` and `mailto` URLs, `file` URLs, and absolute paths
    /// (`/…` or `~/…`) as file URLs. A target with spaces is written as `<…>`. Anything else is `nil`.
    public static func linkURL(_ target: String) -> URL? {
        guard !target.isEmpty, !target.contains(where: \.isNewline) else { return nil }
        if target.hasPrefix("/") { return URL(fileURLWithPath: target) }
        if target == "~" || target.hasPrefix("~/") {
            return URL(fileURLWithPath: NSString(string: target).expandingTildeInPath)
        }
        guard let url = URL(string: target), let scheme = url.scheme?.lowercased() else { return nil }
        switch scheme {
        case "http", "https": return url.host?.isEmpty == false ? url : nil
        case "mailto": return url
        case "file": return url.path.hasPrefix("/") ? URL(fileURLWithPath: url.path) : nil
        default: return nil
        }
    }

    /// A `[text](target)` link at `start` (the `[`): the text, the URL and the index after the `)`.
    private static func link(in chars: [Character], at start: Int) -> (text: String, url: URL, end: Int)? {
        guard let found = bracketed(in: chars, at: start), !found.text.isEmpty, let url = linkURL(found.target) else { return nil }
        return (found.text, url, found.end)
    }

    /// The icon of an `![text](target)` target. A bare glyph is not one: it can stand in the text itself.
    private static func icon(_ target: String) -> IconSource? {
        IconSource.prefixed(target) ?? IconSource.symbolName(target)
    }

    /// `[text](target)` at `start`: the raw text, the target and the index after the `)`.
    /// The text has no unescaped `]`; the target is `<…>` or has no spaces and balanced parentheses.
    private static func bracketed(in chars: [Character], at start: Int) -> (text: String, target: String, end: Int)? {
        var i = start + 1
        while i < chars.count, chars[i] != "]" {
            if chars[i] == "\\" { i += 1 }
            i += 1
        }
        guard i < chars.count, i + 1 < chars.count, chars[i + 1] == "(" else { return nil }
        let text = String(chars[(start + 1)..<i])
        var j = i + 2
        let target: String
        if j < chars.count, chars[j] == "<" {
            guard let close = chars[(j + 1)...].firstIndex(where: { $0 == ">" || $0 == "<" || $0.isNewline }),
                  chars[close] == ">", close + 1 < chars.count, chars[close + 1] == ")" else { return nil }
            target = String(chars[(j + 1)..<close])
            j = close + 2
        } else {
            var depth = 0
            let begin = j
            while j < chars.count {
                let char = chars[j]
                if char.isWhitespace { return nil }
                if char == "(" { depth += 1 }
                if char == ")" {
                    if depth == 0 { break }
                    depth -= 1
                }
                j += 1
            }
            guard j < chars.count else { return nil }
            target = String(chars[begin..<j])
            j += 1
        }
        return (text, target, j)
    }

    private struct InlineToken {
        enum Kind {
            case text(String)
            case code(String)
            case link(String, URL)
            case strikethrough(String)
            case icon(String, IconSource)
            case delimiter(Character)
        }

        var kind: Kind
        /// For a delimiter run: its length, whether it can open and close, and how much is used.
        var count = 0
        var canOpen = false
        var canClose = false
        var used = 0

        var remaining: Int { count - used }
    }

    private struct EmphasisMatch {
        var opener: Int
        var closer: Int
        var strong: Bool
    }

    private static func tokenize(_ chars: [Character], options: MarkdownOptions) -> [InlineToken] {
        var tokens: [InlineToken] = []
        var literal = ""
        func flush() {
            guard !literal.isEmpty else { return }
            tokens.append(InlineToken(kind: .text(literal)))
            literal = ""
        }
        var i = 0
        while i < chars.count {
            let char = chars[i]
            if char == "\\", i + 1 < chars.count, chars[i + 1].isASCII, chars[i + 1].isPunctuation || chars[i + 1].isSymbol {
                literal.append(chars[i + 1])
                i += 2
                continue
            }
            if char == "`" {
                let count = run(of: "`", in: chars, at: i)
                if let close = closingTicks(count, in: chars, from: i + count) {
                    flush()
                    var body = String(chars[(i + count)..<close])
                    if body.count >= 2, body.first == " ", body.last == " ", body.contains(where: { $0 != " " }) {
                        body = String(body.dropFirst().dropLast())
                    }
                    tokens.append(InlineToken(kind: .code(body)))
                    i = close + count
                } else {
                    literal += String(repeating: "`", count: count)
                    i += count
                }
                continue
            }
            if char == "[", let link = link(in: chars, at: i) {
                flush()
                tokens.append(InlineToken(kind: .link(link.text, link.url)))
                i = link.end
                continue
            }
            if char == "!", i + 1 < chars.count, chars[i + 1] == "[", let found = bracketed(in: chars, at: i + 1),
               let icon = icon(found.target) {
                flush()
                tokens.append(InlineToken(kind: .icon(unescaped(found.text), icon)))
                i = found.end
                continue
            }
            if char == "[", options.contains(.namesOfRefusedLinks), let found = bracketed(in: chars, at: i), !found.text.isEmpty {
                literal += unescaped(found.text)
                i = found.end
                continue
            }
            if options.contains(.bareLinks), let found = bareLink(in: chars, at: i) {
                flush()
                // The address is shown as it is: `_` and `*` in it are not markdown.
                tokens.append(InlineToken(kind: .link(escaped(found.text), found.url)))
                i = found.end
                continue
            }
            if options.contains(.strikethrough), char == "~", let found = strikethrough(in: chars, at: i) {
                flush()
                tokens.append(InlineToken(kind: .strikethrough(found.text)))
                i = found.end
                continue
            }
            if options.contains(.entities), char == "&", let found = entity(in: chars, at: i) {
                literal += found.text
                i = found.end
                continue
            }
            if char == "*" || char == "_" {
                let count = run(of: char, in: chars, at: i)
                let before: Character? = i > 0 ? chars[i - 1] : nil
                let after: Character? = i + count < chars.count ? chars[i + count] : nil
                // Flanking as in CommonMark; the start and the end of the text count as white space.
                let beforeSpace = before.map(\.isWhitespace) ?? true
                let afterSpace = after.map(\.isWhitespace) ?? true
                let beforePunct = before.map(isPunctuation) ?? false
                let afterPunct = after.map(isPunctuation) ?? false
                let left = !afterSpace && (!afterPunct || beforeSpace || beforePunct)
                let right = !beforeSpace && (!beforePunct || afterSpace || afterPunct)
                flush()
                var token = InlineToken(kind: .delimiter(char), count: count)
                if char == "*" {
                    token.canOpen = left
                    token.canClose = right
                } else {
                    token.canOpen = left && (!right || beforePunct)
                    token.canClose = right && (!left || afterPunct)
                }
                tokens.append(token)
                i += count
                continue
            }
            literal.append(char)
            i += 1
        }
        flush()
        return tokens
    }

    private static func unescaped(_ text: String) -> String {
        text.replacingOccurrences(of: #"\\(.)"#, with: "$1", options: .regularExpression)
    }

    private static func escaped(_ text: String) -> String {
        text.reduce(into: "") { result, char in
            if "\\`*_[]~&!".contains(char) { result.append("\\") }
            result.append(char)
        }
    }

    private static func starts(_ chars: [Character], at index: Int, with text: String) -> Bool {
        var i = index
        for char in text {
            guard i < chars.count, chars[i] == char else { return false }
            i += 1
        }
        return true
    }

    /// `https://…`, `http://…` or `www.…` at the start of a word, or the first two in `<…>`.
    private static func bareLink(in chars: [Character], at start: Int) -> (text: String, url: URL, end: Int)? {
        let inBrackets = chars[start] == "<"
        let begin = inBrackets ? start + 1 : start
        guard begin < chars.count, "hw".contains(chars[begin]) else { return nil }
        if !inBrackets, start > 0, chars[start - 1].isLetter || chars[start - 1].isNumber { return nil }
        let isWeb = starts(chars, at: begin, with: "https://") || starts(chars, at: begin, with: "http://")
        guard isWeb || (!inBrackets && starts(chars, at: begin, with: "www.")) else { return nil }
        var end = begin
        while end < chars.count, !chars[end].isWhitespace, !"<>\"`".contains(chars[end]) { end += 1 }
        if inBrackets {
            guard end < chars.count, chars[end] == ">" else { return nil }
        } else {
            // Punctuation at the end belongs to the sentence, a `)` only when nothing in the address opens it.
            while end > begin {
                let last = chars[end - 1]
                let body = chars[begin..<end]
                if ".,;:!?'*_~".contains(last) || (last == ")" && body.count { $0 == ")" } > body.count { $0 == "(" }) {
                    end -= 1
                } else { break }
            }
        }
        let text = String(chars[begin..<end])
        guard let url = linkURL(isWeb ? text : "http://" + text), url.host?.contains(".") == true || isWeb else { return nil }
        return (text, url, inBrackets ? end + 1 : end)
    }

    private static func strikethrough(in chars: [Character], at start: Int) -> (text: String, end: Int)? {
        guard run(of: "~", in: chars, at: start) == 2, start + 2 < chars.count, !chars[start + 2].isWhitespace else { return nil }
        var i = start + 3
        while i + 1 < chars.count {
            if chars[i] == "~", chars[i + 1] == "~", !chars[i - 1].isWhitespace {
                return (String(chars[(start + 2)..<i]), i + 2)
            }
            i += 1
        }
        return nil
    }

    private static let entityTexts = ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&apos;": "'", "&#39;": "'",
                                      "&nbsp;": "\u{A0}"]

    private static func entity(in chars: [Character], at start: Int) -> (text: String, end: Int)? {
        guard let close = chars[start...].prefix(6).firstIndex(of: ";"),
              let text = entityTexts[String(chars[start...close])] else { return nil }
        return (text, close + 1)
    }

    private static func isPunctuation(_ char: Character) -> Bool { char.isPunctuation || char.isSymbol }

    /// Pairs the delimiter runs: each closer, from the left, takes the nearest opener of its character;
    /// both give 2 characters (bold) when both have 2 left, else 1 (italic), and the closer goes on
    /// while it has characters left. The runs between a pair can no longer pair with anything outside.
    private static func matchEmphasis(_ tokens: inout [InlineToken]) -> [EmphasisMatch] {
        var stack = tokens.indices.filter { if case .delimiter = tokens[$0].kind { return true } else { return false } }
        var matches: [EmphasisMatch] = []
        var k = 0
        while k < stack.count {
            let closer = stack[k]
            guard tokens[closer].canClose, tokens[closer].remaining > 0,
                  case .delimiter(let char) = tokens[closer].kind else { k += 1; continue }
            var found: Int?
            var m = k - 1
            while m >= 0 {
                let opener = stack[m]
                if case .delimiter(let other) = tokens[opener].kind, other == char, tokens[opener].canOpen,
                   tokens[opener].remaining > 0, !breaksRuleOfThree(tokens[opener], tokens[closer]) {
                    found = m
                    break
                }
                m -= 1
            }
            guard let m = found else {
                // A run that only closes and found no opener will never be used.
                if !tokens[closer].canOpen { stack.remove(at: k) } else { k += 1 }
                continue
            }
            let opener = stack[m]
            let use = tokens[opener].remaining >= 2 && tokens[closer].remaining >= 2 ? 2 : 1
            tokens[opener].used += use
            tokens[closer].used += use
            matches.append(EmphasisMatch(opener: opener, closer: closer, strong: use == 2))
            stack.removeSubrange((m + 1)..<k)
            k = m + 1
            if tokens[opener].remaining == 0 {
                stack.remove(at: m)
                k -= 1
            }
            if tokens[closer].remaining == 0 { stack.remove(at: k) }
        }
        return matches
    }

    /// CommonMark: a run that can both open and close does not pair with one whose lengths add up to a
    /// multiple of 3, unless both lengths are multiples of 3 (so `*a**b*` stays one italic).
    private static func breaksRuleOfThree(_ opener: InlineToken, _ closer: InlineToken) -> Bool {
        guard opener.canClose || closer.canOpen else { return false }
        return (opener.count + closer.count) % 3 == 0 && !(opener.count % 3 == 0 && closer.count % 3 == 0)
    }

    private static func run(of char: Character, in chars: [Character], at index: Int) -> Int {
        var j = index
        while j < chars.count, chars[j] == char { j += 1 }
        return j - index
    }

    private static func closingTicks(_ count: Int, in chars: [Character], from start: Int) -> Int? {
        var j = start
        while j < chars.count {
            if chars[j] == "`" {
                let length = run(of: "`", in: chars, at: j)
                if length == count { return j }
                j += length
            } else {
                j += 1
            }
        }
        return nil
    }
}
