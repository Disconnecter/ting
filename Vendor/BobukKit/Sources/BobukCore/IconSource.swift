import Foundation

/// An icon written as one string, for icons that come from data: script output, YAML, Markdown.
///
///     app:com.apple.mail            the icon of an app by bundle ID
///     file:/Applications/Mail.app   the Finder icon of a file, folder or app; `~/` works too
///     base64:iVBORw0KGgo…           the picture itself, PNG or JPEG
///     🌐                            one character
///     globe                         an SF Symbol name
///
/// Nothing here reads files or the network, and web addresses are not icons: text from the web or an
/// AI must not make a request just by being shown. `IconView` and `IconStore` (BobukUI) draw it.
public enum IconSource: Hashable, Sendable {
    case app(bundleID: String)
    /// An absolute path. Only its Finder icon is shown, never the content of the file.
    case file(path: String)
    /// PNG or JPEG data.
    case picture(Data)
    case glyph(String)
    /// The shape of an SF Symbol name; macOS may not have a symbol with it.
    case symbol(String)
    /// An icon was asked for, but it cannot be shown: drawn as a neutral sign.
    case placeholder

    /// The longest `base64:` text, without the prefix and white space.
    public static let pictureTextLimit = 64 * 1024

    /// `nil` when `text` is not an icon. Data that must not stop on a bad icon uses
    /// `IconSource(text) ?? .placeholder`.
    public init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let source = Self.prefixed(text) {
            guard source != .placeholder else { return nil }
            self = source
        } else if let glyph = Self.character(text) {
            self = glyph
        } else if let symbol = Self.symbolName(text) {
            self = symbol
        } else {
            return nil
        }
    }

    /// `app:`, `file:` and `base64:` texts, `.placeholder` when what follows the prefix is wrong;
    /// `nil` for a text without such a prefix.
    public static func prefixed(_ text: String) -> IconSource? {
        if let id = rest(of: text, after: "app:") {
            let valid = !id.isEmpty && id.count <= 255
                && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-._".contains($0)) }
            return valid ? .app(bundleID: id) : .placeholder
        }
        if let path = rest(of: text, after: "file:") { return filePath(path).map { .file(path: $0) } ?? .placeholder }
        if let data = rest(of: text, after: "base64:") { return pictureText(data) ?? .placeholder }
        return nil
    }

    /// An SF Symbol name such as `globe` or `xmark.octagon`.
    public static func symbolName(_ text: String) -> IconSource? {
        guard (2...64).contains(text.count),
              text.allSatisfy({ $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == ".") }) else { return nil }
        return .symbol(text)
    }

    /// One visible character: an emoji, or any glyph of the system font.
    public static func character(_ text: String) -> IconSource? {
        guard text.count == 1 else { return nil }
        // One character can be any number of combining marks, or only an invisible one.
        let scalars = text.unicodeScalars
        let invisible: Set<Unicode.GeneralCategory> = [.format, .control, .nonspacingMark, .enclosingMark, .spaceSeparator]
        guard scalars.count <= 16,
              scalars.contains(where: { !invisible.contains($0.properties.generalCategory) }) else { return nil }
        return .glyph(text)
    }

    private static func rest(of text: String, after prefix: String) -> String? {
        text.hasPrefix(prefix) ? String(text.dropFirst(prefix.count)) : nil
    }

    private static func filePath(_ text: String) -> String? {
        var path = text
        if path.hasPrefix("//") {
            // A file URL: percent-encoded.
            guard let url = URL(string: "file:" + path), url.host?.isEmpty != false || url.host == "localhost" else { return nil }
            path = url.path
        } else if path == "~" || path.hasPrefix("~/") {
            path = NSString(string: path).expandingTildeInPath
        }
        guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
        return path
    }

    private static func pictureText(_ text: String) -> IconSource? {
        // Wrapped output of `base64` is fine. The byte count is checked first: a huge text is not copied.
        guard text.utf8.count <= pictureTextLimit + pictureTextLimit / 32 else { return nil }
        let packed = text.filter { !$0.isWhitespace }
        guard packed.utf8.count <= pictureTextLimit, let data = Data(base64Encoded: packed) else { return nil }
        let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        let jpeg: [UInt8] = [0xFF, 0xD8, 0xFF]
        guard data.starts(with: png) || data.starts(with: jpeg) else { return nil }
        return .picture(data)
    }
}
