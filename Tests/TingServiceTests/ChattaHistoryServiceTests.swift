import AppKit
import BobukCore
import BobukTestSupport
@testable import BobukUI
import Foundation
import TingCore
import XCTest
@testable import Ting

/// Saved Chatta conversations against a fake ACP agent and the mock API server. Everything lives in
/// a temporary folder; no real agent, account, Keychain or network.
@MainActor
final class ChattaHistoryServiceTests: XCTestCase {
    private var dir: URL!
    private var urlSession: URLSession!
    private var clock = Date(timeIntervalSince1970: 1_790_000_000)

    override func setUp() async throws {
        _ = NSApplication.shared
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ting-chatta-history-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        OpenAIChatStub.reset()
        urlSession = mockProviderSession()
    }

    override func tearDown() async throws {
        urlSession.invalidateAndCancel()
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: historyFolder.path)
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: - Fixtures

    private var historyFolder: URL {
        ChattaHistoryStore.defaultDirectory(environment: ["TING_CONFIG": dir.appendingPathComponent("config.json").path])
    }
    private var agentLog: URL { dir.appendingPathComponent("agent.log") }

    /// Logs every line it gets. Thinks and calls a tool before each answer; SLOW sends a part and
    /// goes on half a second later.
    private var agent: String {
        #"""
        while IFS= read -r line; do
            printf '%s\n' "$line" >> "\#(agentLog.path)"
            id=$(printf '%s\n' "$line" | sed -n 's/.*"id":\([0-9]*\).*/\1/p')
            update='{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"demo","update":'
            case "$line" in
                *'"initialize"'*) printf '%s\n' "{\"jsonrpc\":\"2.0\",\"id\":$id,\"result\":{\"protocolVersion\":1}}" ;;
                *'/new"'*) printf '%s\n' "{\"jsonrpc\":\"2.0\",\"id\":$id,\"result\":{\"sessionId\":\"demo\",\"configOptions\":[]}}" ;;
                *'/prompt"'*)
                    printf '%s\n' "$update"'{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"MARKER-REASONING"}}}}'
                    case "$line" in *TOOL*) printf '%s\n' "$update"'{"sessionUpdate":"tool_call","title":"MARKER-TOOL","status":"in_progress"}}}' ;; esac
                    case "$line" in *SLOW*)
                        printf '%s\n' "$update"'{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Partial "}}}}'
                        sleep 0.5
                        printf '%s\n' "$update"'{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"MARKER-LATE"}}}}' ;;
                    *) printf '%s\n' "$update"'{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Ack"}}}}' ;; esac
                    printf '%s\n' "{\"jsonrpc\":\"2.0\",\"id\":$id,\"result\":{\"stopReason\":\"end_turn\"}}" ;;
            esac
        done
        """#
    }

    private func makeController(credentials: FlakyOpenAICredentials = .init(), agentID: ACPAgentPreset = .codex,
                                keepsHistory: Bool = true, onForget: (() -> Void)? = nil) -> ChattaController {
        let theme = ThemeStore(defaults: UserDefaults(suiteName: "io.bobuk.ting.tests.history." + UUID().uuidString)!,
                               keys: ThemeStore.tingKeys, defaultAppearance: .dark, defaultPreset: .amber, appliesToApplication: false)
        let script = agent
        let folder = dir!
        let controller = ChattaController(
            theme: theme, configURL: dir.appendingPathComponent("config.json"),
            microAppsFolderURL: { folder.appendingPathComponent("micro") }, presentsWindow: false,
            setupPromptProvider: { "SETUP" }, installedAgents: { [agentID] },
            customClientFactory: { _, _, _, access in
                ACPClient(launch: .init(executable: URL(fileURLWithPath: "/bin/bash"), arguments: ["-c", script], directory: folder,
                                        environment: ["PATH": "/usr/bin:/bin"], clientName: "ting-test",
                                        isolation: .unrestricted, access: access),
                          requestTimeout: .seconds(5))
            },
            openAIChat: OpenAIChatSession(credentials: credentials, urlSession: urlSession),
            historyStore: ChattaHistoryStore(directory: historyFolder),
            keepsHistory: keepsHistory, onForget: onForget,
            now: { [unowned self] in clock.addTimeInterval(60); return clock })
        controller.streamSaveInterval = .milliseconds(20)
        return controller
    }

    private func api(_ route: String, model: String = "test-model") -> ChattaSettings {
        var settings = ChattaSettings()
        settings.chatProvider = .openAICompatible
        settings.openAICompatible = .init(baseURL: "https://provider.example/\(route)/v1", model: model)
        return settings
    }

    /// The text of every `session/prompt` the agent got.
    private func prompts() throws -> [String] {
        try agentRequests().compactMap { request in
            let blocks = (request["params"] as? [String: Any])?["prompt"] as? [[String: Any]]
            return blocks?.first?["text"] as? String
        }
    }

    private func agentRequests() throws -> [[String: Any]] {
        let log = (try? String(contentsOf: agentLog, encoding: .utf8)) ?? ""
        return try log.split(separator: "\n").compactMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }

    private func requestTexts(_ index: Int) throws -> [String] {
        let body = try XCTUnwrap(OpenAIChatStub.requests[index].body)
        let messages = (try JSONSerialization.jsonObject(with: body) as? [String: Any])?["messages"] as? [[String: String]]
        return try XCTUnwrap(messages).map { $0["content"] ?? "" }
    }

    private func ask(_ text: String, _ controller: ChattaController) async {
        await waitUntil { controller.session.phase != .connecting }
        if controller.usesOpenAIChat { controller.openAIChat.draft = text } else { controller.session.draft = text }
        controller.sendDraft()
        XCTAssertTrue(controller.isReplying)
        await waitUntil { !controller.isReplying }
        await settle()
    }

    /// Lets the controller see the last change of a session.
    private func settle() async { try? await Task.sleep(for: .milliseconds(60)) }

    private func saved() throws -> ChattaHistory { try ChattaHistoryStore(directory: historyFolder).load().history }

    private func texts(_ conversation: ChattaConversation?) -> [String] { conversation?.messages.map(\.text) ?? [] }

    /// Every byte in the history folder.
    private func archiveText() throws -> String {
        try FileManager.default.contentsOfDirectory(at: historyFolder, includingPropertiesForKeys: nil)
            .map { String(decoding: try Data(contentsOf: $0), as: UTF8.self) }.joined(separator: "\n")
    }

    // MARK: - ACP

    func testACPResumesOnlyTheSelectedConversationAfterARestart() async throws {
        let first = makeController()
        first.open()
        await ask("Alpha question", first)
        let a = try XCTUnwrap(first.archive.history.selectedID)
        await ask("Alpha second", first)
        // A live session knows the earlier turn: it gets the new text only.
        XCTAssertEqual(try prompts(), ["Alpha question", "Alpha second"])
        first.newChat()
        XCTAssertNil(first.archive.history.selectedID)
        XCTAssertEqual(try saved().conversations.count, 1, "an empty chat is not saved")
        await ask("Beta question", first)
        XCTAssertEqual(try prompts().last, "Beta question")
        await first.shutdown()

        // Restart: the last chat (B) opens. Search, B → A and back send nothing and start no agent.
        let before = try agentRequests().count
        let second = makeController()
        second.open(autoConnect: false)
        XCTAssertEqual(second.archive.history.conversations.map(\.title), ["Beta question", "Alpha question"])
        XCTAssertEqual(second.session.messages.map(\.text), ["Beta question", "Ack"])
        second.archive.searchText = "ALPHA"
        XCTAssertEqual(second.archive.rows.map(\.id), [a])
        second.openConversation(a)
        XCTAssertEqual(second.session.messages.map(\.text), ["Alpha question", "Ack", "Alpha second", "Ack"])
        XCTAssertEqual(second.session.phase, .disconnected)
        XCTAssertNil(second.consentRequest)
        await settle()
        XCTAssertEqual(try agentRequests().count, before)
        XCTAssertEqual(second.archive.history.conversations.last?.id, a, "reading a chat is not activity")

        // The first prompt carries A once, in order; the next one of the live session does not.
        await ask("Alpha third", second)
        let resumed = try XCTUnwrap(try prompts().last)
        let parts = resumed.components(separatedBy: "Alpha")
        XCTAssertEqual(parts.count, 4, resumed)
        XCTAssertTrue(resumed.contains("User: Alpha question\n\nAssistant: Ack\n\nUser: Alpha second\n\nAssistant: Ack\n\n"), resumed)
        XCTAssertTrue(resumed.hasSuffix("Alpha third"))
        XCTAssertFalse(resumed.contains("Beta"))
        await ask("Alpha fourth", second)
        XCTAssertEqual(try prompts().last, "Alpha fourth")
        let history = try saved()
        XCTAssertEqual(texts(history[a]).count, 8)
        XCTAssertEqual(history.conversations.first?.id, a)
        XCTAssertEqual(history.selectedID, a)
        XCTAssertEqual(history[a]?.provider, .init(kind: .acp, id: "codex", name: "Codex"))
        await second.shutdown()
    }

    func testIdleReconnectSendsTheEarlierTurnsOnceAndDisconnectKeepsTheChat() async throws {
        let controller = makeController()
        controller.open()
        controller.session.idleTimeout = .milliseconds(80)
        await ask("Before the pause", controller)
        await waitUntil { controller.session.disconnectedForInactivity }
        controller.session.idleTimeout = nil
        await ask("After the pause", controller)
        let prompt = try XCTUnwrap(try prompts().last)
        XCTAssertTrue(prompt.contains("User: Before the pause\n\nAssistant: Ack"), prompt)
        await ask("Still connected", controller)
        XCTAssertEqual(try prompts().last, "Still connected")

        // The kit's Disconnect clears its own transcript: that is not a deletion.
        controller.session.disconnect()
        await waitUntil { !controller.session.messages.isEmpty }
        XCTAssertEqual(controller.session.messages.count, 6)
        XCTAssertEqual(controller.session.phase, .disconnected)
        XCTAssertEqual(try saved().conversations.map(\.messages.count), [6])
        await controller.shutdown()
    }

    func testAnotherAgentNeedsConsentAndRefusalSendsNoHistory() async throws {
        let controller = makeController()
        controller.open()
        await ask("For Codex only", controller)
        let id = try XCTUnwrap(controller.archive.history.selectedID)

        // As the kit's menu does it: disconnect, then the new agent.
        controller.session.disconnect()
        controller.selectedAgent = .gemini
        controller.agentSelectionChanged()
        XCTAssertEqual(controller.consentRequest?.from?.name, "Codex")
        XCTAssertEqual(controller.consentRequest?.to.id, "gemini")
        let before = try agentRequests().count
        controller.session.draft = "Leak it"
        controller.sendDraft()
        await settle()
        XCTAssertFalse(controller.isReplying)
        XCTAssertFalse(controller.actionState.canSend)
        XCTAssertEqual(try agentRequests().count, before, "nothing is sent before the answer")

        // Back to the first agent: no question left.
        controller.returnToPreviousAgent()
        XCTAssertNil(controller.consentRequest)
        XCTAssertEqual(controller.selectedAgent, .codex)
        controller.session.disconnect()
        controller.selectedAgent = .gemini
        controller.agentSelectionChanged()

        // Refused: a blank chat, and the new agent sees only what is asked there.
        controller.declineHistory()
        XCTAssertNil(controller.archive.history.selectedID)
        await ask("Fresh start", controller)
        XCTAssertEqual(try prompts().last, "Fresh start")
        XCTAssertEqual(try saved()[id]?.provider?.id, "codex")

        // Agreed: the history goes with the next question, and the record names the new agent.
        controller.openConversation(id)
        XCTAssertNotNil(controller.consentRequest)
        controller.approveHistory()
        XCTAssertNil(controller.consentRequest)
        await waitUntil { controller.session.phase == .ready }
        await ask("Now for both", controller)
        XCTAssertTrue(try XCTUnwrap(try prompts().last).contains("User: For Codex only"))
        XCTAssertEqual(try saved()[id]?.provider?.id, "gemini")
        await controller.shutdown()
    }

    func testStopAndSwitchKeepsThePartialReplyAndDropsLateText() async throws {
        let controller = makeController()
        controller.open()
        await waitUntil { controller.session.phase == .ready }
        controller.session.draft = "SLOW question"
        controller.sendDraft()
        await waitUntil { controller.session.messages.last?.text == "Partial " }
        await waitUntil { (try? self.saved().conversations.first?.messages.last?.text) == "Partial " }
        XCTAssertEqual(try saved().conversations.first?.isInterrupted, true, "a crash now leaves an interrupted reply")

        // Stay: the reply goes on. Then switch.
        controller.newChat()
        XCTAssertEqual(controller.confirmation, .stopReply(.newChat))
        controller.cancelConfirmation()
        XCTAssertTrue(controller.isReplying)
        let a = try XCTUnwrap(controller.archive.history.selectedID)
        controller.newChat()
        controller.confirm()
        XCTAssertNil(controller.archive.history.selectedID)
        XCTAssertTrue(controller.session.messages.isEmpty)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertTrue(controller.session.messages.isEmpty)
        XCTAssertEqual(texts(try saved()[a]), ["SLOW question", "Partial "])
        XCTAssertFalse(try archiveText().contains("MARKER-LATE"))

        // Deleting an open chat in the middle of a reply does not bring it back.
        await waitUntil { controller.session.phase == .ready }
        controller.session.draft = "SLOW again"
        controller.sendDraft()
        await waitUntil { controller.archive.history.selectedID != nil && controller.session.messages.last?.text == "Partial " }
        let b = try XCTUnwrap(controller.archive.history.selectedID)
        controller.requestDelete(b)
        controller.cancelConfirmation()
        XCTAssertNotNil(controller.archive.history[b])
        controller.requestDelete(b)
        controller.confirm()
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(try saved().conversations.map(\.id), [a])
        XCTAssertNil(try saved().selectedID)
        XCTAssertTrue(controller.session.messages.isEmpty)
        await controller.shutdown()
    }

    /// Saves a chat whose last question got no answer, as the selected one.
    private func saveUnanswered(_ question: String) throws -> UUID {
        let id = UUID()
        var history = ChattaHistory()
        history.record([ChattaMessage(.user, "Earlier"), ChattaMessage(.assistant, "Ack"), ChattaMessage(.user, question)],
                       in: id, provider: .init(kind: .acp, id: "codex", name: "Codex"), model: nil, at: clock)
        let store = ChattaHistoryStore(directory: historyFolder)
        try store.save(try XCTUnwrap(history[id]))
        try store.saveSelection(id)
        return id
    }

    func testConnectingARestoredUnansweredQuestionIsNotAReply() async throws {
        let id = try saveUnanswered("Never answered")
        let controller = makeController()
        controller.open()
        XCTAssertEqual(controller.session.phase, .connecting)
        XCTAssertEqual(controller.session.messages.last?.text, "Never answered")
        XCTAssertFalse(controller.isReplying)
        controller.newChat()
        XCTAssertNil(controller.confirmation)
        XCTAssertNil(controller.archive.history.selectedID)
        XCTAssertTrue(controller.session.messages.isEmpty)

        // Another chat opens at once too, while the agent of this one connects.
        controller.openConversation(id)
        controller.session.connect()
        XCTAssertEqual(controller.session.phase, .connecting)
        XCTAssertFalse(controller.isReplying)
        await waitUntil { controller.session.phase == .ready }
        XCTAssertFalse(controller.isReplying)
        XCTAssertEqual(try prompts(), [], "connecting sends nothing")

        let other = try saveUnanswered("Another one")
        let second = makeController()
        second.open()
        XCTAssertEqual(second.archive.history.selectedID, other)
        XCTAssertEqual(second.session.phase, .connecting)
        second.openConversation(id)
        XCTAssertNil(second.confirmation)
        XCTAssertEqual(second.archive.history.selectedID, id)
        await controller.shutdown()
        await second.shutdown()
    }

    func testAQuestionSentWithoutAnAgentIsAReplyWhileItConnects() async throws {
        _ = try saveUnanswered("Never answered")
        let controller = makeController()
        controller.open(autoConnect: false)
        XCTAssertFalse(controller.isReplying)

        // The kit's view sends through its session, not through `sendDraft()`.
        controller.session.draft = "Really sent"
        controller.session.send()
        XCTAssertEqual(controller.session.phase, .connecting)
        XCTAssertTrue(controller.isReplying)
        controller.newChat()
        XCTAssertEqual(controller.confirmation, .stopReply(.newChat))
        controller.cancelConfirmation()
        await waitUntil { !controller.isReplying }
        XCTAssertEqual(controller.session.messages.last?.text, "Ack")
        XCTAssertTrue(try XCTUnwrap(try prompts().last).hasSuffix("Really sent"))
        await controller.shutdown()

        // Regenerate sends a restored question again: the same message, now really on its way.
        _ = try saveUnanswered("Asked again")
        let second = makeController()
        second.open(autoConnect: false)
        second.session.regenerate()
        XCTAssertEqual(second.session.phase, .connecting)
        XCTAssertTrue(second.isReplying)
        await waitUntil { !second.isReplying }
        XCTAssertTrue(try XCTUnwrap(try prompts().last).hasSuffix("Asked again"))
        await second.shutdown()
    }

    func testAllowingToolsRepeatsTheQuestionAsAReply() async throws {
        let controller = makeController()
        controller.open()
        await ask("Use the TOOL", controller)
        XCTAssertNotNil(controller.session.pendingToolApproval)
        XCTAssertFalse(controller.isReplying)
        controller.session.resolveToolApproval(.allowForSession)
        XCTAssertEqual(controller.session.phase, .connecting)
        XCTAssertTrue(controller.isReplying)
        await waitUntil { !controller.isReplying }
        XCTAssertEqual(controller.session.messages.map(\.text), ["Use the TOOL", "Ack"])
        await controller.shutdown()
    }

    func testATooLargeQuestionLeavesNoReplyForTheNextConnect() async throws {
        _ = try saveUnanswered("Never answered")
        let controller = makeController()
        controller.open(autoConnect: false)
        controller.session.draft = String(repeating: "x", count: ACPClient.maxPromptBytes + 1)
        controller.session.send()
        XCTAssertEqual(controller.session.phase, .disconnected)
        controller.session.connect()
        XCTAssertEqual(controller.session.phase, .connecting)
        XCTAssertFalse(controller.isReplying)
        await controller.shutdown()
    }

    func testLongConversationWarnsAndStaysWhole() async throws {
        let id = UUID()
        var history = ChattaHistory()
        let messages = (0..<60).flatMap { [ChattaMessage(.user, "Q\($0) " + String(repeating: "q", count: 500)),
                                           ChattaMessage(.assistant, "A\($0) " + String(repeating: "a", count: 500))] }
        history.record(messages, in: id, provider: .init(kind: .acp, id: "codex", name: "Codex"), model: nil, at: clock)
        let store = ChattaHistoryStore(directory: historyFolder)
        try store.save(try XCTUnwrap(history[id]))
        try store.saveSelection(id)
        let controller = makeController()
        controller.open()
        XCTAssertEqual(controller.contextLimit?.total, 120, "the warning comes before the question")
        await ask("Go on", controller)
        let prompt = try XCTUnwrap(try prompts().last)
        XCTAssertLessThanOrEqual(prompt.utf8.count, ACPClient.maxPromptBytes)
        XCTAssertTrue(prompt.contains("A59 ") && !prompt.contains("Q0 "))
        XCTAssertLessThan(try XCTUnwrap(controller.contextLimit?.included), 120)
        XCTAssertEqual(try saved()[id]?.messages.count, 122)
        XCTAssertEqual(try saved()[id]?.messages.prefix(120).map(\.text), messages.map(\.text))
        await controller.shutdown()

        // The same for an API address, with its own limit.
        let direct = makeController()
        direct.openAIChat.maxContextBytes = 4000
        direct.configure(api("completed"))
        direct.open()
        direct.approveHistory()
        XCTAssertEqual(direct.contextLimit?.total, 122)
        await ask("Shorter", direct)
        XCTAssertLessThan(try requestTexts(0).joined().utf8.count, 4000)
        XCTAssertEqual(try saved()[id]?.messages.count, 124)
        await direct.shutdown()
    }

    // MARK: - API

    func testAPIResumesAfterARestartAndAsksForAnotherAddress() async throws {
        let first = makeController()
        first.configure(api("completed"))
        first.open()
        await ask("Alpha one", first)
        let a = try XCTUnwrap(first.archive.history.selectedID)
        first.newChat()
        await ask("Beta one", first)
        XCTAssertEqual(try requestTexts(1), ["Beta one"])
        first.openConversation(a)
        XCTAssertEqual(OpenAIChatStub.requests.count, 2, "browsing sends nothing")
        await first.shutdown()

        let second = makeController()
        second.configure(api("completed", model: "other-model"))
        second.open()
        XCTAssertEqual(second.openAIChat.transcript.map(\.text), ["Alpha one", OpenAIChatStub.completedMarkdown])
        XCTAssertNil(second.consentRequest, "the same address, another model")
        await ask("Alpha two", second)
        XCTAssertEqual(try requestTexts(2), ["Alpha one", OpenAIChatStub.completedMarkdown, "Alpha two"])
        XCTAssertEqual(try saved()[a]?.model, "other-model")
        XCTAssertEqual(try saved()[a]?.provider?.id, "https://provider.example/completed/v1/chat/completions")

        // Another address in Settings: the chat stays open, and nothing goes there without consent.
        second.configure(api("json"))
        XCTAssertEqual(second.archive.history.selectedID, a)
        XCTAssertEqual(second.consentRequest?.to.id, "https://provider.example/json/v1/chat/completions")
        second.openAIChat.draft = "Leak"
        second.sendDraft()
        XCTAssertEqual(OpenAIChatStub.requests.count, 3)
        second.declineHistory()
        await ask("Fresh", second)
        XCTAssertEqual(try requestTexts(3), ["Fresh"])
        second.openConversation(a)
        second.approveHistory()
        await ask("Alpha three", second)
        XCTAssertEqual(try requestTexts(4).count, 5)
        XCTAssertEqual(OpenAIChatStub.requests[4].url.path, "/json/v1/chat/completions")
        // From an API to an agent: the same question.
        second.configure(ChattaSettings())
        XCTAssertEqual(second.consentRequest?.to.kind, .acp)
        XCTAssertEqual(try prompts(), [])
        await second.shutdown()
    }

    func testAPIStopSwitchFailureAndRecall() async throws {
        let controller = makeController()
        controller.configure(api("gated"))
        controller.open()
        let chat = controller.openAIChat
        chat.draft = "First"
        controller.sendDraft()
        await waitUntil { chat.partialReply == OpenAIChatStub.streamedMarkdown[0] }
        let a = try XCTUnwrap(controller.archive.history.selectedID)
        controller.newChat()
        XCTAssertEqual(controller.confirmation, .stopReply(.newChat))
        controller.confirm()
        // The rest of the stream arrives in the new chat's time: it belongs to nobody.
        OpenAIChatStub.openGate()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(chat.transcript.isEmpty)
        XCTAssertEqual(texts(try saved()[a]), ["First", OpenAIChatStub.streamedMarkdown[0]])
        XCTAssertEqual(try saved()[a]?.isInterrupted, true)

        // ↑ still recalls prompts of this window, in any chat.
        XCTAssertTrue(chat.recallPreviousPrompt())
        XCTAssertEqual(chat.draft, "First")
        XCTAssertTrue(chat.recallNextPrompt())
        XCTAssertEqual(chat.draft, "")

        // An unsent draft waits in its own chat.
        chat.draft = "Unsent"
        controller.openConversation(a)
        XCTAssertEqual(chat.draft, "")
        XCTAssertEqual(chat.transcript.last?.interrupted, true)
        chat.draft = "For A"
        controller.newChat()
        XCTAssertEqual(chat.draft, "")
        controller.openConversation(a)
        XCTAssertEqual(chat.draft, "For A")

        // A failed question is saved; sent again, it is one turn for the server and in the record.
        controller.newChat()
        controller.configure(api("refused"))
        await ask("Try this", controller)
        XCTAssertNotNil(chat.error)
        XCTAssertEqual(chat.draft, "Try this")
        let failed = try XCTUnwrap(controller.archive.history.selectedID)
        XCTAssertEqual(texts(try saved()[failed]), ["Try this"])
        XCTAssertEqual(try saved()[failed]?.isInterrupted, true)
        controller.openConversation(a)
        controller.declineHistory()
        controller.openConversation(failed)
        XCTAssertEqual(chat.transcript.map(\.text), ["Try this"])
        XCTAssertEqual(chat.draft, "")
        controller.configure(api("completed"))
        controller.approveHistory()
        await ask("Try this", controller)
        XCTAssertEqual(try requestTexts(OpenAIChatStub.requests.count - 1), ["Try this"])
        XCTAssertEqual(texts(try saved()[failed]), ["Try this", OpenAIChatStub.completedMarkdown])
        await controller.shutdown()
    }

    /// Settings › Chatta over the real save and remove paths, with the history on disk.
    private func makeModel(route: String, key: String, credentials: FlakyOpenAICredentials = .init()) throws -> AppModel {
        let model = AppModel(presentsWindows: false, store: ConfigStore(url: dir.appendingPathComponent("config.json")),
                             openAIChat: OpenAIChatSession(credentials: credentials, urlSession: urlSession),
                             chattaHistory: ChattaHistoryStore(directory: historyFolder))
        model.reload()
        model.update { $0.chatta.chatProvider = .openAICompatible }
        try model.saveOpenAIConnection(baseURL: address(route), model: "test-model", apiKey: key)
        model.chatta.open()
        return model
    }

    private func address(_ route: String) -> String { "https://provider.example/\(route)/v1" }

    func testReplacingOrRemovingTheKeyKeepsTheOpenChat() async throws {
        let oldKey = "sk-MARKER-OLD-0123456789", newKey = "sk-MARKER-NEW-0123456789"
        OpenAIChatStub.setScript([OpenAIChatStub.textReply("Your key is \(oldKey)."), OpenAIChatStub.textReply("Second"),
                                  OpenAIChatStub.textReply("Third")])
        let model = try makeModel(route: "script", key: oldKey)
        let controller = model.chatta
        await ask("One", controller)
        let id = try XCTUnwrap(controller.archive.history.selectedID)

        // The same address with a new key: the chat and the unsent draft stay, and go with the next question.
        controller.openAIChat.draft = "Unsent"
        try model.saveOpenAIConnection(baseURL: address("script"), model: "test-model", apiKey: newKey)
        XCTAssertEqual(controller.openAIChat.transcript.map(\.text).first, "One")
        XCTAssertEqual(controller.openAIChat.draft, "Unsent")
        XCTAssertNil(controller.consentRequest)
        await ask("Two", controller)
        XCTAssertEqual(try requestTexts(1).count, 3)
        XCTAssertEqual(try requestTexts(1).last, "Two")
        XCTAssertEqual(texts(try saved()[id]), ["One", "Your key is [API key removed].", "Two", "Second"])

        // Without a key: the same.
        try model.removeOpenAIKey()
        await ask("Three", controller)
        XCTAssertEqual(try requestTexts(2).count, 5)
        XCTAssertEqual(OpenAIChatStub.requests.map(\.authorization), ["Bearer \(oldKey)", "Bearer \(newKey)", nil])
        XCTAssertEqual(texts(try saved()[id]), ["One", "Your key is [API key removed].", "Two", "Second", "Three", "Third"])
        XCTAssertEqual(try saved().conversations.count, 1)
        XCTAssertFalse(try archiveText().contains("MARKER"), "a key replaced earlier is still removed from the saved text")
        await controller.shutdown()
    }

    func testANewAddressWithANewKeyAsksAndThenGetsTheWholeChat() async throws {
        let model = try makeModel(route: "completed", key: "key-a")
        let controller = model.chatta
        await ask("One", controller)
        let id = try XCTUnwrap(controller.archive.history.selectedID)
        let before = try saved()[id]

        try model.saveOpenAIConnection(baseURL: address("json"), model: "test-model", apiKey: "key-b")
        XCTAssertEqual(controller.consentRequest?.to.id, address("json") + "/chat/completions")
        XCTAssertEqual(controller.openAIChat.transcript.map(\.text), ["One", OpenAIChatStub.completedMarkdown])
        controller.openAIChat.draft = "Leak"
        controller.sendDraft()
        await settle()
        XCTAssertEqual(OpenAIChatStub.requests.count, 1, "nothing is sent before the answer")

        // Refused: the new address gets only the new chat, and the saved one stays as it was.
        controller.declineHistory()
        await ask("Fresh", controller)
        XCTAssertEqual(try requestTexts(1), ["Fresh"])
        XCTAssertEqual(try saved()[id], before)

        // Agreed: the whole chat goes once, in order, also when the key changes after the consent.
        controller.openConversation(id)
        controller.approveHistory()
        try model.saveOpenAIConnection(baseURL: address("json"), model: "test-model", apiKey: "key-c")
        XCTAssertNil(controller.consentRequest)
        await ask("Two", controller)
        XCTAssertEqual(try requestTexts(2), ["One", OpenAIChatStub.completedMarkdown, "Two"])
        XCTAssertEqual(OpenAIChatStub.requests.map(\.authorization), ["Bearer key-a", "Bearer key-b", "Bearer key-c"])
        XCTAssertEqual(texts(try saved()[id]), ["One", OpenAIChatStub.completedMarkdown, "Two", "JSON reply"])
        await controller.shutdown()
    }

    func testChangingTheKeyDuringAReplyKeepsItsPartAndClearsAnOldError() async throws {
        let model = try makeModel(route: "gated", key: "key-a")
        let controller = model.chatta, chat = model.chatta.openAIChat
        chat.draft = "One"
        controller.sendDraft()
        await waitUntil { chat.partialReply == OpenAIChatStub.streamedMarkdown[0] }
        try model.saveOpenAIConnection(baseURL: address("gated"), model: "test-model", apiKey: "key-b")
        XCTAssertFalse(controller.isReplying, "the reply used the old key")
        OpenAIChatStub.openGate()
        try await Task.sleep(for: .milliseconds(150))
        let first = try XCTUnwrap(controller.archive.history.selectedID)
        XCTAssertEqual(texts(try saved()[first]), ["One", OpenAIChatStub.streamedMarkdown[0]])
        XCTAssertEqual(try saved()[first]?.isInterrupted, true)

        // A refused key: the question waits in the composer for the new one.
        controller.newChat()
        try model.saveOpenAIConnection(baseURL: address("auth"), model: "test-model", apiKey: "key-c")
        await ask("Try this", controller)
        XCTAssertNotNil(chat.error)
        try model.saveOpenAIConnection(baseURL: address("auth"), model: "test-model", apiKey: "key-d")
        XCTAssertNil(chat.error)
        XCTAssertEqual(chat.draft, "Try this")
        await settle()
        XCTAssertEqual(texts(try saved().conversations.first), ["Try this"])
        await controller.shutdown()
    }

    // MARK: - Files

    func testSaveErrorsShowAndKeepWhatWasSaved() async throws {
        let controller = makeController()
        controller.configure(api("completed"))
        controller.open()
        await ask("Safe", controller)
        let id = try XCTUnwrap(controller.archive.history.selectedID)
        let committed = try Data(contentsOf: ChattaHistoryStore(directory: historyFolder).url(for: id))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: historyFolder.path)
        await ask("Not written", controller)
        XCTAssertNotNil(controller.archive.saveError)
        XCTAssertEqual(try Data(contentsOf: ChattaHistoryStore(directory: historyFolder).url(for: id)), committed)
        XCTAssertEqual(controller.archive.history[id]?.messages.count, 4, "the text is still in the window")
        controller.requestDelete(id)
        controller.confirm()
        XCTAssertNotNil(controller.archive.problem)
        XCTAssertNotNil(controller.archive.history[id], "a chat that cannot be deleted stays")

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: historyFolder.path)
        controller.archive.retry()
        XCTAssertNil(controller.archive.saveError)
        XCTAssertEqual(try saved()[id]?.messages.count, 4)
        await controller.shutdown()
    }

    func testConfigureTingIsNotArchivedAndChatReturns() async throws {
        let controller = makeController()
        controller.open()
        await ask("A chat", controller)
        let bytes = try archiveText()
        controller.chooseMode(.configure)
        await waitUntil { controller.session.phase == .ready }
        controller.session.draft = "Bind a key"
        controller.sendDraft()
        await waitUntil { controller.session.lastReply == "Ack" }
        await settle()
        XCTAssertEqual(try prompts().last, "SETUP\n\nBind a key", "no chat history goes to Configure Ting")
        XCTAssertEqual(try archiveText(), bytes)
        controller.newChat()
        XCTAssertNil(controller.confirmation)
        controller.chooseMode(.chat)
        XCTAssertEqual(controller.session.messages.map(\.text), ["A chat", "Ack"])
        await controller.shutdown()
    }

    /// Synthetic secrets in every place they can come from: none reaches the files or a later request.
    /// `TING_CHATTA_EVIDENCE` names a folder for a copy of the archive and the requests, for review.
    // MARK: - Chatta Without History

    func testWithoutHistoryWritesNothingAndANewChatForgetsTheLast() async throws {
        let controller = makeController(keepsHistory: false)
        controller.open()
        XCTAssertFalse(controller.isSidebarVisible)
        controller.toggleSidebar()
        XCTAssertFalse(controller.isSidebarVisible)
        controller.chooseMode(.configure)
        XCTAssertEqual(controller.mode, .chat, "Configure Ting stays in Chatta")

        await ask("MARKER-FIRST", controller)
        await ask("MARKER-SECOND", controller)
        XCTAssertEqual(controller.session.messages.filter(\.isUser).count, 2)
        controller.newChat()
        await settle()
        XCTAssertTrue(controller.archive.history.conversations.isEmpty)
        XCTAssertTrue(controller.session.messages.isEmpty)
        await ask("MARKER-THIRD", controller)
        XCTAssertFalse(try XCTUnwrap(prompts().last).contains("MARKER-FIRST"))
        await controller.shutdown()
        XCTAssertFalse(FileManager.default.fileExists(atPath: historyFolder.path))
    }

    func testWithoutHistoryOverTheAPIWritesNothing() async throws {
        let controller = makeController(keepsHistory: false)
        controller.configure(api("ok"))
        controller.open()
        await ask("MARKER-API", controller)
        XCTAssertEqual(OpenAIChatStub.requests.count, 1)
        await controller.shutdown()
        XCTAssertFalse(FileManager.default.fileExists(atPath: historyFolder.path))
    }

    func testClosingTheWindowWithoutHistoryLetsGoOfTheChat() async throws {
        let closed = await openAndCloseWithoutHistory()
        XCTAssertEqual(closed.forgotten, 1)
        await waitUntil { closed.isReleased }
        XCTAssertFalse(FileManager.default.fileExists(atPath: historyFolder.path))
    }

    private final class ClosedChat {
        weak var controller: ChattaController?
        var forgotten = 0
        var isReleased: Bool { controller == nil }
    }

    /// Apart from the test, so that no local of the test keeps the controller.
    private func openAndCloseWithoutHistory() async -> ClosedChat {
        let closed = ClosedChat()
        let controller = makeController(keepsHistory: false, onForget: { closed.forgotten += 1 })
        closed.controller = controller
        let window = controller.prepareWindow()
        XCTAssertEqual(window.title, "Chatta Without History")
        await ask("MARKER-CLOSED", controller)
        XCTAssertFalse(controller.windowShouldClose(window))
        return closed
    }

    func testArchiveAndRequestsHoldNoSecrets() async throws {
        let key = "sk-MARKER-KEY-0123456789abcdef"
        let credentials = FlakyOpenAICredentials()
        try credentials.setKey(key, for: OpenAIChatEndpoint("https://provider.example/script/v1"))
        let controller = makeController(credentials: credentials)
        controller.allowToolsPermanently = true
        controller.open()
        await waitUntil { controller.session.phase == .ready }
        // An agent turn with reasoning, a tool call and an attachment.
        let file = dir.appendingPathComponent("plan.txt")
        try "MARKER-ATTACHMENT".write(to: file, atomically: true, encoding: .utf8)
        controller.session.addAttachment(ACPAttachment(id: UUID(), name: "plan.txt", kind: .file(url: file, textPreview: "MARKER-ATTACHMENT")))
        await ask("Use the TOOL on this plan", controller)
        XCTAssertEqual(controller.session.messages.last?.thoughts, "MARKER-REASONING")
        let id = try XCTUnwrap(controller.archive.history.selectedID)

        // The API server gets it with consent, echoes the key and shows its reasoning.
        OpenAIChatStub.setScript([OpenAIChatStub.textReply("<think>MARKER-REASONING</think>Your key is \(key)."),
                                  OpenAIChatStub.textReply("Done")])
        controller.configure(api("script"))
        XCTAssertEqual(controller.missingAttachments, ["plan.txt"])
        controller.approveHistory()
        await ask("What do you see?", controller)
        await controller.shutdown()
        let restarted = makeController(credentials: credentials)
        restarted.configure(api("script"))
        restarted.open()
        await ask("Go on", restarted)
        // And back to an agent, which gets the whole recap.
        var agentSettings = ChattaSettings()
        agentSettings.allowTools = true
        restarted.configure(agentSettings)
        restarted.approveHistory()
        await waitUntil { restarted.session.phase == .ready }
        await ask("Finish", restarted)
        await restarted.shutdown()

        let archive = try archiveText()
        XCTAssertEqual(texts(try saved()[id]), ["Use the TOOL on this plan", "Ack", "What do you see?", "Your key is [API key removed].",
                                                "Go on", "Done", "Finish", "Ack"])
        XCTAssertTrue(archive.contains("plan.txt"))
        XCTAssertFalse(archive.contains("MARKER"), archive)
        // The key travels in its header only; the first agent turn is the only one with the attachment.
        let bodies = OpenAIChatStub.requests.map { String(decoding: $0.body ?? Data(), as: UTF8.self) }
        XCTAssertEqual(OpenAIChatStub.requests.map(\.authorization), ["Bearer \(key)", "Bearer \(key)"])
        XCTAssertFalse(bodies.joined().contains("MARKER"), bodies.joined())
        let agentTurns = try agentRequests().filter { "\($0["method"] ?? "")" == "session/prompt" }
        XCTAssertEqual(agentTurns.count, 2)
        let last = String(decoding: try JSONSerialization.data(withJSONObject: agentTurns[1]), as: UTF8.self)
        XCTAssertFalse(last.contains("MARKER"), last)
        XCTAssertTrue(last.contains("Attached earlier, contents not included: plan.txt"))

        if let path = ProcessInfo.processInfo.environment["TING_CHATTA_EVIDENCE"] {
            let folder = URL(fileURLWithPath: path)
            try? FileManager.default.removeItem(at: folder.appendingPathComponent("archive"))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: historyFolder, to: folder.appendingPathComponent("archive"))
            let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let requests: [[String: Any]] = try OpenAIChatStub.requests.map {
                ["url": $0.url.absoluteString, "authorization": $0.authorization ?? "",
                 "body": try JSONSerialization.jsonObject(with: $0.body ?? Data("{}".utf8))]
            }
            try JSONSerialization.data(withJSONObject: requests, options: options)
                .write(to: folder.appendingPathComponent("api-requests.json"))
            try JSONSerialization.data(withJSONObject: try agentRequests(), options: options)
                .write(to: folder.appendingPathComponent("acp-requests.json"))
        }
    }
}
