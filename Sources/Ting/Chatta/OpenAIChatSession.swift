import BobukSystem
import BobukUI
import Foundation
import Observation
import TingCore

@MainActor
@Observable
final class OpenAIChatSession {
    private(set) var messages: [ChattaMessage] = []
    /// The last question when it got no answer and went back to the composer: not in the transcript,
    /// but still in `record`, until the next question replaces it.
    private(set) var unanswered: String?
    /// Set when the server gets only the newest messages of a very long conversation.
    private(set) var contextLimit: ChattaContext.Limit?
    private(set) var pendingPrompt: String?
    private(set) var partialReply = ""
    private(set) var error: String?
    private(set) var focusRequest = 0
    private(set) var proposal: LocalConfigureWorkspace.Proposal?
    var draft = ""
    /// Sent prompts for ↑/↓ recall, the same rules as the ACP chat.
    @ObservationIgnored private(set) var history = ChatPromptHistory()

    /// The API keys of the endpoints; the Keychain in the app.
    @ObservationIgnored let credentials: OpenAIChatCredentialStore
    /// Every key a request used, so that the history can remove it if a server echoes it. The chat
    /// outlives a change of its key, so the keys before the current one count too.
    @ObservationIgnored private(set) var usedKeys: Set<String> = []
    /// The most conversation text one request carries (tests set less).
    @ObservationIgnored var maxContextBytes = ChattaContext.maxRequestBytes
    @ObservationIgnored private let urlSession: URLSession
    @ObservationIgnored private var request: Task<Void, Never>?

    init(credentials: OpenAIChatCredentialStore = OpenAIChatKeychain(), urlSession: URLSession = OpenAIChatClient.session) {
        self.credentials = credentials
        self.urlSession = urlSession
    }

    /// One row of the transcript: a sent prompt, a completed reply, or the reply still streaming.
    struct Turn: Equatable {
        let role: OpenAIChatClient.Message.Role
        let text: String
        var streaming = false
        var attachmentNames: [String] = []
        var interrupted = false
    }

    /// What the transcript shows, in order: the finished turns, then the prompt in flight and its
    /// partial reply (`streaming`, empty until the first text arrives).
    var transcript: [Turn] {
        var turns = Self.turns(messages)
        if let pendingPrompt {
            turns.append(Turn(role: .user, text: pendingPrompt))
            turns.append(Turn(role: .assistant, text: partialReply, streaming: true))
        }
        return turns
    }

    static func turns(_ messages: [ChattaMessage]) -> [Turn] {
        messages.map {
            Turn(role: $0.role == .user ? .user : .assistant, text: $0.text,
                 attachmentNames: $0.attachmentNames, interrupted: $0.isInterrupted)
        }
    }

    /// The conversation to save at this moment: with the question in flight and the text received so
    /// far, which counts as interrupted until the reply is complete.
    var record: [ChattaMessage] {
        var record = messages
        if let question = pendingPrompt ?? unanswered { record.append(.init(.user, question)) }
        if pendingPrompt != nil, !partialReply.isEmpty {
            record.append(.init(.assistant, partialReply, isInterrupted: true))
        }
        return record
    }

    var canSend: Bool {
        pendingPrompt == nil && proposal == nil && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func send(_ connection: ChattaSettings.OpenAICompatible?, workspace: LocalConfigureWorkspace? = nil) {
        guard canSend, let connection else { return }
        let prompt = draft
        do {
            let endpoint = try OpenAIChatEndpoint(connection.baseURL)
            if workspace != nil && !endpoint.isLocal { throw OpenAIChatError.localEndpointRequired }
            let key = try credentials.key(for: endpoint)
            // Configure Ting reads files between the turns and has its own limits.
            let context = ChattaContext.messages(for: prompt, earlier: messages,
                                                 maxBytes: workspace == nil ? maxContextBytes : .max)
            let conversation = context.messages.map {
                OpenAIChatClient.Message(role: $0.role == .user ? .user : .assistant, content: $0.text)
            }
            // Built before the prompt leaves the composer: it checks the model and key for both paths.
            let urlRequest = try OpenAIChatClient.request(
                endpoint: endpoint, model: connection.model, key: key, messages: conversation
            )
            history.record(prompt)
            draft = ""
            error = nil
            unanswered = nil
            // The same question again after a reopened chat: it is one turn, not two.
            if let last = messages.last, last.role == .user, last.text == prompt { messages.removeLast() }
            contextLimit = context.limit
            if let key { usedKeys.insert(key) }
            pendingPrompt = prompt
            let urlSession = urlSession
            request = Task { [weak self] in
                do {
                    let reply: String
                    if let workspace {
                        let result = try await workspace.run(history: conversation) { messages, tools, timeout in
                            try await OpenAIChatClient.completeWithTools(
                                endpoint: endpoint, model: connection.model, key: key,
                                messages: messages, tools: tools, timeout: timeout, using: urlSession
                            )
                        }
                        try Task.checkCancellation()
                        self?.proposal = result.proposal
                        reply = result.text
                    } else {
                        reply = try await OpenAIChatClient.complete(urlRequest, using: urlSession) { delta in
                            guard !Task.isCancelled else { return }
                            self?.partialReply += delta
                        }
                    }
                    try Task.checkCancellation()
                    self?.messages += [.init(.user, prompt), .init(.assistant, reply)]
                    self?.finish()
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    self.keepIncompleteTurn()
                    self.error = OpenAIChatError.diagnostic(for: error, endpoint: endpoint)
                    self.finish()
                }
            }
        } catch {
            self.error = (error as? OpenAIChatError)?.errorDescription
                ?? (error as? KeychainError)?.errorDescription
                ?? "Could not prepare the chat request."
        }
    }

    /// ↑ in the composer: the previous sent prompt, only from an empty draft. False: ↑ moves the caret.
    @discardableResult
    func recallPreviousPrompt() -> Bool {
        guard let text = history.recallPrevious(draft: draft) else { return false }
        draft = text
        return true
    }

    /// ↓ in the composer: the next prompt, and past the newest one the draft ↑ put aside.
    @discardableResult
    func recallNextPrompt() -> Bool {
        guard let text = history.recallNext() else { return false }
        draft = text
        return true
    }

    /// Waits for the reply in flight (tests).
    func waitForReply() async {
        await request?.value
    }

    func stop() {
        request?.cancel()
        keepIncompleteTurn()
        finish()
    }

    /// The API key of the connection was replaced or removed. A reply in flight stops, because it uses
    /// the old key; the conversation and the draft stay, and the next question reads the new key.
    func keyChanged() {
        stop()
        error = nil
    }

    /// Replaces the conversation with a saved one, or with a blank chat. Sends nothing; a reply in
    /// flight is cancelled, and nothing of it reaches the new conversation.
    func restore(_ saved: [ChattaMessage]) {
        reset()
        messages = saved
        contextLimit = ChattaContext.messages(for: "", earlier: saved, maxBytes: maxContextBytes).limit
    }

    func reset() {
        stop()
        messages = []
        unanswered = nil
        contextLimit = nil
        proposal = nil
        draft = ""
        error = nil
        history.endRecall()
    }

    func requestComposerFocus() { focusRequest += 1 }

    func discardProposal() {
        guard let proposal else { return }
        messages.append(.init(.user, "I discarded the proposed change to \(proposal.path)."))
        self.proposal = nil
        error = nil
    }

    func applyProposal(in workspace: LocalConfigureWorkspace) {
        guard let proposal else { return }
        do {
            try workspace.apply(proposal)
            messages.append(.init(.user, "I applied the proposed change to \(proposal.path)."))
            self.proposal = nil
            error = nil
        } catch {
            self.error = LocalConfigureWorkspace.message(for: error) ?? "Ting could not save the proposed change."
        }
    }

    /// A reply that stopped or failed: text already received stays in the transcript with its question.
    /// Without any, the question goes back to an empty composer, or stays when the person typed on.
    private func keepIncompleteTurn() {
        guard let pendingPrompt else { return }
        if !partialReply.isEmpty {
            messages += [.init(.user, pendingPrompt), .init(.assistant, partialReply, isInterrupted: true)]
        } else if draft.isEmpty {
            draft = pendingPrompt
            unanswered = pendingPrompt
        } else {
            messages.append(.init(.user, pendingPrompt))
        }
    }

    private func finish() {
        request = nil
        pendingPrompt = nil
        partialReply = ""
    }
}
