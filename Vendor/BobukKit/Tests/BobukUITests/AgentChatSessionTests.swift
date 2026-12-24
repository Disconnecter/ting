import AppKit
import BobukCore
import BobukTestSupport
@testable import BobukUI
import Foundation
import SwiftUI
import Testing

@MainActor struct AgentChatSessionTests {
    @Test func replyTextKeepsItsStylesAndLinks() throws {
        func chat(_ text: String) -> AttributedString { ChatMarkdownView.attributed(MarkdownText.inline(text, options: .chat)) }
        func parts(_ text: AttributedString, _ intent: InlinePresentationIntent) -> [String] {
            text.runs.filter { $0.inlinePresentationIntent?.contains(intent) == true }.map { String(text[$0.range].characters) }
        }
        let text = chat("Use **bold**, *it*, ~~old~~ and `code` at https://example.com.")
        #expect(String(text.characters) == "Use bold, it, old and code at https://example.com.")
        #expect(parts(text, .stronglyEmphasized) == ["bold"])
        #expect(parts(text, .emphasized) == ["it"])
        #expect(parts(text, .strikethrough) == ["old"])
        #expect(parts(text, .code) == ["code"])
        #expect(text.runs.compactMap(\.link) == [try #require(URL(string: "https://example.com"))])
        // A broken marker stays visible instead of dropping the text.
        #expect(String(chat("2 ** 3 = 8").characters) == "2 ** 3 = 8")
    }

    @Test func replyLoadsPicturesOfEveryBlock() {
        let blocks = MarkdownText.parse("""
        # ![](app:a.b)

        - ![](app:c.d) ![](globe)

        | ![](file:/x) | ![x](app:) |
        |---|---|
        | ![](app:e.f) | `![](app:no.no)` |
        """, options: .chat)
        #expect(ChatMarkdownView.pictures(in: blocks) ==
            [.app(bundleID: "a.b"), .app(bundleID: "c.d"), .file(path: "/x"), .app(bundleID: "e.f")])
    }

    @Test func assistantReplyRendersAtTheChatTextScale() {
        let tokens = ThemeTokens(colors: ThemePreset.amber.colors(dark: false))
        func height(_ scale: Double) -> CGFloat {
            let reply = ChatAssistantReply(markdown: "# Title\n\n- **One**\n- Two\n\n```swift\nlet x = 1\n```",
                                           status: "GENERATING", tokens: tokens, onRegenerate: {})
            return NSHostingView(rootView: reply.chatTextScale(scale).frame(width: 320)).fittingSize.height
        }
        #expect(height(1) > 60)
        #expect(height(1.5) > height(1) * 1.2)
    }

    @Test(arguments: ChatReplyCopyTrigger.allCases)
    func assistantReplyCopiesExactMarkdownAsPlainText(_ trigger: ChatReplyCopyTrigger) {
        let pasteboard = NSPasteboard(name: .init("bobukkit-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let tokens = ThemeTokens(colors: ThemePreset.amber.colors(dark: true))
        let raw = "  **Bold** reply\n\n- item\n\n```swift\nlet x = 1\n```\n"
        pasteboard.clearContents()
        pasteboard.setString("stale", forType: .string)

        #expect(ChatAssistantReply(markdown: raw, tokens: tokens, pasteboard: pasteboard).copy(trigger))
        #expect(pasteboard.string(forType: .string) == raw)
        // Plain text only (the pasteboard adds the legacy alias of `.string` itself): no RTF or HTML.
        let plainText: Set<NSPasteboard.PasteboardType> = [.string, .init("NSStringPboardType")]
        #expect(pasteboard.types?.contains(.string) == true)
        #expect(Set(pasteboard.types ?? []).isSubset(of: plainText))

        // A reply that has not streamed any text yet copies nothing and keeps the pasteboard.
        #expect(!ChatAssistantReply(markdown: "", tokens: tokens, pasteboard: pasteboard).copy(trigger))
        #expect(pasteboard.string(forType: .string) == raw)
    }

    @Test func promptHistoryRecallsAndRestoresTheDraft() {
        var history = ChatPromptHistory()
        history.record("First")
        history.record("  Second  ")
        #expect(history.entries == ["First", "Second"])

        // Recall starts only from an empty draft, so ↑ in typed text moves the caret instead.
        #expect(history.recallPrevious(draft: "typed") == nil)
        #expect(!history.isRecalling)

        #expect(history.recallPrevious(draft: "  ") == "Second")
        #expect(history.isRecalling)
        #expect(history.recallPrevious(draft: "Second") == "First")
        #expect(history.recallPrevious(draft: "First") == nil)  // oldest entry is the bound
        #expect(history.recallNext() == "Second")
        #expect(history.recallNext() == "  ")  // past the newest entry: the stashed draft
        #expect(!history.isRecalling)
        #expect(history.recallNext() == nil)

        // Sending while recalling ends the recall.
        _ = history.recallPrevious(draft: "")
        history.record("Third")
        #expect(!history.isRecalling)
        #expect(history.recallNext() == nil)

        var empty = ChatPromptHistory()
        #expect(empty.recallPrevious(draft: "") == nil)
        #expect(empty.recallNext() == nil)
    }

    @Test func promptHistoryDeduplicatesAndKeepsItsBound() {
        var history = ChatPromptHistory()
        history.record("Same")
        history.record("Same\n")
        history.record("")
        history.record("   \n")
        history.record("Other")
        history.record("Same")
        #expect(history.entries == ["Same", "Other", "Same"])  // only a repeat of the latest is skipped

        var bounded = ChatPromptHistory()
        for index in 1...60 { bounded.record("Prompt \(index)") }
        #expect(ChatPromptHistory.defaultLimit == 50)
        #expect(bounded.entries.count == 50)
        #expect(bounded.entries.first == "Prompt 11")
        #expect(bounded.entries.last == "Prompt 60")

        var small = ChatPromptHistory(limit: 2)
        for prompt in ["a", "b", "c"] { small.record(prompt) }
        #expect(small.entries == ["b", "c"])
        #expect(ChatPromptHistory(limit: 0).limit == 1)
    }

    @Test func sessionUsesTheSharedPromptHistory() {
        let chat = AgentChatSession(makeClient: { throw ACPError.disconnected })
        chat.draft = "  Ask once  "
        chat.send()
        chat.draft = "Ask once"
        chat.send()
        #expect(chat.promptHistory == ["Ask once"])
        #expect(chat.history.entries == chat.promptHistory)

        chat.draft = "Draft in progress"
        #expect(!chat.recallPreviousPrompt())
        #expect(chat.draft == "Draft in progress")

        chat.draft = ""
        #expect(chat.recallPreviousPrompt())
        #expect(chat.draft == "Ask once")
        #expect(!chat.recallPreviousPrompt())
        #expect(chat.draft == "Ask once")
        #expect(chat.recallNextPrompt())
        #expect(chat.draft.isEmpty)
        #expect(!chat.recallNextPrompt())
    }

    @Test func autoConnectsOnSendAndSupportsHistoryAndRegenerate() async throws {
        let dir = try TemporaryDirectory(prefix: "acp-autoconnect-test")
        defer { dir.remove() }
        let script = #"""
        set -eu
        IFS= read -r line
        printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
        IFS= read -r line
        printf '%s\n' '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"ac"}}'
        for id in 3 4; do
            IFS= read -r line || break
            printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"ac","update":{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"Plan"}}}}'
            printf '%s\n' "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"ac\",\"update\":{\"sessionUpdate\":\"agent_message_chunk\",\"content\":{\"type\":\"text\",\"text\":\"Reply $id\"}}}}"
            printf '%s\n' "{\"jsonrpc\":\"2.0\",\"id\":$id,\"result\":{\"stopReason\":\"end_turn\"}}"
        done
        IFS= read -r line || true
        """#
        let chat = AgentChatSession(makeClient: {
            ACPClient(launch: .init(
                executable: URL(fileURLWithPath: "/bin/bash"),
                arguments: ["-c", script],
                directory: dir.url,
                environment: ["PATH": "/usr/bin:/bin"],
                clientName: "test",
                isolation: .unrestricted
            ), requestTimeout: .seconds(2), turnTimeout: .seconds(2))
        })

        // Send directly from .disconnected without calling connect() first:
        chat.draft = "First question"
        #expect(chat.canSend)
        chat.send()
        for _ in 0..<250 where chat.phase != .ready { try await Task.sleep(for: .milliseconds(10)) }
        #expect(chat.phase == .ready)
        #expect(chat.messages.last?.text == "Reply 3")
        #expect(chat.messages.last?.thoughts == "Plan")

        // Input history recall (↑ / ↓):
        #expect(chat.recallPreviousPrompt())
        #expect(chat.draft == "First question")
        #expect(chat.recallNextPrompt())
        #expect(chat.draft.isEmpty)

        // Regenerate last reply:
        #expect(chat.canRegenerate)
        chat.regenerate()
        for _ in 0..<250 where chat.phase != .ready { try await Task.sleep(for: .milliseconds(10)) }
        #expect(chat.phase == .ready)
        #expect(chat.messages.count == 2)
        #expect(chat.messages.last?.text == "Reply 4")
        await chat.shutdown()
    }

    @Test func preferencesPersistAcrossLaunches() {
        let (defaults, suite) = IsolatedDefaults.make()
        defer { IsolatedDefaults.remove(suite) }
        let prefs = AgentChatPreferences(defaults: defaults, defaultAgent: .antigravity)
        #expect(prefs.sandboxed == true)
        prefs.agent = .kimi
        prefs.model = "kimi-k3"
        prefs.effort = "high"
        prefs.sandboxed = false

        let reloaded = AgentChatPreferences(defaults: defaults, defaultAgent: .antigravity)
        #expect(reloaded.agent == .kimi)
        #expect(reloaded.model == "kimi-k3")
        #expect(reloaded.effort == "high")
        #expect(reloaded.sandboxed == false)
    }

    @Test func staleInitialModelFallsBackToAgentDefaultOnConnect() async throws {
        let dir = try TemporaryDirectory(prefix: "acp-stale-model")
        defer { dir.remove() }
        let script = #"""
        set -eu
        IFS= read -r line
        printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
        IFS= read -r line
        printf '%s\n' '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"s1","configOptions":[{"type":"select","category":"model","id":"model","currentValue":"gpt-6.2-astra","options":[{"value":"gpt-6.2-astra","name":"GPT 6.2 Astra"}]}]}}'
        IFS= read -r line || true
        """#
        let chat = AgentChatSession(
            makeClient: {
                ACPClient(launch: .init(
                    executable: URL(fileURLWithPath: "/bin/bash"),
                    arguments: ["-c", script],
                    directory: dir.url,
                    environment: ["PATH": "/usr/bin:/bin"],
                    clientName: "test",
                    isolation: .unrestricted
                ), requestTimeout: .seconds(2))
            },
            initialModel: "gemini-4-neon"
        )
        chat.connect()
        for _ in 0..<200 where chat.phase == .connecting { try await Task.sleep(for: .milliseconds(10)) }
        #expect(chat.phase == .ready)
        #expect(chat.error == nil)
        #expect(chat.models?.current == "gpt-6.2-astra")
        await chat.shutdown()
    }
    @Test(arguments: [true, false]) func modelCatalogRequirement(_ required: Bool) async throws {
        let dir = try TemporaryDirectory(prefix: "acp-no-models")
        defer { dir.remove() }
        let agent = #"""
            IFS= read -r line
            printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
            IFS= read -r line
            printf '%s\n' '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"demo","configOptions":[]}}'
            IFS= read -r line || true
            """#
        let chat = AgentChatSession(makeClient: {
            ACPClient(launch: .init(executable: URL(fileURLWithPath: "/bin/bash"), arguments: ["-c", agent],
                                   directory: dir.url, environment: ["PATH": "/usr/bin:/bin"], clientName: "test",
                                   isolation: .unrestricted),
                      requestTimeout: .seconds(2))
        }, missingModelsMessage: required ? "No models" : nil)
        chat.draft = "Keep my draft"
        chat.connect()
        for _ in 0..<200 where chat.phase == .connecting { try await Task.sleep(for: .milliseconds(10)) }
        #expect(chat.phase == .ready)
        #expect(chat.canSend == !required)
        if required {
            chat.send()
            #expect(chat.messages.isEmpty)
            #expect(chat.draft == "Keep my draft")
        }
        await chat.shutdown()
    }

    @Test func idleTimeoutDisconnectsSubprocessAndKeepsTranscript() async throws {
        let dir = try TemporaryDirectory(prefix: "acp-idle")
        defer { dir.remove() }
        let marker = dir.url.appendingPathComponent("alive")
        let agent = """
            trap 'rm -f "\(marker.path)"' EXIT
            touch "\(marker.path)"
            while IFS= read -r line; do
                case "$line" in
                    *initialize*)
                        printf '%s\\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
                        ;;
                    *session*new*)
                        printf '%s\\n' '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"demo","configOptions":[]}}'
                        ;;
                    *session*prompt*)
                        printf '%s\\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"demo","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Hi"}}}}'
                        printf '%s\\n' '{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn"}}'
                        ;;
                esac
            done
            """
        var idleCallbacks = 0
        let chat = AgentChatSession(
            makeClient: {
                ACPClient(
                    launch: .init(
                        executable: URL(fileURLWithPath: "/bin/bash"),
                        arguments: ["-c", agent],
                        directory: dir.url,
                        environment: ["PATH": "/usr/bin:/bin"],
                        clientName: "test",
                        isolation: .unrestricted
                    ),
                    requestTimeout: .seconds(2)
                )
            },
            idleTimeout: .milliseconds(250)
        )
        chat.onIdleDisconnect = { idleCallbacks += 1 }
        chat.connect()
        for _ in 0..<200 where chat.phase == .connecting { try await Task.sleep(for: .milliseconds(10)) }
        #expect(chat.phase == .ready)
        #expect(!chat.disconnectedForInactivity)

        // Activity resets the countdown; sending a message keeps it alive during the turn.
        chat.draft = "Hello"
        chat.send()
        for _ in 0..<200 where chat.phase == .replying { try await Task.sleep(for: .milliseconds(10)) }
        #expect(chat.phase == .ready)
        #expect(chat.messages.count == 2)

        chat.draft = "Next thought"
        // Let the idle timer fire.
        for _ in 0..<200 where chat.phase == .ready { try await Task.sleep(for: .milliseconds(15)) }
        #expect(chat.phase == .disconnected)
        #expect(chat.disconnectedForInactivity)
        #expect(chat.error == nil)
        #expect(idleCallbacks == 1)
        // Transcript and draft stay visible for when the user comes back.
        #expect(chat.messages.count == 2)
        #expect(chat.draft == "Next thought")

        // Reconnecting clears the idle flag and can disable timeout dynamically.
        chat.idleTimeout = nil
        chat.connect()
        for _ in 0..<200 where chat.phase == .connecting { try await Task.sleep(for: .milliseconds(10)) }
        #expect(chat.phase == .ready)
        #expect(!chat.disconnectedForInactivity)
        try await Task.sleep(for: .milliseconds(200))
        #expect(chat.phase == .ready)
        await chat.shutdown()
    }

    @Test func toolApprovalPromptRetriesOnAllowAndStopsAskingOnDeny() async throws {
        let dir = try TemporaryDirectory(prefix: "acp-tool-prompt")
        defer { dir.remove() }
        let agent = #"""
            while IFS= read -r line; do
                case "$line" in
                    *initialize*)
                        printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
                        ;;
                    *session*new*)
                        printf '%s\n' '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"demo","configOptions":[]}}'
                        ;;
                    *session*prompt*)
                        printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"demo","update":{"sessionUpdate":"tool_call","title":"web_search","status":"in_progress"}}}'
                        printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"demo","update":{"sessionUpdate":"tool_call_update","status":"completed"}}}'
                        printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"demo","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Search answer"}}}}'
                        printf '%s\n' '{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn"}}'
                        ;;
                esac
            done
            """#

        var allowTools = false
        var choices: [AgentChatSession.ToolAccessChoice] = []
        let chat = AgentChatSession(
            makeClient: {
                ACPClient(
                    launch: .init(
                        executable: URL(fileURLWithPath: "/bin/bash"),
                        arguments: ["-c", agent],
                        directory: dir.url,
                        environment: ["PATH": "/usr/bin:/bin"],
                        clientName: "test",
                        isolation: .unrestricted,
                        access: allowTools ? .tools(autoApproveTools: true) : .textOnly
                    ),
                    requestTimeout: .seconds(2)
                )
            },
            onToolAccessChoice: { choice in
                choices.append(choice)
                if choice == .allowForSession || choice == .allowAlways {
                    allowTools = true
                }
            }
        )

        chat.connect()
        for _ in 0..<200 where chat.phase == .connecting { try await Task.sleep(for: .milliseconds(10)) }
        #expect(chat.phase == .ready)

        chat.draft = "Latest Swift release?"
        chat.send()
        for _ in 0..<200 where chat.phase == .replying { try await Task.sleep(for: .milliseconds(10)) }
        #expect(chat.pendingToolApproval == .init(toolName: "web_search", promptText: "Latest Swift release?"))
        #expect(chat.error == nil)
        #expect(chat.messages.count == 1)

        // Approving for this session reconnects with tools enabled and retries without duplicating the user turn.
        chat.resolveToolApproval(.allowForSession)
        for _ in 0..<200 where chat.phase != .ready { try await Task.sleep(for: .milliseconds(10)) }
        #expect(choices == [.allowForSession])
        #expect(chat.pendingToolApproval == nil)
        #expect(chat.lastReply == "Search answer")
        #expect(chat.messages.count == 2)
        #expect(chat.messages[0].isUser)
        #expect(chat.messages[1].text == "Search answer")

        // Reset and verify Deny: reconnects in text-only mode and does not prompt a second time in the same session.
        allowTools = false
        chat.disconnect()
        chat.connect()
        for _ in 0..<200 where chat.phase == .connecting { try await Task.sleep(for: .milliseconds(10)) }
        chat.draft = "Try search"
        chat.send()
        for _ in 0..<200 where chat.phase == .replying { try await Task.sleep(for: .milliseconds(10)) }
        #expect(chat.pendingToolApproval?.toolName == "web_search")
        chat.resolveToolApproval(.deny)
        for _ in 0..<200 where chat.phase == .connecting { try await Task.sleep(for: .milliseconds(10)) }
        #expect(chat.phase == .ready)
        #expect(choices == [.allowForSession, .deny])

        chat.draft = "Try search again"
        chat.send()
        for _ in 0..<200 where chat.phase == .replying { try await Task.sleep(for: .milliseconds(10)) }
        #expect(chat.pendingToolApproval == nil)
        #expect(chat.error == ACPError.unexpectedTool.localizedDescription)
        await chat.shutdown()
    }


    // MARK: - Restored transcripts

    /// A fake agent that logs every prompt. It answers "Reply N", or streams without an end
    /// ("flood"), says "Partial" and waits for a cancel ("hang"), or calls a tool ("tool").
    @MainActor private final class FakeAgent {
        let dir: TemporaryDirectory
        private(set) var launches = 0
        private var log: URL { dir.url.appendingPathComponent("prompts.jsonl") }

        init() throws { dir = try TemporaryDirectory(prefix: "acp-restore") }

        func client() -> ACPClient {
            launches += 1
            let script = #"""
                update() { printf '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"demo","update":%s}}\n' "$1"; }
                chunk() { update "{\"sessionUpdate\":\"$1\",\"content\":{\"type\":\"text\",\"text\":\"$2\"}}"; }
                stop() { printf '{"jsonrpc":"2.0","id":%s,"result":{"stopReason":"%s"}}\n' "$1" "$2"; }
                replies=0; held=
                while IFS= read -r line; do
                    [[ $line =~ \"id\":([0-9]+) ]] && id=${BASH_REMATCH[1]}
                    case "$line" in
                        *initialize*) printf '{"jsonrpc":"2.0","id":%s,"result":{"protocolVersion":1}}\n' "$id" ;;
                        *session*new*) printf '{"jsonrpc":"2.0","id":%s,"result":{"sessionId":"demo","configOptions":[]}}\n' "$id" ;;
                        *session*cancel*) stop "$held" cancelled ;;
                        *session*prompt*)
                            printf '%s\n' "$line" >> "$LOG"
                            case "$line" in
                                *flood*) while :; do chunk agent_thought_chunk old; chunk agent_message_chunk OLD; sleep 0.005; done ;;
                                *hang*) held=$id; chunk agent_message_chunk Partial ;;
                                *cut*) chunk agent_message_chunk Partial; stop "$id" max_tokens ;;
                                *tool*) update '{"sessionUpdate":"tool_call","title":"web_search","status":"in_progress"}' ;;
                                *) replies=$((replies + 1)); chunk agent_message_chunk "Reply $replies"; stop "$id" end_turn ;;
                            esac ;;
                    esac
                done
                """#
            return ACPClient(launch: .init(executable: URL(fileURLWithPath: "/bin/bash"), arguments: ["-c", script],
                                           directory: dir.url,
                                           environment: ["PATH": "/usr/bin:/bin", "LOG": log.path],
                                           clientName: "test", isolation: .unrestricted),
                             requestTimeout: .seconds(5), turnTimeout: .seconds(5))
        }

        /// The text of every prompt that reached an agent, in order.
        func prompts() throws -> [String] {
            guard let text = try? String(contentsOf: log, encoding: .utf8) else { return [] }
            return try text.split(separator: "\n").map { line in
                let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
                let blocks = (object?["params"] as? [String: Any])?["prompt"] as? [[String: Any]]
                return try #require(blocks?.first?["text"] as? String)
            }
        }
    }

    private typealias Entry = AgentChatSession.TranscriptEntry

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    private func send(_ text: String, in chat: AgentChatSession) async throws {
        chat.draft = text
        chat.send()
        try await wait { chat.phase == .ready }
    }

    /// A chat whose first prompts look like "first[user: a | reply: b] text".
    private func contextChat(_ agent: FakeAgent, idleTimeout: Duration? = nil) -> AgentChatSession {
        AgentChatSession(
            makeClient: { agent.client() },
            preparePrompt: { "later \($0)" },
            idleTimeout: idleTimeout,
            prepareFirstPrompt: { text, earlier in
                let context = earlier.map { "\($0.isUser ? "user" : "reply"): \($0.text)\($0.isInterrupted ? "…" : "")" }
                return "first[\(context.joined(separator: " | "))] \(text)"
            }
        )
    }

    @Test func restoreShowsTheTranscriptWithoutStartingAnAgent() async throws {
        let agent = try FakeAgent()
        defer { agent.dir.remove() }
        let chat = AgentChatSession(makeClient: { agent.client() })
        let entries = [
            Entry(isUser: true, text: "Read this", attachmentNames: ["a.pdf", "b.png"]),
            Entry(isUser: false, text: "**Done**"),
            Entry(isUser: true, text: "And then?"),
            Entry(isUser: false, text: "Then the", isInterrupted: true),
        ]
        chat.restoreTranscript(entries)

        #expect(chat.transcript == entries)
        #expect(chat.messages.map(\.text) == entries.map(\.text))
        #expect(chat.messages.map(\.isUser) == [true, false, true, false])
        #expect(chat.messages.map(\.isInterrupted) == [false, false, false, true])
        #expect(chat.messages[0].attachmentNames == ["a.pdf", "b.png"])
        #expect(chat.messages.allSatisfy { $0.thoughts.isEmpty && $0.tools.isEmpty })
        #expect(Set(chat.messages.map(\.id)).count == 4)
        #expect(chat.phase == .disconnected)
        #expect(chat.lastReply == nil)
        #expect(chat.pendingToolApproval == nil)
        #expect(chat.error == nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect(agent.launches == 0)
        #expect(try agent.prompts().isEmpty)

        // A reply without text shows nothing, and a user message cannot be an interrupted reply.
        chat.restoreTranscript([Entry(isUser: true, text: "Hi", isInterrupted: true),
                                Entry(isUser: false, text: "", isInterrupted: true)])
        #expect(chat.transcript == [Entry(isUser: true, text: "Hi")])
    }

    @Test func restoreReplacesAndEmptiesALiveChatButKeepsPromptRecall() async throws {
        let agent = try FakeAgent()
        defer { agent.dir.remove() }
        let chat = AgentChatSession(makeClient: { agent.client() })
        try await send("Question", in: chat)
        #expect(chat.lastReply == "Reply 1")
        chat.draft = "Unsent"
        chat.addAttachment(ACPAttachment(name: "x", kind: .image(mimeType: "image/png", data: Data([1]))))

        chat.restoreTranscript([Entry(isUser: true, text: "Other chat")])
        #expect(chat.messages.map(\.text) == ["Other chat"])
        #expect(chat.phase == .disconnected)
        #expect(chat.lastReply == nil)
        #expect(chat.draft.isEmpty)
        #expect(chat.attachments.isEmpty)

        chat.restoreTranscript([])
        #expect(chat.messages.isEmpty)
        #expect(chat.transcript.isEmpty)
        #expect(!chat.canRegenerate)

        // Recall has the prompts that were sent here, not the restored ones.
        #expect(chat.promptHistory == ["Question"])
        #expect(chat.recallPreviousPrompt())
        #expect(chat.draft == "Question")
        #expect(agent.launches == 1)
    }

    @Test func restoreIgnoresCallbacksOfTheEarlierReply() async throws {
        let agent = try FakeAgent()
        defer { agent.dir.remove() }
        let chat = AgentChatSession(makeClient: { agent.client() })
        chat.draft = "flood"
        chat.send()
        try await wait { chat.messages.last?.text.contains("OLD") == true }
        // A copy taken while the reply streams says that the reply is not complete.
        #expect(chat.transcript.last?.isInterrupted == true)
        #expect(chat.messages.last?.isInterrupted == false)

        let entries = [Entry(isUser: true, text: "Saved"), Entry(isUser: false, text: "Answer")]
        chat.restoreTranscript(entries)
        try await Task.sleep(for: .milliseconds(200))
        #expect(chat.transcript == entries)
        #expect(chat.messages.allSatisfy { $0.thoughts.isEmpty })
        #expect(chat.phase == .disconnected)
        #expect(chat.error == nil)

        // The late end of the old reply does not touch a new one either.
        chat.draft = "flood"
        chat.send()
        try await wait { chat.messages.last?.text.contains("OLD") == true }
        chat.restoreTranscript(entries)
        try await send("Next", in: chat)
        #expect(chat.transcript == entries + [Entry(isUser: true, text: "Next"), Entry(isUser: false, text: "Reply 1")])
        await chat.shutdown()
    }

    @Test func restoreWhileConnectingNeverSendsTheWaitingPrompt() async throws {
        let agent = try FakeAgent()
        defer { agent.dir.remove() }
        let chat = AgentChatSession(makeClient: { agent.client() })
        chat.draft = "Waiting"
        chat.send()
        #expect(chat.phase == .connecting)
        chat.restoreTranscript([Entry(isUser: true, text: "Saved")])
        try await Task.sleep(for: .milliseconds(300))
        #expect(chat.phase == .disconnected)
        #expect(chat.error == nil)
        #expect(chat.transcript == [Entry(isUser: true, text: "Saved")])
        #expect(try agent.prompts().isEmpty)
    }

    @Test func restoreDropsAPendingToolApproval() async throws {
        let agent = try FakeAgent()
        defer { agent.dir.remove() }
        let chat = AgentChatSession(makeClient: { agent.client() }, onToolAccessChoice: { _ in })
        chat.draft = "tool"
        chat.send()
        try await wait { chat.pendingToolApproval != nil }
        chat.restoreTranscript([Entry(isUser: true, text: "Saved")])
        #expect(chat.pendingToolApproval == nil)
        chat.resolveToolApproval(.allowForSession)
        #expect(chat.phase == .disconnected)
        #expect(agent.launches == 1)
    }

    @Test func firstPromptOfAFreshSessionGetsTheContextOnce() async throws {
        let agent = try FakeAgent()
        defer { agent.dir.remove() }
        let chat = contextChat(agent)
        chat.restoreTranscript([Entry(isUser: true, text: "A"), Entry(isUser: false, text: "B", isInterrupted: true)])
        try await send("one", in: chat)
        try await send("two", in: chat)
        chat.regenerate()
        try await wait { chat.phase == .ready }
        #expect(try agent.prompts() == ["first[user: A | reply: B…] one", "later two", "later two"])
        #expect(agent.launches == 1)

        // Another conversation is another agent session, also when the chat was connected before the prompt.
        chat.restoreTranscript([Entry(isUser: true, text: "C")])
        chat.connect()
        try await wait { chat.phase == .ready }
        try await send("three", in: chat)
        try await send("four", in: chat)
        #expect(try agent.prompts().suffix(2) == ["first[user: C] three", "later four"])
        #expect(agent.launches == 2)

        // Regenerating in a fresh session: the context ends before the repeated message.
        chat.restoreTranscript([Entry(isUser: true, text: "D"), Entry(isUser: false, text: "E"),
                                Entry(isUser: true, text: "five"), Entry(isUser: false, text: "F")])
        chat.regenerate()
        try await wait { chat.phase == .ready }
        #expect(try agent.prompts().last == "first[user: D | reply: E] five")
        await chat.shutdown()
    }

    @Test func idleReconnectGetsTheContextAgainOnce() async throws {
        let agent = try FakeAgent()
        defer { agent.dir.remove() }
        let chat = contextChat(agent, idleTimeout: .milliseconds(200))
        try await send("one", in: chat)
        try await wait { chat.disconnectedForInactivity }
        chat.idleTimeout = nil
        try await send("two", in: chat)
        try await send("three", in: chat)
        #expect(try agent.prompts() == ["first[] one", "first[user: one | reply: Reply 1] two", "later three"])
        #expect(agent.launches == 2)
        await chat.shutdown()
    }

    @Test func retryAfterToolApprovalGetsTheContextWithoutTheRepeatedMessage() async throws {
        let agent = try FakeAgent()
        defer { agent.dir.remove() }
        let chat = AgentChatSession(makeClient: { agent.client() },
                                    prepareFirstPrompt: { "\($1.map(\.text)) \($0)" }, onToolAccessChoice: { _ in })
        chat.restoreTranscript([Entry(isUser: true, text: "A")])
        chat.draft = "tool"
        chat.send()
        try await wait { chat.pendingToolApproval != nil }
        chat.resolveToolApproval(.allowForSession)
        #expect(chat.pendingToolApproval == nil)
        try await wait { chat.pendingToolApproval != nil }
        #expect(try agent.prompts() == [#"["A"] tool"#, #"["A"] tool"#])
        #expect(agent.launches == 2)
        await chat.shutdown()
    }

    @Test func aPromptStoppedBeforeItWasSentLeavesTheSessionFresh() async throws {
        let agent = try FakeAgent()
        defer { agent.dir.remove() }
        let chat = contextChat(agent)
        chat.connect()
        try await wait { chat.phase == .ready }
        chat.draft = "one"
        chat.send()
        chat.stop()
        try await wait { chat.phase == .ready }
        try await send("two", in: chat)
        #expect(try agent.prompts() == ["first[user: one] two"])
        await chat.shutdown()
    }

    @Test(arguments: ["hang", "cut"]) func incompleteRepliesAreMarkedAsInterrupted(_ prompt: String) async throws {
        let agent = try FakeAgent()
        defer { agent.dir.remove() }
        let chat = AgentChatSession(makeClient: { agent.client() })
        chat.draft = prompt
        chat.send()
        if prompt == "hang" {
            try await wait { chat.messages.last?.text == "Partial" }
            chat.stop()
        }
        try await wait { chat.phase == .ready }
        #expect(chat.transcript.last == Entry(isUser: false, text: "Partial", isInterrupted: true))
        #expect(chat.lastReply == nil)
        try await send("again", in: chat)
        #expect(chat.transcript.last == Entry(isUser: false, text: "Reply 1"))
        await chat.shutdown()
    }

    @Test func withoutTheHookEveryPromptIsPreparedTheSameWay() async throws {
        let agent = try FakeAgent()
        defer { agent.dir.remove() }
        let chat = AgentChatSession(makeClient: { agent.client() }, preparePrompt: { "plain \($0)" })
        chat.restoreTranscript([Entry(isUser: true, text: "A")])
        try await send("one", in: chat)
        try await send("two", in: chat)
        #expect(try agent.prompts() == ["plain one", "plain two"])
        await chat.shutdown()
    }

    @Test func regenerateKeepsTheReplyWhenThePromptCannotBeSent() {
        let chat = AgentChatSession(makeClient: { throw ACPError.disconnected }, prepareFirstPrompt: { _, _ in
            String(repeating: "x", count: ACPClient.maxPromptBytes + 1)
        })
        let entries = [Entry(isUser: true, text: "Q"), Entry(isUser: false, text: "A")]
        chat.restoreTranscript(entries)
        chat.regenerate()
        #expect(chat.transcript == entries)
        #expect(chat.error == ACPError.promptTooLarge.localizedDescription)

        // The contents of restored attachments are gone, so their message cannot be sent again.
        #expect(chat.canRegenerate)
        chat.restoreTranscript([Entry(isUser: true, text: "Q", attachmentNames: ["a.pdf"])])
        #expect(!chat.canRegenerate)
    }

    /// The window never comes on screen.
    @Test func restoredChatOpensAtItsEnd() async throws {
        func scrollView(in view: NSView) -> NSScrollView? {
            (view as? NSScrollView) ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
        }
        func entries(_ count: Int) -> [Entry] {
            (0..<count).map { Entry(isUser: $0 % 2 == 0, text: "Message \($0)\n\n- one\n- two\n\n```\ncode\n```") }
        }
        let tokens = ThemeTokens(colors: ThemePreset.amber.colors(dark: false))
        for mounted in [false, true] {
            let chat = AgentChatSession(makeClient: { throw ACPError.disconnected })
            if !mounted { chat.restoreTranscript(entries(12)) }
            let host = NSHostingView(rootView: AgentChatView(session: chat, agent: "Test", intro: "", tokens: tokens))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 420), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }
            func distance() -> CGFloat {
                host.layoutSubtreeIfNeeded()
                guard let scroll = scrollView(in: host), let document = scroll.documentView,
                      document.frame.height > scroll.documentVisibleRect.height else { return .infinity }
                return document.frame.height - scroll.documentVisibleRect.maxY
            }
            host.layoutSubtreeIfNeeded()
            // Restoring the same number of messages, or fewer, also shows the end.
            for count in mounted ? [12, 30, 30, 8] : [12] {
                if mounted { chat.restoreTranscript(entries(count)) }
                for _ in 0..<300 where distance() > 48 { try await Task.sleep(for: .milliseconds(10)) }
                try await Task.sleep(for: .milliseconds(60))
                #expect(distance() <= 48, "mounted: \(mounted), messages: \(count)")
            }
        }
    }
}
