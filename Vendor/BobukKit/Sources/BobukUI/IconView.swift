import AppKit
import BobukCore
import ImageIO
import SwiftUI

/// Pictures of `IconSource`, loaded off the main thread and kept in a bounded cache.
public final class IconStore: @unchecked Sendable {
    public static let shared = IconStore()
    /// The SF Symbol shown for an icon that cannot be shown.
    public static let placeholderSymbol = "app.dashed"
    /// A bigger picture is not decoded: a small file can unpack to gigabytes.
    static let pixelLimit = 4096
    private static let thumbnailPixels = 128

    private final class Key: NSObject {
        let source: IconSource
        init(_ source: IconSource) { self.source = source }
        override var hash: Int { source.hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as? Key)?.source == source }
    }

    // NSCache is safe to use from any thread.
    private let cache = NSCache<Key, NSImage>()
    private let queue = DispatchQueue(label: "io.bobuk.kit.icons", qos: .userInitiated)

    public init(limit: Int = 512) { cache.countLimit = limit }

    /// The picture when it is loaded already; never waits.
    public func cached(_ source: IconSource) -> NSImage? { cache.object(forKey: Key(source)) }

    /// The picture of an `app`, `file` or `picture` source; `nil` when the app or file is missing or
    /// the data is broken, and for glyphs and symbols, which are drawn as text.
    public func image(for source: IconSource) async -> NSImage? {
        if let image = cached(source) { return image }
        return await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: load(source)) }
        }
    }

    public func removeAll() { cache.removeAllObjects() }

    /// Can touch the disk: not for the main thread.
    private func load(_ source: IconSource) -> NSImage? {
        if let image = cached(source) { return image }
        let image: NSImage?
        switch source {
        case .app(let id):
            image = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                .map { NSWorkspace.shared.icon(forFile: $0.path) }
        case .file(let path):
            // For a missing file macOS gives a blank document, which looks like a real icon.
            image = FileManager.default.fileExists(atPath: path) ? NSWorkspace.shared.icon(forFile: path) : nil
        case .picture(let data): image = Self.thumbnail(data)
        case .glyph, .symbol, .placeholder: image = nil
        }
        if let image { cache.setObject(image, forKey: Key(source)) }
        return image
    }

    static func thumbnail(_ data: Data) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Int, let height = facts[kCGImagePropertyPixelHeight] as? Int,
              (1...pixelLimit).contains(width), (1...pixelLimit).contains(height),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: min(thumbnailPixels, max(width, height)),
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}

/// An `IconSource` in a square of `size` points. Empty while the picture loads; a neutral sign when
/// there is no such app, file or symbol. Decorative: the row next to it has the name.
public struct IconView: View {
    private let source: IconSource
    private let size: CGFloat
    private let store: IconStore
    @State private var loaded: Loaded?

    private struct Loaded {
        var source: IconSource
        var image: NSImage?
    }

    public init(_ source: IconSource, size: CGFloat, store: IconStore = .shared) {
        self.source = source
        self.size = size
        self.store = store
    }

    public var body: some View {
        content
            .frame(width: size, height: size)
            .accessibilityHidden(true)
            .task(id: source) {
                switch source {
                case .app, .file, .picture:
                    let image = await store.image(for: source)
                    if !Task.isCancelled { loaded = Loaded(source: source, image: image) }
                case .glyph, .symbol, .placeholder: break
                }
            }
    }

    @ViewBuilder private var content: some View {
        switch source {
        case .glyph(let text):
            Text(verbatim: text).font(.system(size: size * 0.8)).lineLimit(1).minimumScaleFactor(0.5)
        case .symbol(let name):
            symbol(NSImage(systemSymbolName: name, accessibilityDescription: nil) == nil ? IconStore.placeholderSymbol : name)
        case .placeholder:
            symbol(IconStore.placeholderSymbol)
        case .app, .file, .picture:
            if let image = store.cached(source) ?? (loaded?.source == source ? loaded?.image : nil) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
            } else if loaded?.source == source {
                symbol(IconStore.placeholderSymbol)
            } else {
                Color.clear
            }
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).resizable().scaledToFit().foregroundStyle(.secondary).padding(size * 0.1)
    }
}
