import BobukCore
import Foundation
import Testing

struct IconSourceTests {
    /// A 1×1 PNG.
    static let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="

    @Test func readsEveryForm() throws {
        #expect(IconSource("app:com.apple.mail") == .app(bundleID: "com.apple.mail"))
        #expect(IconSource("file:/Applications/Google Chrome.app") == .file(path: "/Applications/Google Chrome.app"))
        #expect(IconSource("file:///Applications/Google%20Chrome.app") == .file(path: "/Applications/Google Chrome.app"))
        #expect(IconSource("file:~/x") == .file(path: NSHomeDirectory() + "/x"))
        #expect(IconSource("🌐") == .glyph("🌐"))
        #expect(IconSource(" xmark.octagon\n") == .symbol("xmark.octagon"))
        let data = try #require(Data(base64Encoded: Self.png))
        #expect(IconSource("base64:" + Self.png) == .picture(data))
        // `base64 -b 76` wraps its output.
        #expect(IconSource("base64:" + Self.png.prefix(40) + "\n" + Self.png.dropFirst(40)) == .picture(data))
    }

    @Test(arguments: ["", " ", "\u{200B}", "app:", "app:a b", "app:../x", "file:", "file:relative/path", "file://server/share",
                      "https://example.com/a.png", "Globe Icon", "base64:", "base64:%%%", "base64:aGVsbG8="])
    func refuses(_ text: String) {
        #expect(IconSource(text) == nil)
    }

    @Test func aPictureHasASizeLimit() throws {
        var data = try #require(Data(base64Encoded: Self.png))
        data.append(Data(count: IconSource.pictureTextLimit))
        #expect(IconSource("base64:" + data.base64EncodedString()) == nil)
        #expect(IconSource("base64:" + String(repeating: " ", count: 1_000_000) + Self.png) == nil)
    }

    @Test func aWrongPrefixedIconIsStillAnIcon() {
        #expect(IconSource.prefixed("app:") == .placeholder)
        #expect(IconSource.prefixed("base64:oops") == .placeholder)
        #expect(IconSource.prefixed("https://example.com") == nil)
        #expect(IconSource.prefixed("globe") == nil)
    }
}
