import Foundation

// The output styles of the result panel as a neutral model: the Ting target only draws it.
// `console` text becomes styled runs (ANSI colour and style codes); `markdown` text becomes blocks.

// MARK: - Console (ANSI)

/// A terminal colour from an ANSI SGR code. The Ting target maps it to the Theme colours.
public enum ConsoleColor: Equatable, Sendable {
    /// One of the 16 basic colours: 0–7 normal (black, red, green, yellow, blue, magenta, cyan, white), 8–15 bright.
    case basic(Int)
    /// A colour of the 256-colour palette above the basic 16: 16–231 the 6×6×6 cube, 232–255 the grey ramp.
    case palette(Int)
    case rgb(UInt8, UInt8, UInt8)
}

public struct ConsoleStyle: Equatable, Sendable {
    public var foreground: ConsoleColor?
    public var background: ConsoleColor?
    public var bold = false
    public var dim = false
    public var italic = false
    public var underline = false
    public var inverse = false
    public var strikethrough = false

    public init(foreground: ConsoleColor? = nil, background: ConsoleColor? = nil, bold: Bool = false, dim: Bool = false,
                italic: Bool = false, underline: Bool = false, inverse: Bool = false, strikethrough: Bool = false) {
        self.foreground = foreground
        self.background = background
        self.bold = bold
        self.dim = dim
        self.italic = italic
        self.underline = underline
        self.inverse = inverse
        self.strikethrough = strikethrough
    }

    public static let plain = ConsoleStyle()
}

/// A piece of console text in one style.
public struct ConsoleRun: Equatable, Sendable {
    public var text: String
    public var style: ConsoleStyle

    public init(_ text: String, _ style: ConsoleStyle = .plain) {
        self.text = text
        self.style = style
    }
}

public enum ConsoleText {
    private static let escape: Unicode.Scalar = "\u{1B}"
    private static let bell: Unicode.Scalar = "\u{07}"
    /// `ESC ]` (OSC), `ESC P` (DCS), `ESC X` (SOS), `ESC ^` (PM), `ESC _` (APC): each starts a control string.
    private static let escStringIntroducers: Set<UInt32> = [0x5D, 0x50, 0x58, 0x5E, 0x5F]
    /// The one-character C1 forms of the same: DCS, SOS, OSC, PM, APC.
    private static let c1StringIntroducers: Set<UInt32> = [0x90, 0x98, 0x9D, 0x9E, 0x9F]
    /// ST, the C1 string terminator (the one-character form of `ESC \`).
    private static let stringTerminator: UInt32 = 0x9C

    /// The text without any escape or control code (only line breaks and tabs stay):
    /// what Enter, ⌘C and the clipboard target get.
    public static func plain(_ text: String) -> String {
        parse(text).map(\.text).joined()
    }

    /// Splits `text` into styled runs. SGR codes (`ESC[…m`) set the colour and style; every other
    /// escape sequence (cursor moves, erase, OSC titles and links, charset switches) and every other
    /// control character is dropped, except two that redraw, as in a terminal: after a carriage return
    /// the text replaces its line, and after a clear screen (`ESC[2J`, `ESC[3J`) it replaces all output
    /// so far. Adjacent runs of one style are merged; empty runs are left out.
    public static func parse(_ text: String) -> [ConsoleRun] {
        var runs: [ConsoleRun] = []
        var style = ConsoleStyle.plain
        var current = String.UnicodeScalarView()
        func flush() {
            guard !current.isEmpty else { return }
            let piece = String(current)
            current = String.UnicodeScalarView()
            if let last = runs.last, last.style == style {
                runs[runs.count - 1].text += piece
            } else {
                runs.append(ConsoleRun(piece, style))
            }
        }
        // After a carriage return, the next text replaces the line, as a progress line in a terminal;
        // `\r\n` stays a line break, and a line that ends with `\r` stays until text follows.
        var returned = false
        func clearLine() {
            if let cut = current.lastIndex(of: "\n") {
                current.removeSubrange(current.index(after: cut)...)
                return
            }
            current = String.UnicodeScalarView()
            while let last = runs.last {
                if let cut = last.text.lastIndex(of: "\n") {
                    runs[runs.count - 1].text.removeSubrange(last.text.index(after: cut)...)
                    return
                }
                runs.removeLast()
            }
        }

        let scalars = Array(text.unicodeScalars)
        var i = 0
        while i < scalars.count {
            let scalar = scalars[i]
            // A control string: OSC, DCS, SOS, PM or APC, as ESC + letter or as one C1 character.
            // Its whole payload is dropped, up to BEL, ESC \ or the C1 string terminator.
            let stringStart: Int?
            if c1StringIntroducers.contains(scalar.value) {
                stringStart = i + 1
            } else if scalar == escape, i + 1 < scalars.count, escStringIntroducers.contains(scalars[i + 1].value) {
                stringStart = i + 2
            } else {
                stringStart = nil
            }
            if let stringStart {
                var j = stringStart
                while j < scalars.count {
                    if scalars[j] == bell || scalars[j].value == stringTerminator { j += 1; break }
                    if scalars[j] == escape, j + 1 < scalars.count, scalars[j + 1] == "\\" { j += 2; break }
                    j += 1
                }
                i = j
                continue
            }
            if scalar == escape || scalar.value == 0x9B {
                // 0x9B is the one-byte CSI.
                var j = i + 1
                let isCSI: Bool
                if scalar.value == 0x9B {
                    isCSI = true
                } else if j < scalars.count, scalars[j] == "[" {
                    isCSI = true
                    j += 1
                } else {
                    isCSI = false
                }
                if isCSI {
                    // Parameter bytes 0x30–0x3F, intermediate bytes 0x20–0x2F, one final byte 0x40–0x7E.
                    let start = j
                    while j < scalars.count, (0x30...0x3F).contains(scalars[j].value) { j += 1 }
                    let parameters = String(String.UnicodeScalarView(scalars[start..<j]))
                    while j < scalars.count, (0x20...0x2F).contains(scalars[j].value) { j += 1 }
                    if j < scalars.count, (0x40...0x7E).contains(scalars[j].value) {
                        if scalars[j] == "m" {
                            flush()
                            applySGR(parameters, to: &style)
                        } else if scalars[j] == "J", parameters == "2" || parameters == "3" {
                            // Clear screen: the text after it replaces all output so far, so a step
                            // can redraw a block of lines. The style stays, as in a terminal.
                            runs = []
                            current = String.UnicodeScalarView()
                            returned = false
                        }
                        j += 1
                    }
                    i = j
                    continue
                }
                guard j < scalars.count else { i = j; continue }
                // ESC, intermediate bytes, one final byte (such as `ESC ( B` or `ESC 7`).
                while j < scalars.count, (0x20...0x2F).contains(scalars[j].value) { j += 1 }
                if j < scalars.count { j += 1 }
                i = j
                continue
            }
            if scalar == "\n" {
                returned = false
                current.append(scalar)
            } else if scalar == "\r" {
                returned = true
            } else if scalar != "\t", scalar.value < 0x20 || scalar.value == 0x7F || (0x80...0x9F).contains(scalar.value) {
                // Other control characters (backspace, bell) are dropped.
            } else {
                if returned { clearLine() }
                returned = false
                current.append(scalar)
            }
            i += 1
        }
        flush()
        return runs
    }

    static func applySGR(_ parameters: String, to style: inout ConsoleStyle) {
        // A private sequence (`ESC[?…m`, `ESC[>…m`) is not a style.
        if let first = parameters.unicodeScalars.first, (0x3C...0x3F).contains(first.value) { return }
        let codes = parameters.split(separator: ";", omittingEmptySubsequences: false)
            .flatMap { $0.split(separator: ":", omittingEmptySubsequences: false) }
            .map { Int($0) ?? 0 }
        var k = 0
        func extended() -> ConsoleColor? {
            guard k + 1 < codes.count else { k = codes.count; return nil }
            switch codes[k + 1] {
            case 5:
                guard k + 2 < codes.count else { k = codes.count; return nil }
                let n = codes[k + 2]
                k += 2
                guard (0...255).contains(n) else { return nil }
                return n < 16 ? .basic(n) : .palette(n)
            case 2:
                guard k + 4 < codes.count else { k = codes.count; return nil }
                let parts = codes[(k + 2)...(k + 4)].map { UInt8(clamping: $0) }
                k += 4
                return .rgb(parts[0], parts[1], parts[2])
            default:
                k += 1
                return nil
            }
        }
        while k < codes.count {
            let code = codes[k]
            switch code {
            case 0: style = .plain
            case 1: style.bold = true
            case 2: style.dim = true
            case 3: style.italic = true
            case 4: style.underline = true
            case 7: style.inverse = true
            case 9: style.strikethrough = true
            case 21: style.underline = true
            case 22: style.bold = false; style.dim = false
            case 23: style.italic = false
            case 24: style.underline = false
            case 27: style.inverse = false
            case 29: style.strikethrough = false
            case 30...37: style.foreground = .basic(code - 30)
            case 38: if let color = extended() { style.foreground = color }
            case 39: style.foreground = nil
            case 40...47: style.background = .basic(code - 40)
            case 48: if let color = extended() { style.background = color }
            case 49: style.background = nil
            case 90...97: style.foreground = .basic(code - 90 + 8)
            case 100...107: style.background = .basic(code - 100 + 8)
            default: break
            }
            k += 1
        }
    }
}

extension MicroAppPanelContent {
    /// The text that Enter and ⌘C (with nothing selected) copy: the result without escape codes.
    /// Console text (and so every error) loses its ANSI codes; the other styles copy the output as it is.
    public var plainText: String {
        style == .console ? ConsoleText.plain(text) : text
    }
}
