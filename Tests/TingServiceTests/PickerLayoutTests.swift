import AppKit
import SwiftUI
import XCTest
import TingCore
import BobukUI
@testable import Ting

@MainActor final class PickerLayoutTests: XCTestCase {
    private func render<V: View>(_ view: V, name: String, width: CGFloat) throws {
        let hosting = NSHostingView(rootView: view)
        let size = hosting.fittingSize
        XCTAssertEqual(size.width, width, accuracy: 0.5)
        XCTAssertGreaterThan(size.height, 100)
        XCTAssertLessThan(size.height, 640)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = hosting
        hosting.setFrameSize(size)
        hosting.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        // The picker surface (`pickerPanel`) draws its accent rule along the top: the rows under
        // the 1-point border match each other and stand out from the surface below. The window's
        // color space shifts the exact values, so they are not compared with the palette.
        let scale = Int((Double(bitmap.pixelsWide) / size.width).rounded())
        let middle = bitmap.pixelsWide / 2
        func color(_ y: Int) throws -> NSColor { try XCTUnwrap(bitmap.colorAt(x: middle, y: y)?.usingColorSpace(.sRGB)) }
        func distance(_ a: NSColor, _ b: NSColor) -> CGFloat {
            max(abs(a.redComponent - b.redComponent), abs(a.greenComponent - b.greenComponent), abs(a.blueComponent - b.blueComponent))
        }
        let rule = try color(scale + 1), ruleEnd = try color(Int(PickerMetrics.accentHeight) * scale - 1)
        let surface = try color(Int(PickerMetrics.accentHeight) * scale + 2)
        // Offscreen, launcha's own background shows at the top middle, with the AppKit surface of
        // BobukKit 0.13 too; BobukKit's PickerTests compare the surfaces pixel by pixel.
        if !name.contains("launcha") {
            XCTAssertLessThan(distance(rule, ruleEnd), 0.02, "\(name): the accent rule is not even")
            XCTAssertGreaterThan(distance(rule, surface), 0.15, "\(name): no accent rule at the top")
        }
        if let folder = ProcessInfo.processInfo.environment["BOBUKKIT_PREVIEW_DIR"] {
            let output = URL(fileURLWithPath: folder, isDirectory: true)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: output.appendingPathComponent("\(name).png"))
        }
        XCTAssertFalse(window.isVisible)
    }

    #if DEBUG
    func testSelectaSchedulePreviewRendersOffscreen() async throws {
        _ = NSApplication.shared
        let now = Date(timeIntervalSince1970: 43_200)
        let service = MockScheduleService(startedAt: now)
        let data = try await service.load(from: now.addingTimeInterval(-600), to: now.addingTimeInterval(3_600), calendarIDs: nil)
        let events = data.events.map { event in
            guard event.id == "team-sync" else { return event }
            var longEvent = event
            longEvent.title = "Team sync: roadmap and next milestones"
            longEvent.start = now.addingTimeInterval(240)
            return longEvent
        }
        let previous = NSApp.appearance
        NSApp.appearance = NSAppearance(named: .darkAqua)
        defer { NSApp.appearance = previous }
        for position in SelectaSchedulePosition.allCases {
            let controller = LeaderController(presentsWindow: false)
            var config = Config()
            config.items = [.url("n", "Project Notes", "https://example.com/notes"),
                            .open("s", "My Schedule", .schedule)]
            config.schedule.selectaPosition = position
            controller.configure(config)
            controller.session.leader = "f13"
            controller.readScheduleGlance = { ScheduleGlance(events: events, now: now) }
            controller.leaderPressed(at: 1)
            controller.leaderReleased()
            XCTAssertNotNil(controller.session.selectedItem)
            controller.session.selection = try XCTUnwrap(controller.session.selectionIndex(forScheduleEventID: "team-sync"))
            XCTAssertEqual(controller.session.selectedScheduleRow?.kind, .next)
            try render(LeaderMenuView(session: controller.session, onSelect: { _ in XCTFail("Unexpected action") },
                                      onDismiss: {}, onOpenSettings: {}),
                       name: "selecta-schedule-\(position.rawValue)", width: 340)
        }
    }
    #endif

    func testSelectaAndLaunchaUseSharedFrameAndFitTheirContent() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = LeaderSession()
        session.leader = "f13"
        session.items = [.url("h", "Home Control", "https://example.com/home"),
                         .url("n", "Project Notes", "https://example.com/notes")]
        let sites = try LowkeySite.decode(Data(#"{"sites":[{"alias":"home","title":"Home Control","startURL":"https://home.example.test"},{"alias":"notes","title":"Project Notes","startURL":"https://notes.example.test"}]}"#.utf8))
        let model = LaunchaModel(opener: ActionRunner(locateLowkey: { nil }),
            historyStore: LaunchaHistoryStore(url: root.appendingPathComponent("history.json")),
            consent: LaunchaConsentStore(url: root.appendingPathComponent("consent.json")),
            home: root, lowkeySites: { sites }, makeServices: { policy in
                .init(index: LaunchaAppIndex(home: root, protectedFolders: policy, roots: []),
                      spotlight: LaunchaSpotlight(home: root, protectedFolders: policy, debounce: .zero) { _ in [] })
            })
        model.open()
        defer { model.close() }
        let chrome = LaunchaChrome()
        chrome.leader = "f13"
        let previous = NSApp.appearance
        let previousAppearance = ThemeStore.ting.appearance
        let previousPalette = ThemeStore.ting.palette
        defer {
            NSApp.appearance = previous
            ThemeStore.ting.appearance = previousAppearance
            ThemeStore.ting.palette = previousPalette
        }
        for (presetID, dark) in [("amber", false), ("amber", true), ("catppuccin", true), ("kanagawa", false)] {
            if let preset = ThemePreset.named(presetID) { ThemeStore.ting.applyPreset(preset) }
            ThemeStore.ting.appearance = dark ? .dark : .light
            NSApp.appearance = ThemeStore.ting.chromeAppearance
            let suffix = presetID == "amber" ? (dark ? "dark" : "light") : "\(presetID)-\(dark ? "dark" : "light")"
            try render(LeaderMenuView(session: session, onSelect: { _ in XCTFail("Unexpected action") }, onDismiss: {}, onOpenSettings: {}),
                       name: "ting-selecta-\(suffix)", width: 340)
            try render(LaunchaView(model: model, chrome: chrome, onActivate: { _ in XCTFail("Unexpected action") }, onDismiss: {}, onOpenSettings: {}),
                       name: "ting-launcha-\(suffix)", width: 460)
        }
    }
}
