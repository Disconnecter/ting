import Foundation
import XCTest
@testable import Ting
@testable import TingCore

@MainActor private final class ShortcutTestOpener: LaunchaOpening {
    var outcome: LaunchOutcome = .opened
    var ran: [String] = []
    func openApp(at url: URL, name: String) async -> LaunchOutcome { .opened }
    func openFile(_ url: URL, name: String) async -> LaunchOutcome { .opened }
    func runShortcut(id: String, name: String) async -> LaunchOutcome { ran.append(id); return outcome }
    func reveal(_ url: URL) -> LaunchOutcome { .revealed }
}

@MainActor final class LaunchaShortcutsTests: XCTestCase {
    private var root: URL!
    private let standUp = AppleShortcut(id: "59F5C79E-C0BD-4AB9-A15A-41F2EA4F263D", name: "stand up")

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ting-shortcuts-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func model(_ opener: ShortcutTestOpener, enabled: Bool = true,
                       shortcuts: @escaping @Sendable () async -> [AppleShortcut]) -> LaunchaModel {
        let home = root!
        let model = LaunchaModel(opener: opener, historyStore: LaunchaHistoryStore(url: home.appendingPathComponent("history.json")),
                            consent: LaunchaConsentStore(url: home.appendingPathComponent("consent.json")),
                            home: home, shortcuts: shortcuts, makeServices: { policy in
            LaunchaModel.Services(index: LaunchaAppIndex(home: home, protectedFolders: policy, roots: []),
                                  spotlight: LaunchaSpotlight(home: home, protectedFolders: policy, debounce: .zero) { _ in [] })
        })
        model.shortcutsEnabled = enabled
        return model
    }

    private func waitForRows(_ model: LaunchaModel, _ done: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !done(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    }

    func testFindsAShortcutByNameAndRunsItByIdentifier() async throws {
        let shortcut = standUp
        let opener = ShortcutTestOpener()
        let model = model(opener, shortcuts: { [shortcut] })
        model.open()
        model.query = "stand"
        try await waitForRows(model) { model.rows.contains(where: \.isShortcut) }
        XCTAssertEqual(model.selectedRow?.id, shortcut.candidate.id)
        XCTAssertEqual(model.selectedRow?.detail, "Shortcut")
        let outcome = await model.activateSelection()
        XCTAssertEqual(outcome, .opened)
        XCTAssertEqual(opener.ran, [shortcut.id])
        let snapshot = await model.historyStore.load()
        XCTAssertEqual(snapshot.history.entries[shortcut.candidate.id]?.events.count, 1)
    }

    func testCommandReturnDoesNotRunAShortcut() async throws {
        let shortcut = standUp
        let opener = ShortcutTestOpener()
        let model = model(opener, shortcuts: { [shortcut] })
        model.open()
        model.query = "stand"
        try await waitForRows(model) { model.rows.contains(where: \.isShortcut) }
        var closeRequests = 0
        model.onRequestClose = { closeRequests += 1 }
        XCTAssertEqual(model.selectedRow?.id, shortcut.candidate.id)
        XCTAssertNil(model.selectedRow?.revealURL)

        let result = await model.activateSelection(reveal: true)
        XCTAssertNil(result)
        XCTAssertTrue(opener.ran.isEmpty)
        XCTAssertTrue(model.isOpen)
        XCTAssertEqual(model.selectedRow?.id, shortcut.candidate.id)
        XCTAssertEqual(closeRequests, 0)
    }

    func testOffNeverListsShortcutsAndTurningOffDropsThem() async throws {
        let shortcut = standUp
        let calls = Calls()
        let model = model(ShortcutTestOpener(), enabled: false, shortcuts: { await calls.add(); return [shortcut] })
        model.open()
        model.query = "stand"
        try await Task.sleep(for: .milliseconds(50))
        let none = await calls.count
        XCTAssertEqual(none, 0)
        XCTAssertFalse(model.rows.contains(where: \.isShortcut))
        model.shortcutsEnabled = true
        try await waitForRows(model) { model.rows.contains(where: \.isShortcut) }
        XCTAssertTrue(model.rows.contains(where: \.isShortcut))
        model.shortcutsEnabled = false
        XCTAssertFalse(model.rows.contains(where: \.isShortcut))
    }
}

private actor Calls {
    private(set) var count = 0
    func add() { count += 1 }
}
