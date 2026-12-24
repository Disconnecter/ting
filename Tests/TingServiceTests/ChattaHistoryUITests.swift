import AppKit
import BobukCore
import BobukUI
import Foundation
import SwiftUI
import TingCore
import XCTest
@testable import Ting

/// The Chatta window with saved chats, off screen and with demo data: what it shows and what its
/// buttons do, through the accessibility tree a person's screen reader gets.
@MainActor
final class ChattaHistoryUITests: XCTestCase {
    private var dir: URL!
    private var urlSession: URLSession!
    private var controller: ChattaController!
    private var window: ChromeWindow!
    private let (trip, build) = (UUID(), UUID())

    override func setUp() async throws {
        exposeAccessibility(true)
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ting-chatta-ui-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        OpenAIChatStub.reset()
        urlSession = mockProviderSession()
        let provider = ChattaProvider(kind: .openAICompatible, id: "https://provider.example/gated/v1/chat/completions",
                                      name: "provider.example")
        var history = ChattaHistory()
        history.record([.init(.user, "Plan a weekend in Lviv", attachmentNames: ["map.pdf"]), .init(.assistant, "Start at the opera house.")],
                       in: trip, provider: provider, model: "demo", at: Date().addingTimeInterval(-86_400))
        history.record([.init(.user, "Why does the build fail?"), .init(.assistant, "The linker cannot", isInterrupted: true)],
                       in: build, provider: provider, model: "demo", at: Date())
        let store = ChattaHistoryStore(directory: dir.appendingPathComponent("history"))
        for conversation in history.conversations { try store.save(conversation) }
        try store.saveSelection(build)

        let theme = ThemeStore(defaults: UserDefaults(suiteName: "io.bobuk.ting.tests.history-ui." + UUID().uuidString)!,
                               keys: ThemeStore.tingKeys, defaultAppearance: .dark, defaultPreset: .amber, appliesToApplication: false)
        let folder = dir!
        controller = ChattaController(
            theme: theme, configURL: dir.appendingPathComponent("config.json"),
            microAppsFolderURL: { folder.appendingPathComponent("micro") }, presentsWindow: false, installedAgents: { [.codex] },
            openAIChat: OpenAIChatSession(credentials: FlakyOpenAICredentials(), urlSession: urlSession), historyStore: store)
        controller.configure(settings("gated"))
        controller.open()
        window = controller.prepareWindow()
        await show()
    }

    override func tearDown() async throws {
        await controller.shutdown()
        window.close()
        exposeAccessibility(false)
        urlSession.invalidateAndCancel()
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.appendingPathComponent("history").path)
        try? FileManager.default.removeItem(at: dir)
    }

    private func settings(_ route: String) -> ChattaSettings {
        var settings = ChattaSettings()
        settings.chatProvider = .openAICompatible
        settings.openAICompatible = .init(baseURL: "https://provider.example/\(route)/v1", model: "demo")
        return settings
    }

    // MARK: - Reading the window

    /// SwiftUI builds its accessibility tree only for an assistive app; this asks for it in this
    /// process, without the system's Accessibility permission.
    private func exposeAccessibility(_ on: Bool) {
        NSApplication.shared.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: on),
                                     with: "AXEnhancedUserInterface")
    }

    private struct Node {
        let element: NSObject
        let role: String
        let text: String
        let isSelected: Bool
    }

    private func nodes() -> [Node] {
        var found: [Node] = []
        // SwiftUI's nodes answer the accessibility selectors without declaring the protocol.
        func value(_ element: NSObject, _ key: String) -> Any? {
            element.responds(to: NSSelectorFromString(key)) ? element.value(forKey: key) : nil
        }
        func visit(_ element: NSObject, depth: Int) {
            guard depth < 60 else { return }
            let texts = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].compactMap { value(element, $0) as? String }
            let selected = element.responds(to: NSSelectorFromString("isAccessibilitySelected"))
                && element.value(forKey: "accessibilitySelected") as? Bool == true
            found.append(Node(element: element, role: value(element, "accessibilityRole") as? String ?? "",
                              text: texts.filter { !$0.isEmpty }.joined(separator: " "), isSelected: selected))
            for case let child as NSObject in value(element, "accessibilityChildren") as? [Any] ?? [] { visit(child, depth: depth + 1) }
        }
        if let content = window.contentView { visit(content, depth: 0) }
        return found
    }

    /// Lets SwiftUI take the last change.
    private func show() async {
        for _ in 0..<4 {
            window.contentView?.layoutSubtreeIfNeeded()
            window.contentView?.displayIfNeeded()
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    private func shows(_ text: String) -> Bool { nodes().contains { $0.text.contains(text) } }

    private func press(_ label: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let button = try XCTUnwrap(nodes().last { $0.role == "AXButton" && $0.text.hasPrefix(label) },
                                   "no button \(label): \(nodes().map(\.text))", file: file, line: line)
        button.element.perform(NSSelectorFromString("accessibilityPerformPress"))
        await show()
    }

    /// `BOBUKKIT_PREVIEW_DIR` gets a picture of each state.
    private func picture(_ name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["BOBUKKIT_PREVIEW_DIR"], let content = window.contentView else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent(name + ".png"))
    }

    // MARK: - Tests

    func testSidebarShowsSearchesAndOpensChats() async throws {
        XCTAssertFalse(window.isVisible)
        let row = try XCTUnwrap(nodes().first { $0.role == "AXButton" && $0.text.contains("Why does the build fail?") })
        XCTAssertTrue(row.isSelected)
        XCTAssertTrue(row.text.contains("The linker cannot") && row.text.contains("Interrupted"), row.text)
        XCTAssertTrue(row.text.contains(ChattaHistory.activityLabel(Date()).prefix(2)), row.text)
        let other = try XCTUnwrap(nodes().first { $0.role == "AXButton" && $0.text.contains("Plan a weekend") })
        XCTAssertTrue(other.text.contains("Yesterday") && !other.isSelected && !other.text.contains("Interrupted"), other.text)
        try picture("1-history")

        // Search keeps the open chat open.
        controller.archive.searchText = "OPERA"
        await show()
        XCTAssertFalse(nodes().contains { $0.role == "AXButton" && $0.text.contains("Why does the build fail?") })
        controller.archive.searchText = "nothing like it"
        await show()
        XCTAssertTrue(shows("No chat contains"))
        controller.archive.searchText = ""
        await show()

        try await press("Plan a weekend")
        XCTAssertEqual(controller.archive.history.selectedID, trip)
        XCTAssertTrue(shows("Attachments are not saved"))
        XCTAssertTrue(OpenAIChatStub.requests.isEmpty)
        try picture("2-reopened")
        try await press("New Chat")
        XCTAssertNil(controller.archive.history.selectedID)
        XCTAssertFalse(nodes().contains { $0.isSelected && $0.text.contains("Plan a weekend") })

        // The sidebar takes its width with it; Configure Ting has none.
        let width = window.frame.width
        try await press("Hide Chats")
        XCTAssertEqual(window.frame.width, width - ChattaHistoryView.width, accuracy: 1)
        XCTAssertFalse(shows("Plan a weekend"))
        try await press("Show Chats")
        XCTAssertEqual(window.frame.width, width, accuracy: 1)
        XCTAssertTrue(shows("Plan a weekend"))
        try await press("Configure Ting")
        XCTAssertFalse(shows("Plan a weekend"))
    }

    func testRenameAndDeleteAskAndChangeOneChat() async throws {
        controller.archive.beginRename(trip)
        await show()
        XCTAssertTrue(nodes().contains { $0.role == "AXTextField" && $0.text.contains("Plan a weekend") })
        try picture("3-rename")
        controller.archive.renameText = "Lviv"
        controller.archive.endRename(save: true)
        await show()
        XCTAssertTrue(shows("Lviv"))

        controller.requestDelete(build)
        await show()
        XCTAssertTrue(shows("Delete “Why does the build fail?”?"))
        try picture("4-delete")
        try await press("Cancel")
        XCTAssertEqual(controller.archive.history.conversations.count, 2)
        controller.requestDelete(build)
        await show()
        try await press("Delete")
        XCTAssertEqual(controller.archive.history.conversations.map(\.title), ["Lviv"])
        XCTAssertNil(controller.archive.history.selectedID)
        XCTAssertFalse(shows("Why does the build fail?"))
    }

    func testReplyConsentAndErrorPrompts() async throws {
        // A reply in progress: stay, or stop and switch.
        controller.openAIChat.draft = "Tell me more"
        controller.sendDraft()
        await waitUntil { !self.controller.openAIChat.partialReply.isEmpty }
        await show()
        XCTAssertTrue(shows("Replying…"))
        try await press("Plan a weekend")
        XCTAssertTrue(shows("A reply is still arriving"))
        try picture("5-stay-or-switch")
        try await press("Stay")
        XCTAssertEqual(controller.archive.history.selectedID, build)
        try await press("Plan a weekend")
        try await press("Stop and Switch")
        XCTAssertEqual(controller.archive.history.selectedID, trip)
        XCTAssertEqual(controller.archive.history[build]?.messages.count, 4)

        // Another address: the chat is there to read, the composer is not.
        controller.configure(settings("json"))
        await show()
        XCTAssertTrue(shows("Send this chat to https://provider.example/json/v1?"), "the same server, another address")
        XCTAssertTrue(shows("It was with https://provider.example/gated/v1."))
        XCTAssertTrue(shows("Start at the opera house."))
        XCTAssertFalse(nodes().contains { $0.role == "AXTextArea" && $0.text.contains("Message") })
        try picture("6-consent")
        try await press("Continue with https://provider.example/json/v1")
        XCTAssertFalse(shows("Send this chat to"))
        XCTAssertNil(controller.consentRequest)

        // A write that fails says so, with a way to try again.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.appendingPathComponent("history").path)
        controller.openConversation(build)
        await show()
        XCTAssertTrue(shows("Ting could not save this chat"))
        try picture("7-save-error")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.appendingPathComponent("history").path)
        try await press("Try Again")
        XCTAssertFalse(shows("Ting could not save this chat"))
    }
}
