import AppKit
import TingCore
import XCTest
@testable import Ting

@MainActor
final class LeaderSpaceTests: XCTestCase {
    func testSpaceSwitchClosesLeaderSoTheNextPressOpensIt() async {
        let controller = LeaderController(presentsWindow: false)
        controller.configure(Config())
        controller.leaderPressed(at: 1)
        controller.leaderReleased()
        XCTAssertTrue(controller.isOpen)

        let workspace = NSWorkspace.shared
        workspace.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: workspace)
        XCTAssertFalse(controller.isOpen, "The leader must not stay logically open after a Space switch")

        controller.leaderPressed(at: 2)
        XCTAssertTrue(controller.isOpen, "The first press in the new Space should open the menu, not close the old one")
    }
}
