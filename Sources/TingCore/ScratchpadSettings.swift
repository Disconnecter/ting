// Scratchpad: Ting's one page for quick notes, a plain text file in a window with large type and
// wide margins. Its settings and the geometry of the page; from the focus editor of TaoS.
import Foundation

/// Which look the page has. Auto follows Ting's appearance; Reverse is its opposite.
public enum ScratchpadScheme: String, CaseIterable, Sendable, Codable {
    case night, day, reverse, auto

    public func isDark(appIsDark: Bool) -> Bool {
        switch self {
        case .night: true
        case .day: false
        case .reverse: !appIsDark
        case .auto: appIsDark
        }
    }

    public var title: String {
        switch self {
        case .night: "Night"
        case .day: "Day"
        case .reverse: "Reverse"
        case .auto: "Auto"
        }
    }
}

/// JSON keys: "hotkey", "fontFamily", "fontSize", "padding", "scheme".
public struct ScratchpadSettings: Equatable, Sendable, Codable {
    public static let defaultFontSize = 17.0
    public static let paddingRange = 0.0...200.0
    /// The padding Settings starts with when it becomes fixed.
    public static let suggestedPadding = 24.0

    /// Separate global hotkey. nil (default) means no hotkey.
    public var hotkey: Hotkey? = nil
    /// An installed font family; nil is the system font, also used when the family is not installed.
    public var fontFamily: String? = nil
    /// Points: any finite number above zero.
    public var fontSize: Double = defaultFontSize
    /// Points on all four sides of the text; nil is automatic, see `ScratchpadLayout.insets`.
    public var padding: Double? = nil
    public var scheme: ScratchpadScheme = .auto

    public init() {}

    private enum CodingKeys: String, CodingKey { case hotkey, fontFamily, fontSize, padding, scheme }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hotkey = try container.decodeIfPresent(Hotkey.self, forKey: .hotkey)
        let family = try container.decodeIfPresent(String.self, forKey: .fontFamily)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        fontFamily = family.flatMap { $0.isEmpty ? nil : $0 }
        fontSize = try container.decodeIfPresent(Double.self, forKey: .fontSize).flatMap(Self.validSize)
            ?? Self.defaultFontSize
        // A value of another type is automatic instead of rejecting the whole file.
        padding = (try? container.decodeIfPresent(Double.self, forKey: .padding)).flatMap(Self.validPadding)
        // An unknown name keeps the default instead of rejecting the whole file.
        scheme = try container.decodeIfPresent(String.self, forKey: .scheme)
            .flatMap(ScratchpadScheme.init(rawValue:)) ?? .auto
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(hotkey, forKey: .hotkey)
        try container.encode(fontFamily, forKey: .fontFamily)
        try container.encode(fontSize, forKey: .fontSize)
        try container.encode(padding, forKey: .padding)
        try container.encode(scheme, forKey: .scheme)
    }

    /// `size` when it can be a font size, else nil.
    public static func validSize(_ size: Double) -> Double? { size.isFinite && size > 0 ? size : nil }

    /// `padding` moved into `paddingRange`; nil when it is not a finite number, which JSON cannot hold.
    public static func validPadding(_ padding: Double) -> Double? {
        padding.isFinite ? min(max(padding, paddingRange.lowerBound), paddingRange.upperBound) : nil
    }

    /// One point up or down to the next whole size; below 1 pt it halves or doubles, never to zero.
    public static func steppedSize(_ size: Double, up: Bool) -> Double {
        if up { return size < 1 ? min(1, size * 2) : size.rounded(.down) + 1 }
        return size > 1 ? max(1, size.rounded(.up) - 1) : size / 2
    }
}

/// The text column: wide margins, as on a page, and a line no longer than it reads well, or a fixed padding.
public enum ScratchpadLayout {
    /// Extra space between lines, as a share of the font size.
    public static let lineSpacingRatio = 0.62
    public static let defaultSize = CGSize(width: 600, height: 600)
    public static let minimumSize = CGSize(width: 260, height: 180)
    /// The automatic margin above and below the text, and the least one beside it. Only the sides grow
    /// with the window: that keeps the lines readable, while more space above only moves the text down.
    static let margin = 28.0
    /// What a fixed padding leaves for the text, in each direction, in a small window.
    static let minimumTextSide = 64.0

    /// The margins (left = right, top = bottom) of a page of `size`. A fixed `padding` is used as it
    /// is, and the lines fill the page.
    public static func insets(for size: CGSize, fontSize: Double, padding: Double? = nil) -> CGSize {
        if let padding {
            func fitted(_ side: Double) -> Double { min(padding.rounded(), max(0, ((side - minimumTextSide) / 2).rounded(.down))) }
            return CGSize(width: fitted(size.width), height: fitted(size.height))
        }
        var horizontal = max(margin, size.width * 0.11)
        // About 70 characters: past that the margins grow instead of the line.
        let column = max(320, fontSize * 36)
        if size.width - 2 * horizontal > column { horizontal = (size.width - column) / 2 }
        return CGSize(width: horizontal.rounded(), height: margin)
    }

    /// `range` kept inside a text of `length` UTF-16 units.
    public static func clamp(_ range: NSRange, toLength length: Int) -> NSRange {
        guard range.location != NSNotFound else { return NSRange(location: length, length: 0) }
        let location = min(max(0, range.location), length)
        return NSRange(location: location, length: min(max(0, range.length), length - location))
    }
}
