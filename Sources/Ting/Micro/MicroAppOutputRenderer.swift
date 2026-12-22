// Draws the result panel text in the style of `output.as`, from the neutral model of TingCore,
// with the Theme colours. `markdown`: formatted text, tables as aligned columns; `console`: monospaced
// with ANSI colours; `text`: plain; `code`: monospaced. An error is always console text.
import AppKit
import TingCore
import BobukUI

enum MicroAppOutputRenderer {
    static let bodySize: CGFloat = CGFloat(MicroAppsSettings.defaultResultTextSize)
    static let monoSize: CGFloat = CGFloat(MicroAppPanelLayout.monoSize(forBodySize: Double(MicroAppsSettings.defaultResultTextSize)))

    static var ink: NSColor { .dynamic(light: 0x222A2E, dark: 0xEEF1EC) }
    static var muted: NSColor { .dynamic(light: 0x59666C, dark: 0xA4AFB3) }
    static var codeBackground: NSColor { ink.withAlphaComponent(0.08) }

    static func render(_ content: MicroAppPanelContent, bodySize: CGFloat = bodySize) -> NSAttributedString {
        render(content.text, style: content.isError ? .console : content.style, bodySize: bodySize)
    }

    static func render(_ text: String, style: MicroApp.OutputStyle, bodySize: CGFloat = bodySize) -> NSAttributedString {
        let monoSize = CGFloat(MicroAppPanelLayout.monoSize(forBodySize: Double(bodySize)))
        switch style {
        case .text: return plain(text, font: .systemFont(ofSize: bodySize))
        case .code: return plain(text, font: mono(size: monoSize))
        case .console: return console(text, monoSize: monoSize)
        case .markdown: return markdown(text, bodySize: bodySize)
        }
    }

    private static func mono(_ weight: NSFont.Weight = .regular, size: CGFloat = monoSize) -> NSFont {
        .monospacedSystemFont(ofSize: size, weight: weight)
    }

    private static func plain(_ text: String, font: NSFont) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink])
    }

    // MARK: Console

    static func console(_ text: String, monoSize: CGFloat = monoSize) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for run in ConsoleText.parse(text) {
            let style = run.style
            var foreground = style.foreground.map(NSColor.console) ?? ink
            var background = style.background.map(NSColor.console)
            if style.inverse {
                let swapped = background ?? NSColor.dynamic(light: 0xEEEDE6, dark: 0x181C1F)
                background = foreground
                foreground = swapped
            }
            if style.dim { foreground = foreground.withAlphaComponent(0.6) }
            var font = mono(style.bold ? .bold : .regular, size: monoSize)
            if style.italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: foreground]
            if let background { attributes[.backgroundColor] = background }
            if style.underline { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if style.strikethrough { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            result.append(NSAttributedString(string: run.text, attributes: attributes))
        }
        return result
    }

    // MARK: Markdown

    static func markdown(_ text: String, bodySize: CGFloat = bodySize) -> NSAttributedString {
        markdownRenderer(bodySize: bodySize).render(text)
    }

    static func markdownRenderer(bodySize: CGFloat = bodySize) -> MarkdownRenderer {
        MarkdownRenderer(bodySize: bodySize, monoSize: CGFloat(MicroAppPanelLayout.monoSize(forBodySize: Double(bodySize))),
                         ink: ink, muted: muted, codeBackground: codeBackground) { level in
            CGFloat(MicroAppPanelLayout.headingSize(level: level, bodySize: Double(bodySize)))
        }
    }
}

extension NSColor {
    /// The 16 basic terminal colours in the Theme: readable on the light and the dark panel.
    private static let consoleBasic: [(light: UInt32, dark: UInt32)] = [
        (0x222A2E, 0x6B767C), // black
        (0xB3261E, 0xE57373), // red
        (0x2E7D32, 0x8FC97A), // green
        (0x885500, 0xE7BB74), // yellow: the Ting amber
        (0x1F5FA8, 0x6FA8DC), // blue
        (0x8E3A9E, 0xC792D9), // magenta
        (0x00727A, 0x6CC4C4), // cyan
        (0x8A9296, 0xD5DAD6), // white
        (0x59666C, 0x95A0A5), // bright black
        (0xD3392F, 0xFF8A80), // bright red
        (0x3D9A41, 0xB5E39F), // bright green
        (0xA86C00, 0xF5D49A), // bright yellow
        (0x2F7BD0, 0x9CC6F0), // bright blue
        (0xA84DBA, 0xDDB3EB), // bright magenta
        (0x008C96, 0x96E0E0), // bright cyan
        (0x6B767C, 0xFFFFFF), // bright white
    ]

    static func console(_ color: ConsoleColor) -> NSColor {
        switch color {
        case .basic(let n):
            let pair = consoleBasic[max(0, min(15, n))]
            return .dynamic(light: pair.light, dark: pair.dark)
        case .palette(let n):
            if n >= 232 {
                let level = CGFloat(8 + (n - 232) * 10) / 255
                return NSColor(srgbRed: level, green: level, blue: level, alpha: 1)
            }
            let cube = max(0, n - 16)
            let steps: [CGFloat] = [0, 95, 135, 175, 215, 255]
            return NSColor(srgbRed: steps[(cube / 36) % 6] / 255, green: steps[(cube / 6) % 6] / 255,
                           blue: steps[cube % 6] / 255, alpha: 1)
        case .rgb(let r, let g, let b):
            return NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
        }
    }
}
