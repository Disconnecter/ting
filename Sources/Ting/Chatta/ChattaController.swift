// Chatta: general chat and Ting's ACP configuration workspace.
import AppKit
import BobukCore
import BobukSystem
import BobukUI
import Observation
import SwiftUI
import TingCore

/// Where a click in Chatta leads: it waits for an answer while a reply is still arriving.
enum ChattaDestination: Equatable {
    case newChat
    case conversation(UUID)
    case mode(ChattaMode, setupPrompt: String?)
}

/// What Chatta asks before it acts.
enum ChattaConfirmation: Equatable {
    case stopReply(ChattaDestination)
    case delete(UUID)
}

/// The selected chat was with another agent or API address: nothing of it goes to `to` before the
/// person agrees.
struct ChattaConsentRequest: Equatable {
    /// nil for a record that does not name its provider.
    let from: ChattaProvider?
    let to: ChattaProvider

    var fromName: String { from?.name(besides: to) ?? "another provider" }
    var toName: String { to.name(besides: from) }
}

@MainActor
@Observable
final class ChattaController: NSObject, NSWindowDelegate {
    var mode: ChattaMode = .chat
    var selectedAgent: ACPAgentPreset
    var sandboxed = true
    var allowToolsPermanently = false
    /// From `chatta.textScale`; ⌘+ / ⌘− / ⌘0 change it here at once and save it through `onTextScale`.
    var textScale = ChatTextScale.standard
    var sendKey = ChatSendKey.commandReturn
    @ObservationIgnored private let onTextScale: ((Double) -> Void)?
    var toolsOverrideForSession: Bool? = nil
    private(set) var chatProvider: ChattaSettings.ChatProvider = .acp
    private(set) var openAIConnection: ChattaSettings.OpenAICompatible?
    private(set) var useLocalModelForConfigure = false
    private var microAppsTimeLimit = MicroAppChecker.maxTimeLimit
    /// Chat mode over an OpenAI-compatible API, and Configure Ting with a Local API model
    /// (Configure Ting defaults to ACP; micro-apps stay on ACP).
    let openAIChat: OpenAIChatSession

    /// False: Chatta Without History. The chat is in memory only, there is no list of chats and no
    /// Configure Ting, and closing the window or a new chat forgets it.
    let keepsHistory: Bool
    /// The window of a chat without history closed; the owner lets the controller go.
    @ObservationIgnored private let onForget: (() -> Void)?
    /// The saved conversations of Chat mode. Configure Ting and `chatta:` steps are never in it.
    let archive: ChattaArchive
    /// A question over the window: stop the reply, or delete a chat.
    private(set) var confirmation: ChattaConfirmation?
    /// Who may receive the history of a conversation besides its own provider, until Ting quits.
    private(set) var approvedProviders: [UUID: ChattaProvider] = [:]
    /// Set when a fresh agent session gets only the newest messages of the conversation.
    private var agentContextLimit: ChattaContext.Limit?
    /// A sent question waits for the agent to start; false while the agent only connects.
    private var questionWaitsForAgent = false
    /// Attachments of a reopened conversation: only their names were saved.
    private(set) var missingAttachments: [String] = []
    private(set) var isSidebarVisible: Bool
    /// Seconds between the saves of a reply while it streams.
    @ObservationIgnored var streamSaveInterval: Duration = .seconds(1)
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var drafts: [UUID?: String] = [:]
    @ObservationIgnored private var lastCapture: (at: ContinuousClock.Instant, count: Int)?
    @ObservationIgnored private var captureTask: Task<Void, Never>?

    var usesOpenAIChat: Bool {
        mode == .chat ? chatProvider == .openAICompatible : useLocalModelForConfigure
    }

    var hasLocalModel: Bool {
        guard let openAIConnection, let endpoint = try? OpenAIChatEndpoint(openAIConnection.baseURL) else { return false }
        return endpoint.isLocal
    }

    var localWorkspace: LocalConfigureWorkspace? {
        guard mode == .configure, useLocalModelForConfigure else { return nil }
        return LocalConfigureWorkspace(configURL: configURL, microAppsURL: microAppsFolderURL(), maxTimeLimit: microAppsTimeLimit)
    }

    var effectiveAllowTools: Bool {
        toolsOverrideForSession ?? allowToolsPermanently
    }

    @ObservationIgnored private let theme: ThemeStore
    @ObservationIgnored private let presentsWindow: Bool
    @ObservationIgnored private let configURL: URL
    @ObservationIgnored private let microAppsFolderURL: () -> URL
    @ObservationIgnored private let setupPromptProvider: () -> String
    @ObservationIgnored private let resourcesDirectory: () -> URL?
    @ObservationIgnored let openSettings: () -> Void
    /// The gear or ⌘K: the actions menu over the window.
    @ObservationIgnored let showActions: () -> Void
    @ObservationIgnored private let onAllowToolsPermanently: (() -> Void)?
    @ObservationIgnored private let customClientFactory: ((ChattaMode, ACPAgentPreset, Bool, ACPAccessPolicy) throws -> ACPClient)?
    @ObservationIgnored let preferences: AgentChatPreferences

    @ObservationIgnored private var window: ChromeWindow?
    @ObservationIgnored private var hosting: NSHostingView<AnyView>?
    @ObservationIgnored private var nextSetupPrompt: String?
    @ObservationIgnored private var injectedSetupPrompt = false
    @ObservationIgnored private var configuredAgentID: String?
    @ObservationIgnored private var configuredModel: String?
    @ObservationIgnored private var configuredEffort: String?
    @ObservationIgnored private var isSwitchingProgrammatically = false

    @ObservationIgnored private(set) lazy var session: AgentChatSession = AgentChatSession(
        makeClient: { [weak self] in
            guard let self else { throw ACPError.disconnected }
            self.injectedSetupPrompt = false
            let access = self.currentAccessPolicy()
            if let custom = self.customClientFactory {
                return try custom(self.mode, self.selectedAgent, self.sandboxed, access)
            }
            return try self.makeDefaultClient(access: access)
        },
        preparePrompt: { [weak self] text in self?.sending(self?.setupPrompt(for: text) ?? text) ?? text },
        missingModelsMessage: "The agent did not return any models. Check your connection, then reconnect.",
        requiresModelCatalog: { [weak self] in
            self?.selectedAgent.requiresModelCatalog ?? false
        },
        idleTimeout: ChattaSettings().idleTimeout,
        prepareFirstPrompt: { [weak self] text, earlier in
            self?.sending(self?.firstPrompt(for: text, earlier: earlier) ?? text) ?? text
        },
        onToolAccessChoice: { [weak self] choice in
            guard let self else { return }
            // With tools allowed the kit starts the agent again and repeats the question.
            self.questionWaitsForAgent = choice != .deny
            switch choice {
            case .allowAlways:
                self.allowToolsPermanently = true
                self.toolsOverrideForSession = nil
                self.onAllowToolsPermanently?()
            case .allowForSession:
                self.toolsOverrideForSession = true
            case .deny:
                break
            }
        }
    )

    var configDirectory: URL { configURL.deletingLastPathComponent() }
    var isVisible: Bool { window?.isVisible ?? false }

    init(
        theme: ThemeStore,
        configURL: URL,
        microAppsFolderURL: @escaping () -> URL,
        presentsWindow: Bool = true,
        setupPromptProvider: @escaping () -> String = { AgentPromptSource.text() },
        resourcesDirectory: (() -> URL?)? = nil,
        openSettings: (() -> Void)? = nil,
        showActions: (() -> Void)? = nil,
        onAllowToolsPermanently: (() -> Void)? = nil,
        onTextScale: ((Double) -> Void)? = nil,
        preferences: AgentChatPreferences? = nil,
        installedAgents: (() -> [ACPAgentPreset])? = nil,
        customClientFactory: ((ChattaMode, ACPAgentPreset, Bool, ACPAccessPolicy) throws -> ACPClient)? = nil,
        openAIChat: OpenAIChatSession? = nil,
        historyStore: ChattaHistoryStore? = nil,
        keepsHistory: Bool = true,
        onForget: (() -> Void)? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.keepsHistory = keepsHistory
        self.onForget = onForget
        archive = ChattaArchive(store: keepsHistory ? historyStore : nil, now: now)
        let defaults = presentsWindow
            ? .standard
            : (UserDefaults(suiteName: "io.bobuk.ting.chatta.ephemeral." + UUID().uuidString) ?? .standard)
        self.defaults = defaults
        isSidebarVisible = keepsHistory && defaults.object(forKey: Self.sidebarKey) as? Bool ?? true
        // Without a window (tests) API keys stay in memory, never in the Keychain.
        self.openAIChat = openAIChat
            ?? OpenAIChatSession(credentials: presentsWindow ? OpenAIChatKeychain() : OpenAIChatMemoryCredentials())
        self.theme = theme
        self.presentsWindow = presentsWindow
        self.configURL = configURL
        self.microAppsFolderURL = microAppsFolderURL
        self.setupPromptProvider = setupPromptProvider
        self.resourcesDirectory = resourcesDirectory ?? {
            AgentPromptSource.formatDocument(bundle: .main)
                .map { URL(fileURLWithPath: $0).deletingLastPathComponent() }
        }
        self.openSettings = openSettings ?? { SettingsOpener.open(page: .chatta) }
        self.showActions = showActions ?? {}
        self.onAllowToolsPermanently = onAllowToolsPermanently
        self.onTextScale = onTextScale
        self.customClientFactory = customClientFactory
        let detected = installedAgents?() ?? ACPAgentPreset.detectInstalled().map(\.preset)
        let defaultAgent = ChattaPrompt.resolveAgent(configuredID: nil, installed: detected)
        let resolvedPreferences: AgentChatPreferences = if let preferences {
            preferences
        } else {
            AgentChatPreferences(
                defaults: defaults,
                keys: .init(agentID: "tingChattaAgentID", model: "tingChattaModel", effort: "tingChattaEffort"),
                agents: ACPAgentPreset.all,
                defaultAgent: defaultAgent
            )
        }
        self.preferences = resolvedPreferences
        if detected.isEmpty || detected.contains(resolvedPreferences.agent) {
            self.selectedAgent = resolvedPreferences.agent
        } else {
            self.selectedAgent = defaultAgent
        }
        super.init()
        self.session.initialModel = resolvedPreferences.model
        self.session.initialEffort = resolvedPreferences.effort
        observeChat()
    }

    func configure(_ settings: ChattaSettings, microAppsTimeLimit: Int = MicroAppChecker.maxTimeLimit) {
        self.microAppsTimeLimit = microAppsTimeLimit
        let providerChanged = chatProvider != settings.chatProvider
        let connectionChanged = openAIConnection != settings.openAICompatible
        // The conversation stays open; another provider gets it only with the person's consent.
        let reopens = mode == .chat && (providerChanged || (connectionChanged && usesOpenAIChat))
        if reopens { leaveConversation() } else if providerChanged || connectionChanged { openAIChat.reset() }
        chatProvider = settings.chatProvider
        openAIConnection = settings.openAICompatible
        if reopens { showSelected() }
        session.idleTimeout = settings.idleTimeout
        if textScale != settings.textScale { textScale = settings.textScale }
        if sendKey != settings.sendKey { sendKey = settings.sendKey }
        configuredModel = settings.model
        configuredEffort = settings.effort
        session.initialModel = settings.model ?? preferences.model
        session.initialEffort = settings.effort ?? preferences.effort
        let toolsChanged = allowToolsPermanently != settings.allowTools
        allowToolsPermanently = settings.allowTools
        if toolsChanged {
            toolsOverrideForSession = nil
            if mode == .chat && !usesOpenAIChat && session.phase == .ready && session.messages.isEmpty {
                session.reconnectKeepingTranscript()
            }
        }
        if settings.agent != configuredAgentID {
            configuredAgentID = settings.agent
            if session.phase == .disconnected && (session.messages.isEmpty || mode == .chat) {
                let installed = ACPAgentPreset.detectInstalled().map(\.preset)
                isSwitchingProgrammatically = true
                if let explicit = settings.agent {
                    selectedAgent = ChattaPrompt.resolveAgent(configuredID: explicit, installed: installed)
                } else if installed.isEmpty || installed.contains(preferences.agent) {
                    selectedAgent = preferences.agent
                } else {
                    selectedAgent = ChattaPrompt.resolveAgent(configuredID: nil, installed: installed)
                }
                isSwitchingProgrammatically = false
            }
        }
        if providerChanged && mode == .chat && isVisible && !usesOpenAIChat && consentRequest == nil { session.connect() }
        if useLocalModelForConfigure && !hasLocalModel {
            if mode == .configure {
                selectLocalConfigureModel(false)
            } else {
                useLocalModelForConfigure = false
            }
        }
    }

    func recordPreferences() {
        preferences.record(from: session)
        session.initialModel = configuredModel ?? preferences.model
        session.initialEffort = configuredEffort ?? preferences.effort
    }

    /// Opens the Chatta window (optionally switching mode) and auto-connects when disconnected.
    func open(mode requestedMode: ChattaMode? = nil, autoConnect: Bool = true, setupPrompt: String? = nil) {
        if let requestedMode, requestedMode != mode {
            if isReplying {
                confirmation = .stopReply(.mode(requestedMode, setupPrompt: setupPrompt))
            } else {
                setMode(requestedMode, reconnect: false)
            }
        }
        if mode == .chat { loadHistory() }
        if requestedMode == .configure && mode == .configure { nextSetupPrompt = setupPrompt }
        if presentsWindow {
            let win = ensureWindow()
            AppActivation.activate()
            win.makeKeyAndOrderFront(nil)
            win.orderFrontRegardless()
            requestComposerFocus()
            DispatchQueue.main.async { [weak self, weak win] in
                guard let self, let win, win.isVisible else { return }
                if !NSApp.isActive || !win.isKeyWindow {
                    AppActivation.activate()
                    win.makeKeyAndOrderFront(nil)
                }
                self.requestComposerFocus()
            }
        }
        // Connecting starts the agent and sends it no conversation.
        guard !usesOpenAIChat, consentRequest == nil else { return }
        if autoConnect && session.phase == .disconnected {
            session.connect()
        } else if session.phase == .ready {
            session.noteActivity()
        }
    }

    /// Toggles visibility of the Chatta window from a global hotkey.
    func toggle() {
        if let win = window, win.isVisible && win.isKeyWindow {
            win.orderOut(nil)
        } else {
            open()
        }
    }

    /// Switches between Chat (text-only / optional tools) and Configure Ting (config workspace).
    func setMode(_ next: ChattaMode, reconnect: Bool = true) {
        guard next != mode, keepsHistory || next == .chat else { return }
        if mode == .chat { leaveConversation() }
        confirmation = nil
        if usesOpenAIChat { openAIChat.reset() }
        if session.phase != .disconnected || !session.messages.isEmpty {
            session.disconnect()
        }
        mode = next
        nextSetupPrompt = nil
        toolsOverrideForSession = nil
        injectedSetupPrompt = false
        if next == .chat {
            loadHistory()
            showSelected()
        }
        if reconnect && !usesOpenAIChat && consentRequest == nil && (presentsWindow || customClientFactory != nil) {
            session.connect()
        }
        if presentsWindow { requestComposerFocus() }
    }

    /// ⌘+ / ⌘− (`steps` 1 or -1); ⌘0 (`nil`) returns to 100%.
    func zoom(by steps: Int?) {
        let next = steps.map { ChatTextScale.stepped(textScale, by: $0) } ?? ChatTextScale.standard
        guard next != textScale else { return }
        textScale = next
        onTextScale?(next)
    }

    /// Starts a clean session in the current mode. In Chat the previous conversation stays saved.
    func newChat() {
        guard mode == .configure else { return go(to: .newChat) }
        nextSetupPrompt = nil
        if usesOpenAIChat {
            openAIChat.reset()
            if presentsWindow { requestComposerFocus() }
            return
        }
        session.disconnect()
        toolsOverrideForSession = nil
        injectedSetupPrompt = false
        if presentsWindow || customClientFactory != nil {
            session.connect()
        }
        if presentsWindow { session.requestComposerFocus() }
    }

    func selectLocalConfigureModel(_ useLocal: Bool) {
        guard mode == .configure, useLocalModelForConfigure != useLocal, !useLocal || hasLocalModel else { return }
        session.disconnect()
        openAIChat.reset()
        useLocalModelForConfigure = useLocal
        injectedSetupPrompt = false
        if !useLocal && (presentsWindow || customClientFactory != nil) { session.connect() }
        if presentsWindow { requestComposerFocus() }
    }

    private func requestComposerFocus() {
        if usesOpenAIChat {
            openAIChat.requestComposerFocus()
        } else {
            session.requestComposerFocus()
        }
    }

    // MARK: - Actions menu

    /// The window the actions menu opens over.
    var actionsWindow: NSWindow? { window }

    /// What the footer and the actions menu offer (`PanelActions.chatta`).
    var actionState: PanelActions.ChattaState {
        PanelActions.ChattaState(
            sendKeys: sendKey.label,
            canSend: confirmation == nil && consentRequest == nil
                && (usesOpenAIChat ? openAIChat.canSend && openAIConnection != nil : session.canSend),
            hasHistory: !(usesOpenAIChat ? openAIChat.history.entries : session.promptHistory).isEmpty)
    }

    /// The actions of the chat; each runs what its key does.
    func panelActions() -> [PanelMenuAction] {
        PanelMenuAction.list(PanelActions.chatta(actionState)) { [weak self] id in
            guard let self else { return }
            switch id {
            case .send: self.sendDraft()
            case .previousPrompt: self.recallPreviousPrompt()
            case .newChat: self.newChat()
            case .stop: self.stop()
            default: break
            }
        }
    }

    /// The send key: the draft goes to the agent or the API.
    func sendDraft() {
        guard confirmation == nil, consentRequest == nil else { return }
        if usesOpenAIChat {
            openAIChat.send(openAIConnection, workspace: localWorkspace)
        } else {
            session.send()
        }
    }

    /// ↑ in an empty composer: the previous prompt.
    func recallPreviousPrompt() {
        _ = usesOpenAIChat ? openAIChat.recallPreviousPrompt() : session.recallPreviousPrompt()
        if presentsWindow { requestComposerFocus() }
    }

    /// Esc: stops the reply.
    func stop() {
        if usesOpenAIChat { openAIChat.stop() } else { session.stop() }
    }

    /// Toggles agent tools for the current Chat session and reconnects if active.
    func toggleChatTools() {
        guard mode == .chat, !usesOpenAIChat else { return }
        guard session.phase == .ready || session.phase == .disconnected else { return }
        let next = !effectiveAllowTools
        toolsOverrideForSession = (next == allowToolsPermanently) ? nil : next
        if session.phase == .ready {
            session.reconnectKeepingTranscript()
        }
    }

    /// Called by the view when the user picks a different agent from the composer menu.
    func agentSelectionChanged() {
        guard !isSwitchingProgrammatically else { return }
        preferences.agent = selectedAgent
        session.initialModel = configuredModel ?? preferences.model
        session.initialEffort = configuredEffort ?? preferences.effort
        injectedSetupPrompt = false
        // The kit's menu clears the chat with the old agent; the conversation is still open.
        refillClearedChat()
        guard consentRequest == nil else { return }
        if customClientFactory == nil, case .needsACPAdapter = selectedAgent.detectAvailability() {
            return
        }
        if !usesOpenAIChat && (isVisible || customClientFactory != nil) && session.phase == .disconnected {
            session.connect()
        }
    }

    func shutdown() async {
        capture()
        openAIChat.reset()
        preferences.record(from: session)
        await session.shutdown()
    }

    // MARK: - Conversations

    /// A reply is arriving, or a question waits for the agent to start.
    var isReplying: Bool {
        guard mode == .chat else { return false }
        if usesOpenAIChat { return openAIChat.pendingPrompt != nil }
        switch session.phase {
        case .replying, .stopping: return true
        case .connecting: return questionWaitsForAgent
        default: return false
        }
    }

    /// Who gets the next question of Chat mode; nil without a usable API connection.
    var provider: ChattaProvider? {
        guard chatProvider == .openAICompatible else {
            return ChattaProvider(kind: .acp, id: selectedAgent.id, name: selectedAgent.name)
        }
        guard let openAIConnection, let endpoint = try? OpenAIChatEndpoint(openAIConnection.baseURL) else { return nil }
        return ChattaProvider(kind: .openAICompatible, id: endpoint.completionsURL.absoluteString, name: endpoint.serverName)
    }

    /// Non-nil while the selected conversation may not go to the current provider. The window then
    /// shows it without a composer, so no path can send it.
    var consentRequest: ChattaConsentRequest? {
        guard mode == .chat, let conversation = archive.history.selected, let next = provider else { return nil }
        if let previous = conversation.provider, previous.isSame(as: next) { return nil }
        if let approved = approvedProviders[conversation.id], approved.isSame(as: next) { return nil }
        return ChattaConsentRequest(from: conversation.provider, to: next)
    }

    /// The earlier messages do not all fit; the saved conversation is complete.
    var contextLimit: ChattaContext.Limit? {
        guard mode == .chat, consentRequest == nil else { return nil }
        return usesOpenAIChat ? openAIChat.contextLimit : agentContextLimit
    }

    /// Opens a saved conversation from this Mac. Nothing is sent and no agent starts.
    func openConversation(_ id: UUID) {
        guard archive.history[id] != nil, id != archive.history.selectedID else { return }
        go(to: .conversation(id))
    }

    /// The mode buttons of the window.
    func chooseMode(_ next: ChattaMode) {
        guard next != mode else { return }
        go(to: .mode(next, setupPrompt: nil))
    }

    func requestDelete(_ id: UUID) {
        guard archive.history[id] != nil else { return }
        confirmation = .delete(id)
    }

    /// Stay with the reply, or keep the chat.
    func cancelConfirmation() {
        confirmation = nil
        if presentsWindow { requestComposerFocus() }
    }

    /// Stop and switch, or delete.
    func confirm() {
        guard let confirmation else { return }
        self.confirmation = nil
        switch confirmation {
        case .stopReply(let destination): move(to: destination)
        case .delete(let id): deleteConversation(id)
        }
    }

    /// The person agrees that the current provider gets the selected conversation, with the next question.
    func approveHistory() {
        guard let request = consentRequest, let id = archive.history.selectedID else { return }
        approvedProviders[id] = request.to
        if !usesOpenAIChat && session.phase == .disconnected && (isVisible || customClientFactory != nil) { session.connect() }
        if presentsWindow { requestComposerFocus() }
    }

    /// The person refuses: the conversation stays here, and a blank chat opens with the current provider.
    func declineHistory() {
        guard consentRequest != nil else { return }
        move(to: .newChat)
    }

    /// The agent the selected conversation was with, when Chatta can go back to it.
    var previousAgent: ACPAgentPreset? {
        guard chatProvider == .acp, let from = consentRequest?.from, from.kind == .acp else { return nil }
        return ACPAgentPreset.named(from.id)
    }

    func returnToPreviousAgent() {
        guard let previousAgent else { return }
        selectedAgent = previousAgent
        agentSelectionChanged()
    }

    func dismissMissingAttachments() { missingAttachments = [] }

    private func go(to destination: ChattaDestination) {
        loadHistory()
        if isReplying {
            confirmation = .stopReply(destination)
        } else {
            move(to: destination)
        }
    }

    private func move(to destination: ChattaDestination) {
        if case .mode(let next, let setupPrompt) = destination {
            setMode(next)
            if next == .configure { nextSetupPrompt = setupPrompt }
            return
        }
        leaveConversation()
        if case .conversation(let id) = destination {
            archive.select(id)
            showSelected()
        } else {
            let previous = archive.history.selectedID
            archive.select(nil)
            if !keepsHistory, let previous {
                _ = archive.delete(previous)
                drafts[previous] = nil
                approvedProviders[previous] = nil
            }
            drafts[nil] = nil
            showSelected()
            if !usesOpenAIChat && (presentsWindow || customClientFactory != nil) { session.connect() }
        }
        if presentsWindow { requestComposerFocus() }
    }

    private func deleteConversation(_ id: UUID) {
        let wasOpen = archive.history.selectedID == id
        guard archive.delete(id) else { return }
        drafts[id] = nil
        approvedProviders[id] = nil
        // The open chat goes at once, with its reply: nothing may write the file again.
        if wasOpen { showSelected() }
    }

    /// Reads the saved conversations once and reopens the last one, unless a chat is already going.
    private func loadHistory() {
        guard !archive.isLoaded else { return }
        archive.load()
        guard mode == .chat, archive.history.selected != nil else { return }
        if record.isEmpty {
            drafts[archive.history.selectedID] = usesOpenAIChat ? openAIChat.draft : session.draft
            showSelected()
        } else {
            archive.select(nil)
        }
    }

    /// Saves the open conversation, with the text a reply has so far, and its unsent draft.
    private func leaveConversation() {
        capture()
        // A question that went back to the composer is already in the conversation.
        let draft = usesOpenAIChat
            ? (openAIChat.draft == openAIChat.unanswered ? "" : openAIChat.draft) : session.draft
        drafts[archive.history.selectedID] = draft.isEmpty ? nil : draft
    }

    /// Puts the selected conversation, or a blank chat, into the backend in use. It ends the previous
    /// client or request, so late text of another conversation has nowhere to go.
    private func showSelected() {
        captureTask?.cancel()
        captureTask = nil
        lastCapture = nil
        nextSetupPrompt = nil
        toolsOverrideForSession = nil
        injectedSetupPrompt = false
        let saved = archive.history.selected
        let messages = saved?.messages ?? []
        let draft = drafts[saved?.id] ?? ""
        missingAttachments = saved?.attachmentNames ?? []
        agentContextLimit = nil
        if usesOpenAIChat {
            if session.phase != .disconnected || !session.messages.isEmpty { session.disconnect() }
            openAIChat.restore(messages)
            openAIChat.draft = draft
        } else {
            openAIChat.reset()
            restoreTranscript(messages)
            session.draft = draft
            agentContextLimit = ChattaContext.prompt(for: "", earlier: messages, maxBytes: ACPClient.maxPromptBytes).limit
        }
    }

    /// The kit clears its chat on Disconnect, Cancel, Reconnect and a change of agent. That is not a
    /// deletion: the conversation comes back, and a connection that was starting starts again.
    private func refillClearedChat() {
        guard mode == .chat, !usesOpenAIChat, session.messages.isEmpty,
              let saved = archive.history.selected else { return }
        let connecting = session.phase == .connecting
        let draft = session.draft
        restoreTranscript(saved.messages)
        session.draft = draft
        if connecting && consentRequest == nil { session.connect() }
    }

    /// Shows saved messages in the agent's chat. None of them is being sent, also not a last question
    /// without an answer.
    private func restoreTranscript(_ messages: [ChattaMessage]) {
        questionWaitsForAgent = false
        session.restoreTranscript(Self.entries(messages))
    }

    private static func entries(_ messages: [ChattaMessage]) -> [AgentChatSession.TranscriptEntry] {
        messages.map {
            .init(isUser: $0.role == .user, text: $0.text, attachmentNames: $0.attachmentNames, isInterrupted: $0.isInterrupted)
        }
    }

    private static func messages(_ entries: [AgentChatSession.TranscriptEntry]) -> [ChattaMessage] {
        entries.map {
            ChattaMessage($0.isUser ? .user : .assistant, $0.text, attachmentNames: $0.attachmentNames,
                          isInterrupted: !$0.isUser && $0.isInterrupted)
        }
    }

    /// The open chat as it is now. Thoughts and tool calls are not part of it.
    private var record: [ChattaMessage] {
        usesOpenAIChat ? openAIChat.record : Self.messages(session.transcript)
    }

    /// Follows both backends: the kit's view talks to its session directly.
    private func observeChat() {
        withObservationTracking {
            _ = (session.phase, session.messages.count, session.messages.last?.text)
            _ = (openAIChat.messages.count, openAIChat.pendingPrompt, openAIChat.partialReply, openAIChat.unanswered)
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.chatChanged()
                self?.observeChat()
            }
        }
    }

    /// A new question or answer and the end of a reply are saved at once, a growing answer now and then.
    private func chatChanged() {
        if session.phase != .connecting { questionWaitsForAgent = false }
        guard mode == .chat else { return }
        refillClearedChat()
        let count = record.count
        if isReplying, let lastCapture, lastCapture.count == count {
            let wait = streamSaveInterval - (ContinuousClock.now - lastCapture.at)
            if wait > .zero {
                guard captureTask == nil else { return }
                captureTask = Task { [weak self] in
                    try? await Task.sleep(for: wait)
                    guard !Task.isCancelled else { return }
                    self?.capture()
                }
                return
            }
        }
        capture()
    }

    /// Writes the open chat to its conversation; the first question creates it.
    private func capture() {
        captureTask?.cancel()
        captureTask = nil
        guard mode == .chat else { return }
        let current = record
        // Longest first: a key can be the beginning of another one.
        let secrets = openAIChat.usedKeys.sorted { $0.count > $1.count }
        let messages = current.compactMap { $0.archived(secrets: secrets) }
        guard !messages.isEmpty else { return }
        loadHistory()
        lastCapture = (.now, current.count)
        let id = archive.history.selectedID ?? UUID()
        // Without consent the record keeps naming the provider that has the history.
        let provider = consentRequest == nil ? provider : archive.history[id]?.provider
        let model = usesOpenAIChat ? openAIConnection?.model : session.models?.current ?? session.initialModel
        archive.record(messages, in: id, provider: provider, model: model)
    }

    // MARK: - Prompts

    /// The kit prepares a prompt only to send it, from any button or key of its view; a plain connect
    /// prepares none. Without a running agent it then starts one, unless the prompt is too large.
    private func sending(_ prompt: String) -> String {
        if session.phase == .disconnected {
            questionWaitsForAgent = prompt.utf8.count <= ACPClient.maxPromptBytes
        }
        return prompt
    }

    /// Configure Ting gives each agent session its setup instructions once; Chat sends the text as it is.
    private func setupPrompt(for text: String) -> String {
        let first = !injectedSetupPrompt || nextSetupPrompt != nil
        let prepared = ChattaPrompt.prepare(
            userMessage: text,
            mode: mode,
            isFirstMessage: first,
            setupPrompt: { self.nextSetupPrompt ?? self.setupPromptProvider() }
        )
        if mode == .configure && first {
            injectedSetupPrompt = true
            nextSetupPrompt = nil
        }
        return prepared
    }

    /// A fresh agent session knows nothing: its first prompt carries the earlier turns of this
    /// conversation. The kit calls this for a new, reopened, idle or reconnected chat only.
    private func firstPrompt(for text: String, earlier: [AgentChatSession.TranscriptEntry]) -> String {
        guard mode == .chat else { return setupPrompt(for: text) }
        // The window has no composer without consent; this keeps the promise if anything else sends.
        guard consentRequest == nil else { return text }
        let context = ChattaContext.prompt(for: text, earlier: Self.messages(earlier), maxBytes: ACPClient.maxPromptBytes)
        agentContextLimit = context.limit
        return context.text
    }

    // MARK: - Window

    private static let sidebarKey = "tingChattaSidebar"

    /// Shows or hides the list of chats; the window grows and shrinks with it, so the chat keeps its width.
    func toggleSidebar() {
        guard keepsHistory else { return }
        isSidebarVisible.toggle()
        defaults.set(isSidebarVisible, forKey: Self.sidebarKey)
        guard let window else { return }
        if !isSidebarVisible { updateMinimumSize(of: window) }
        resize(window, by: isSidebarVisible ? ChattaHistoryView.width : -ChattaHistoryView.width)
        if isSidebarVisible { updateMinimumSize(of: window) }
    }

    private func updateMinimumSize(of window: ChromeWindow) {
        var size = Self.minimumBodySize
        if isSidebarVisible { size.width += ChattaHistoryView.width }
        window.contentMinSize = ChromeMetrics.windowSize(forBody: size)
    }

    /// Moves the left edge, and stays on the screen.
    private func resize(_ window: NSWindow, by width: CGFloat) {
        var frame = window.frame
        frame.size.width = max(frame.width + width, ChromeMetrics.windowSize(forBody: Self.minimumBodySize).width)
        frame.origin.x -= frame.width - window.frame.width
        if let visible = window.screen?.visibleFrame {
            frame.size.width = min(frame.width, visible.width)
            frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
        }
        window.setFrame(frame, display: window.isVisible)
    }

    /// Builds the window without putting it on screen (for layout tests).
    func prepareWindow() -> ChromeWindow {
        ensureWindow()
    }

    private var frameAutosaveName: String {
        keepsHistory ? "io.bobuk.ting.chatta" : "io.bobuk.ting.chatta-without-history"
    }
    /// The name of the window and of a blank chat.
    var title: String { (keepsHistory ? TingPanel.chatta : .chattaWithoutHistory).title }
    private static let defaultBodySize = NSSize(width: 520, height: 600)
    private static let minimumBodySize = NSSize(width: 400, height: 420)

    private func ensureWindow() -> ChromeWindow {
        if let window { return window }
        let newChatButton = StripButton(glyph: .plus, label: "New chat · ⌘N") { [weak self] _ in
            self?.newChat()
        }
        let size = ChromeMetrics.windowSize(forBody: Self.defaultBodySize)
        let win = ChromeWindow(
            contentRect: NSRect(origin: .zero, size: size),
            theme: theme,
            trailing: [newChatButton],
            resizable: true,
            showsTitle: true
        )
        win.title = title
        win.isReleasedWhenClosed = false
        win.delegate = self
        let hosting = win.setContent(AnyView(ChattaView(controller: self, theme: theme, onSettings: openSettings)))
        self.hosting = hosting
        // Keep SwiftUI layout updates (mode/agent switches, error banners, transcript growth)
        // from pushing Auto Layout size constraints into the NSWindow frame.
        hosting.sizingOptions = []
        if !win.setFrameUsingName(frameAutosaveName) {
            win.center()
        } else if let screen = win.screen ?? NSScreen.main {
            let visible = screen.visibleFrame
            if win.frame.height > visible.height + 1 || win.frame.width > visible.width + 1 {
                win.setContentSize(size)
                win.center()
            } else {
                win.setFrame(win.constrainFrameRect(win.frame, to: screen), display: false)
            }
        }
        // The first window with the list of chats: the saved size had no room for it.
        if isSidebarVisible, defaults.object(forKey: Self.sidebarKey) == nil {
            resize(win, by: ChattaHistoryView.width)
            defaults.set(true, forKey: Self.sidebarKey)
        }
        updateMinimumSize(of: win)
        win.setFrameAutosaveName(frameAutosaveName)
        window = win
        return win
    }

    /// Closing hides the window while keeping the session alive until idleTimeout or Quit; without
    /// history it ends the chat.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard keepsHistory else {
            sender.orderOut(nil)
            forget()
            return false
        }
        capture()
        preferences.record(from: session)
        sender.orderOut(nil)
        return false
    }

    /// Ends a chat without history: stops the agent and lets go of the window, whose views hold this
    /// controller. The close button's own event ends first.
    private func forget() {
        onForget?()
        Task {
            await shutdown()
            window?.delegate = nil
            // SwiftUI keeps the last root view of a removed hosting view, and with it the chat.
            hosting?.rootView = AnyView(EmptyView())
            hosting?.layoutSubtreeIfNeeded()
            window?.removeContent()
            window?.close()
            (hosting, window) = (nil, nil)
        }
    }

    // MARK: - ACP Launch

    private func currentAccessPolicy() -> ACPAccessPolicy {
        switch mode {
        case .chat:
            return effectiveAllowTools ? .tools(autoApproveTools: true) : .textOnly
        case .configure:
            let dir = configDirectory
            let additional = ChattaPrompt.configureAdditionalRoots(
                configDirectory: dir,
                microAppsFolder: microAppsFolderURL(),
                resourcesDirectory: resourcesDirectory()
            )
            return .workspace(allowWrite: true, autoApproveTools: true, additionalRoots: additional)
        }
    }

    private func makeDefaultClient(access: ACPAccessPolicy) throws -> ACPClient {
        let directory: URL
        switch mode {
        case .chat:
            let scratch = FileManager.default.temporaryDirectory
                .appendingPathComponent("io.bobuk.ting.chatta", isDirectory: true)
            try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            directory = scratch
        case .configure:
            let dir = configDirectory
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            directory = dir
        }
        let launch = try selectedAgent.launch(
            in: directory,
            sandboxed: sandboxed,
            access: access,
            clientName: "ting"
        )
        return ACPClient(launch: launch)
    }
}
