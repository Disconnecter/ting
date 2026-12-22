import AppKit
import BobukCore
@testable import BobukUI
import SwiftUI
import Testing

func pngData(width: Int, height: Int) throws -> Data {
    let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0))
    return try #require(rep.representation(using: .png, properties: [:]))
}

@MainActor struct IconViewTests {
    @Test func loadsAppsAndFilesOnceAndRefusesMissingOnes() async {
        let store = IconStore()
        let finder = IconSource.app(bundleID: "com.apple.finder")
        #expect(store.cached(finder) == nil)
        let image = await store.image(for: finder)
        #expect(image != nil)
        #expect(store.cached(finder) === image)
        #expect(await store.image(for: .file(path: "/System")) != nil)
        #expect(await store.image(for: .file(path: "/no/such/file")) == nil)
        #expect(await store.image(for: .app(bundleID: "io.bobuk.no-such-app")) == nil)
        store.removeAll()
        #expect(store.cached(finder) == nil)
    }

    @Test func picturesAreShrunkAndHugeOnesRefused() throws {
        let image = try #require(IconStore.thumbnail(pngData(width: 600, height: 300)))
        #expect(image.size == NSSize(width: 128, height: 64))
        #expect(IconStore.thumbnail(try pngData(width: IconStore.pixelLimit + 1, height: 1)) == nil)
        #expect(IconStore.thumbnail(Data([0x89, 0x50, 0x4E, 0x47])) == nil)
    }

    @Test(arguments: [IconSource.glyph("🌐"), .symbol("globe"), .symbol("no.such.symbol"), .placeholder, .app(bundleID: "com.apple.finder")])
    func everySourceTakesTheSameSquare(_ source: IconSource) {
        #expect(NSHostingView(rootView: IconView(source, size: 28)).fittingSize == NSSize(width: 28, height: 28))
    }
}
