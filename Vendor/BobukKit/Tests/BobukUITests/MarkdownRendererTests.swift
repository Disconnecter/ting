import AppKit
import BobukCore
@testable import BobukUI
import Testing

@MainActor struct MarkdownRendererTests {
    private let renderer = MarkdownRenderer()

    private func icon(_ text: NSAttributedString, at index: Int) -> IconAttachment? {
        text.attribute(.attachment, at: index, effectiveRange: nil) as? IconAttachment
    }

    private func font(_ text: NSAttributedString, at index: Int) throws -> NSFont {
        try #require(text.attribute(.font, at: index, effectiveRange: nil) as? NSFont)
    }

    @Test func blocksAreFormatted() throws {
        let text = renderer.render("# Title\n\nSome **bold** and `code`.\n\n- item\n  - [x](/tmp)")
        #expect(text.string == "Title\nSome bold and code.\n\t•\titem\n\t◦\tx")
        #expect(try font(text, at: 0).pointSize == 20)
        #expect(try font(text, at: 11).fontDescriptor.symbolicTraits.contains(.bold))
        #expect(try font(text, at: 20).fontDescriptor.symbolicTraits.contains(.monoSpace))
        #expect(text.attribute(.link, at: text.length - 1, effectiveRange: nil) as? URL == URL(fileURLWithPath: "/tmp"))
    }

    @Test func tableColumnsAreAligned() throws {
        let text = renderer.render("| a | b |\n|---|---:|\n| ![](globe) long | 2 |")
        #expect(text.string == "\ta\tb\n\t\u{FFFC} long\t2")
        let style = try #require(text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(style.tabStops.map(\.alignment) == [.left, .right])
        // The icon counts in the width of its column.
        #expect(style.tabStops[1].location > renderer.spans([MarkdownSpan(" long")]).size().width + 13)
    }

    @Test func iconsKeepTheirPlaceAndLoadLater() async throws {
        let path = "/System/Library"
        let text = renderer.render("![Lib](file:\(path)) x ![](file:/no/such/thing) ![Globe](globe)")
        #expect(text.string == "\u{FFFC} x \u{FFFC} \u{FFFC}")
        let place = try #require(icon(text, at: 0)).bounds
        #expect(place.height > 13 && place.height < 20)
        let storage = NSTextStorage(attributedString: text)
        let empty = icon(storage, at: 0)?.image
        storage.loadIcons()
        let deadline = ContinuousClock.now + .seconds(20)
        while icon(storage, at: 0)?.image === empty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(icon(storage, at: 0)?.image !== empty)
        #expect(icon(storage, at: 0)?.bounds == place)
        #expect(storage.string == text.string)
    }

    @Test func copiedTextHasTheNames() {
        let text = renderer.render("![Mail](app:com.apple.mail) 1 ![](globe) 2")
        #expect(text.textWithIconNames(in: NSRange(location: 0, length: text.length)) == "Mail 1  2")
        #expect(text.textWithIconNames(in: NSRange(location: 1, length: 2)) == " 1")
    }

    @Test func anUnknownSymbolIsTheTextAsWritten() {
        #expect(renderer.render("see ![logo](logo.png)").string == "see ![logo](logo.png)")
    }

    @Test func equalIconsLookAlike() throws {
        let a = renderer.render("![x](globe) ![x](gear)"), b = renderer.render("![x](globe)")
        let same = try #require(icon(b, at: 0))
        #expect(try #require(icon(a, at: 0)).looksLike(same))
        #expect(try !#require(icon(a, at: 2)).looksLike(same))
    }
}
