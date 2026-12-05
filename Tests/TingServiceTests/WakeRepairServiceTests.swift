import AppKit
import XCTest
import TingCore
@testable import Ting

@MainActor
final class WakeRepairServiceTests: XCTestCase {
    private func key(_ name: String) -> Hotkey { Hotkey(string: name)! }

    func testRepairRegistersEveryHotkeyAgainAndForgetsAStuckLeader() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ting-wake-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        var registrations: [HotkeyService.Slot: Int] = [:]
        let service = HotkeyService(register: { _, slot in
            registrations[slot, default: 0] += 1
            return .active
        })
        let model = AppModel(presentsWindows: false, store: ConfigStore(url: directory.appendingPathComponent("config.json")),
                             hotkeys: service)
        model.update {
            $0.leader = self.key("ctrl+p")
            $0.launcha.hotkey = self.key("option+space")
            $0.clipbawd.hotkey = self.key("option+cmd+c")
        }
        service.onPress = { [weak model] in model?.hotkeyPressed($0, at: $1) }
        let before = registrations

        // The leader went down before sleep and its release never came; the menu stayed open.
        service.receive(.leader, pressed: true, at: 100)
        XCTAssertTrue(model.leader.isOpen)

        model.repairAfterWake()
        XCTAssertFalse(model.leader.isOpen)
        for slot in [HotkeyService.Slot.leader, .launcha, .clipbawd] {
            XCTAssertEqual(registrations[slot], (before[slot] ?? 0) + 1, "\(slot)")
            XCTAssertEqual(service.status(slot), .active, "\(slot)")
        }
        XCTAssertEqual(model.hotkeyStatus, .active)

        // Half a second later: without the repair this press would be ignored as a held repeat.
        service.receive(.leader, pressed: true, at: 100.5)
        XCTAssertTrue(model.leader.isOpen)
    }
}
