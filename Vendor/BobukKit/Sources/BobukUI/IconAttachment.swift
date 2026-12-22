import AppKit
import BobukCore

/// An icon inside text, as high as the line. It keeps its place while the picture loads.
public final class IconAttachment: NSTextAttachment {
    public let source: IconSource
    /// The name for VoiceOver and copied text; can be empty.
    public let name: String
    private let textSize: CGFloat
    private let color: NSColor
    fileprivate private(set) var isLoaded = false

    init(_ source: IconSource, name: String, textSize: CGFloat, color: NSColor) {
        self.source = source
        self.name = name
        self.textSize = textSize
        self.color = color
        super.init(data: nil, ofType: nil)
        let font = NSFont.systemFont(ofSize: textSize)
        let side = (textSize * 1.25).rounded()
        bounds = NSRect(x: 0, y: ((font.capHeight - side) / 2).rounded(), width: side, height: side)
        switch source {
        case .symbol(let symbol): show(symbol: symbol)
        case .placeholder, .glyph: show(symbol: IconStore.placeholderSymbol)
        case .app, .file, .picture:
            if let picture = IconStore.shared.cached(source) { show(picture) } else { image = NSImage(size: bounds.size) }
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not archived") }

    /// Draws the same: for a view that replaces only what changed in its text.
    public func looksLike(_ other: IconAttachment) -> Bool {
        source == other.source && name == other.name && textSize == other.textSize
            && color.usingColorSpace(.sRGB) == other.color.usingColorSpace(.sRGB)
    }

    fileprivate func finish(_ picture: NSImage?) {
        if let picture { show(picture) } else { show(symbol: IconStore.placeholderSymbol) }
    }

    private func show(symbol: String) {
        let configuration = NSImage.SymbolConfiguration(pointSize: textSize, weight: .regular)
        guard let picture = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return }
        show(picture, tint: color)
    }

    /// Fits the picture into the square. A symbol gets its colour while it is drawn, so it follows
    /// the light and the dark appearance.
    private func show(_ picture: NSImage, tint: NSColor? = nil) {
        isLoaded = true
        let shown = picture.fitted(bounds.width, tint: tint)
        shown.accessibilityDescription = name
        image = shown
    }
}

extension NSImage {
    /// The picture fitted into a square of `side` points.
    func fitted(_ side: CGFloat, tint: NSColor? = nil) -> NSImage {
        NSImage(size: NSSize(width: side, height: side), flipped: false) { square in
            guard self.size.width > 0, self.size.height > 0 else { return false }
            let scale = min(square.width / self.size.width, square.height / self.size.height)
            let size = NSSize(width: self.size.width * scale, height: self.size.height * scale)
            let place = NSRect(x: square.midX - size.width / 2, y: square.midY - size.height / 2,
                               width: size.width, height: size.height)
            self.draw(in: place, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                      hints: [.interpolation: NSImageInterpolation.high.rawValue])
            if let tint {
                tint.set()
                place.fill(using: .sourceAtop)
            }
            return true
        }
    }
}

extension NSTextStorage {
    /// Loads the pictures of the icons that are still empty and redraws each when it is there.
    /// The layout does not change. Safe to call again after every change of the text.
    @MainActor public func loadIcons() {
        var waiting: [IconSource: [IconAttachment]] = [:]
        enumerateAttribute(.attachment, in: NSRange(location: 0, length: length)) { value, _, _ in
            if let icon = value as? IconAttachment, !icon.isLoaded { waiting[icon.source, default: []].append(icon) }
        }
        for (source, icons) in waiting {
            Task { @MainActor [weak self] in
                let picture = await IconStore.shared.image(for: source)
                for icon in icons where !icon.isLoaded { icon.finish(picture) }
                self?.redraw(Set(icons.map(ObjectIdentifier.init)))
            }
        }
    }

    private func redraw(_ icons: Set<ObjectIdentifier>) {
        beginEditing()
        enumerateAttribute(.attachment, in: NSRange(location: 0, length: length)) { value, range, _ in
            if let icon = value as? IconAttachment, icons.contains(ObjectIdentifier(icon)) {
                edited(.editedAttributes, range: range, changeInLength: 0)
            }
        }
        endEditing()
    }
}

extension NSAttributedString {
    /// The text of `range` with every icon as its name; an icon without a name is left out.
    public func textWithIconNames(in range: NSRange) -> String {
        var text = ""
        enumerateAttribute(.attachment, in: range) { value, part, _ in
            if let icon = value as? IconAttachment { text += icon.name } else { text += (string as NSString).substring(with: part) }
        }
        return text
    }
}

extension MarkdownLinkAction {
    /// Follows a clicked link: web and mail links open, a folder opens in Finder, any other file is
    /// only selected in Finder, as opening it could run a script or start an app.
    @MainActor public static func follow(_ url: URL) {
        let workspace = NSWorkspace.shared
        let action = MarkdownLinkAction.of(url) { url in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
                && !workspace.isFilePackage(atPath: url.path)
        }
        switch action {
        case .open(let url): workspace.open(url)
        case .showFolder(let url): workspace.selectFile(nil, inFileViewerRootedAtPath: url.path)
        case .revealFile(let url):
            guard FileManager.default.fileExists(atPath: url.path) else { NSSound.beep(); return }
            workspace.activateFileViewerSelecting([url])
        }
    }
}
