import Foundation
import Testing
@testable import TingCore

@Suite struct ScratchpadSettingsTests {
    private func decode(_ json: String) throws -> Config { try ConfigCodec.decode(Data(json.utf8)) }

    @Test func olderFilesGetTheDefaults() throws {
        let settings = try decode("{}").scratchpad
        #expect(settings == ScratchpadSettings())
        #expect(settings.hotkey == nil && settings.fontFamily == nil && settings.fontSize == 17 && settings.scheme == .auto)
        #expect(settings.padding == nil)
    }

    @Test func settingsSurviveARoundTrip() throws {
        var config = Config()
        config.scratchpad.fontFamily = "Georgia"
        config.scratchpad.fontSize = 22.5
        config.scratchpad.padding = 24
        config.scratchpad.scheme = .reverse
        config.scratchpad.hotkey = Hotkey(string: "f13")
        #expect(config.scratchpad.hotkey != nil)
        #expect(try ConfigCodec.decode(ConfigCodec.encode(config)) == config)
    }

    @Test func badValuesKeepTheDefaults() throws {
        let settings = try decode(#"{"scratchpad": {"fontFamily": "  ", "fontSize": -3, "scheme": "dusk"}}"#).scratchpad
        #expect(settings == ScratchpadSettings())
    }

    @Test func aBadPaddingNeverRejectsTheFile() throws {
        func padding(_ value: String) throws -> ScratchpadSettings {
            try decode(#"{"scratchpad": {"fontSize": 20, "padding": \#(value)}}"#).scratchpad
        }
        for value in ["null", #""24""#, "[20, 24]", #"{"top": 24}"#, "true"] {
            let settings = try padding(value)
            #expect(settings.padding == nil && settings.fontSize == 20, "\(value)")
        }
        #expect(try padding("0").padding == 0)
        #expect(try padding("-5").padding == 0)
        #expect(try padding("200").padding == 200)
        #expect(try padding("900").padding == 200)
        #expect(try padding("1e300").padding == 200)
    }

    /// The number field of Settings reads "nan"; a config with it could not be written.
    @Test func onlyFiniteNumbersArePadding() {
        for value in [Double.nan, .infinity, -.infinity] { #expect(ScratchpadSettings.validPadding(value) == nil) }
        #expect(ScratchpadSettings.validPadding(24) == 24)
    }

    @Test func aBindingOpensScratchpad() throws {
        let config = try decode(#"{"items": [{"key": "n", "label": "Notes", "open": "scratchpad"}]}"#)
        #expect(config.items.first?.action == .open(.scratchpad))
    }

    @Test func itsHotkeyIsReserved() throws {
        var config = Config()
        let key = try #require(Hotkey(string: "f13"))
        config.scratchpad.hotkey = key
        #expect(HotkeyAssignments(config).launchers[.scratchpad] == key)
        #expect(AppShortcutRules.problem(for: key, in: config) == .scratchpad)
        config.launcha.hotkey = key
        #expect(HotkeyAssignments(config).issues.contains { $0.kind == .scratchpadHotkeyConflict })
    }

    @Test func schemes() {
        #expect(ScratchpadScheme.allCases.map { $0.isDark(appIsDark: true) } == [true, false, false, true])
        #expect(ScratchpadScheme.allCases.map { $0.isDark(appIsDark: false) } == [true, false, true, false])
    }

    @Test func sizeStepsNeverReachZero() {
        #expect(ScratchpadSettings.steppedSize(17, up: true) == 18)
        #expect(ScratchpadSettings.steppedSize(17.5, up: false) == 17)
        #expect(ScratchpadSettings.steppedSize(1, up: false) == 0.5)
        #expect(ScratchpadSettings.steppedSize(0.5, up: true) == 1)
        #expect(ScratchpadSettings.validSize(0) == nil && ScratchpadSettings.validSize(.infinity) == nil)
    }

    @Test func marginsGrowInsteadOfTheLine() {
        let small = ScratchpadLayout.insets(for: CGSize(width: 260, height: 180), fontSize: 17)
        #expect(small == CGSize(width: 29, height: 28))
        #expect(ScratchpadLayout.insets(for: ScratchpadLayout.defaultSize, fontSize: 17) == CGSize(width: 66, height: 28))
        let wide = ScratchpadLayout.insets(for: CGSize(width: 2000, height: 1200), fontSize: 17)
        #expect(2000 - 2 * wide.width == 612)
        #expect(wide.height == 28)
    }

    @Test func fixedPaddingIsTheSameInEveryWindow() {
        for size in [CGSize(width: 260, height: 180), CGSize(width: 600, height: 600), CGSize(width: 2000, height: 1200)] {
            #expect(ScratchpadLayout.insets(for: size, fontSize: 17, padding: 24) == CGSize(width: 24, height: 24))
            #expect(ScratchpadLayout.insets(for: size, fontSize: 17, padding: 0) == .zero)
        }
    }

    @Test func aLargePaddingLeavesRoomForTheText() {
        #expect(ScratchpadLayout.insets(for: CGSize(width: 260, height: 180), fontSize: 17, padding: 200) == CGSize(width: 98, height: 58))
        #expect(ScratchpadLayout.insets(for: CGSize(width: 40, height: 40), fontSize: 17, padding: 24) == .zero)
        // 64 pt are left as soon as the window has them, in each direction on its own.
        #expect(ScratchpadLayout.insets(for: CGSize(width: 64, height: 464), fontSize: 17, padding: 200) == CGSize(width: 0, height: 200))
    }

    @Test func selectionStaysInsideTheText() {
        #expect(ScratchpadLayout.clamp(NSRange(location: 8, length: 5), toLength: 10) == NSRange(location: 8, length: 2))
        #expect(ScratchpadLayout.clamp(NSRange(location: NSNotFound, length: 0), toLength: 4) == NSRange(location: 4, length: 0))
    }
}
