// SwiftUI body of the Chatta ChromeWindow: mode bar + BobukKit's AgentChatView + shortcut footer.
import BobukCore
import BobukUI
import SwiftUI
import TingCore

struct ChattaView: View {
    @Bindable var controller: ChattaController
    let theme: ThemeStore
    var onSettings: () -> Void

    private var emptyTitle: String {
        switch controller.mode {
        case .chat: controller.title
        case .configure: "Configure Ting"
        }
    }

    private var intro: String {
        switch controller.mode {
        case .chat where !controller.keepsHistory:
            "Ting does not save this chat. Closing the window or starting a new chat forgets it. The agent may keep its own copy."
        case .chat:
            controller.effectiveAllowTools
                ? "Conversation with your local ACP agent (built-in tools enabled) — drop files or paste images."
                : "Quick conversation with your local ACP agent — drop files or paste images."
        case .configure:
            "Ask Chatta to edit bindings, adjust settings, or write and check micro-apps in your Ting folder."
        }
    }

    private var starters: [String] {
        switch controller.mode {
        case .chat:
            [
                "Explain a tricky error or log snippet",
                "Draft a short, clear message",
                "Compare two approaches briefly",
            ]
        case .configure:
            [
                "Write a new micro-app that summarizes the clipboard",
                "Add a key binding to open a website or app",
                "Review my config.json and micro-apps for issues",
            ]
        }
    }

    var body: some View {
        let tokens = theme.tokens
        VStack(spacing: 0) {
            modeBar(tokens: tokens)
            Divider()
            HStack(spacing: 0) {
                if controller.mode == .chat && controller.isSidebarVisible {
                    ChattaHistoryView(controller: controller, archive: controller.archive, tokens: tokens)
                        .frame(width: ChattaHistoryView.width - 1)
                    Divider()
                }
                VStack(spacing: 0) {
                    ChattaNotices(controller: controller, archive: controller.archive, tokens: tokens)
                    chat(tokens: tokens)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .disabled(controller.confirmation != nil)
            .overlay {
                if let confirmation = controller.confirmation {
                    ChattaConfirmationCard(controller: controller, confirmation: confirmation, tokens: tokens)
                }
            }
            Divider()
            // The send key and Esc; ↑ and ⌘N are in the actions menu (#99), which the gear and ⌘K open.
            ShortcutHintFooter(
                hints: controller.panelActions().footerHints,
                palette: tokens.pickerPalette(),
                settings: .actions(controller.showActions)
            )
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(tokens.elevatedColor.opacity(0.35))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(tokens.panelColor)
        .themedSurface(theme)
        .onChange(of: controller.selectedAgent) { _, _ in
            controller.agentSelectionChanged()
        }
        .onChange(of: controller.session.models?.current) { _, _ in
            controller.recordPreferences()
        }
        .onChange(of: controller.session.efforts?.current) { _, _ in
            controller.recordPreferences()
        }
        .background {
            Button("") { controller.newChat() }
                .keyboardShortcut("n", modifiers: .command)
                .hidden()
            Button("") {
                // Held after it closed the menu, ⌘K does not open it again.
                if let event = NSApp.currentEvent, event.type == .keyDown, event.isARepeat { return }
                controller.showActions()
            }
                .keyboardShortcut("k", modifiers: .command)
                .hidden()
            // Text zoom, as in any macOS text view: ⌘+ (also ⌘= without Shift), ⌘−, ⌘0.
            Button("") { controller.zoom(by: 1) }
                .keyboardShortcut("+", modifiers: .command)
                .hidden()
            Button("") { controller.zoom(by: 1) }
                .keyboardShortcut("=", modifiers: .command)
                .hidden()
            Button("") { controller.zoom(by: -1) }
                .keyboardShortcut("-", modifiers: .command)
                .hidden()
            Button("") { controller.zoom(by: nil) }
                .keyboardShortcut("0", modifiers: .command)
                .hidden()
        }
    }

    /// The conversation: read-only while it may not go to the current provider.
    @ViewBuilder private func chat(tokens: ThemeTokens) -> some View {
        if controller.mode == .chat, let saved = controller.archive.history.selected,
           controller.consentRequest != nil || controller.provider == nil {
            ChattaSavedChat(controller: controller, conversation: saved, tokens: tokens, onSettings: onSettings)
        } else if controller.usesOpenAIChat {
            OpenAIChatView(controller: controller, chat: controller.openAIChat, tokens: tokens, onSettings: onSettings)
        } else {
            AgentChatView(
                session: controller.session,
                agent: controller.selectedAgent.name,
                intro: intro,
                emptyTitle: emptyTitle,
                placeholder: controller.mode == .configure ? "Describe a Ting change or micro-app…" : "Message…",
                starters: starters,
                sandboxed: $controller.sandboxed,
                agents: ACPAgentPreset.all,
                selectedAgent: $controller.selectedAgent,
                workingDirectory: controller.mode == .configure ? controller.configDirectory : nil,
                tokens: tokens
            )
            .chatTextScale(controller.textScale)
            .chatSendKey(controller.sendKey)
        }
    }

    private func modeBar(tokens: ThemeTokens) -> some View {
        HStack(spacing: 8) {
            if controller.mode == .chat && controller.keepsHistory {
                Button { controller.toggleSidebar() } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 13))
                        .foregroundStyle(controller.isSidebarVisible ? tokens.inkColor : tokens.mutedColor)
                        .frame(width: 26, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut("s", modifiers: [.command, .control])
                .help(controller.isSidebarVisible ? "Hide Chats · ⌃⌘S" : "Show Chats · ⌃⌘S")
                .accessibilityLabel(controller.isSidebarVisible ? "Hide Chats" : "Show Chats")
            }
            if controller.keepsHistory {
                HStack(spacing: 2) {
                    ForEach(ChattaMode.allCases) { item in
                        let active = controller.mode == item
                        Button {
                            controller.chooseMode(item)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: item == .chat ? "bubble.left" : "wrench.and.screwdriver")
                                    .font(.system(size: 10.5))
                                Text(item.title)
                                    .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 24)
                            .foregroundStyle(active ? tokens.inkColor : tokens.mutedColor)
                            .background(
                                active ? tokens.elevatedColor : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                            .overlay {
                                if active {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(tokens.lineColor, lineWidth: 1)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
                .padding(2)
                .background(tokens.fieldColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(tokens.lineColor, lineWidth: 1)
                }
            } else {
                Label("Not saved", systemImage: TingPanel.chattaWithoutHistory.symbol)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(tokens.mutedColor)
                    .frame(height: 28)
                    .help("Ting does not save this chat. Closing the window or starting a new chat forgets it.")
            }

            Spacer(minLength: 8)

            if controller.mode == .configure {
                Picker("Configure Ting provider", selection: Binding(
                    get: { controller.useLocalModelForConfigure },
                    set: { controller.selectLocalConfigureModel($0) }
                )) {
                    Text("ACP agent").tag(false)
                    Text("Local API model").tag(true).disabled(!controller.hasLocalModel)
                }
                .labelsHidden()
                .fixedSize()
                .help("To use a local model, save a local API connection in Settings › Chatta.")
            } else if controller.usesOpenAIChat {
                Text("OpenAI-compatible API")
                    .font(.system(size: 11))
                    .foregroundStyle(tokens.mutedColor)
            } else {
                chatToolsButton(tokens: tokens)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func chatToolsButton(tokens: ThemeTokens) -> some View {
        let enabled = controller.effectiveAllowTools
        let sessionOnly = controller.toolsOverrideForSession == true && !controller.allowToolsPermanently
        let label = !enabled ? "Tools off" : (sessionOnly ? "Tools · Session" : "Tools on")
        let canToggle = controller.session.phase == .ready || controller.session.phase == .disconnected
        return Button {
            controller.toggleChatTools()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: enabled ? "wrench.fill" : "wrench")
                    .font(.system(size: 10))
                Text(label)
                    .font(.system(size: 11, weight: enabled ? .medium : .regular))
            }
            .foregroundStyle(enabled ? tokens.accentColor : tokens.mutedColor)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(
                enabled ? tokens.accentSurfaceColor : Color.clear,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(enabled ? tokens.accentColor.opacity(0.35) : tokens.lineColor, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .disabled(!canToggle)
        .help(enabled
              ? "Built-in agent tools (such as web search) are enabled for this session. Click to turn off."
              : "Built-in agent tools are off. Click to enable for this session, or change the default in Settings › Chatta.")
    }
}
