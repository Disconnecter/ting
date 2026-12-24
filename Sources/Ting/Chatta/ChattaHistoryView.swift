// The saved chats in the Chatta window: the sidebar, and what the window says and asks about them.
import BobukCore
import BobukUI
import SwiftUI
import TingCore

/// The sidebar of Chat mode: search, New Chat and the conversations, newest activity first.
struct ChattaHistoryView: View {
    static let width: CGFloat = 220

    let controller: ChattaController
    @Bindable var archive: ChattaArchive
    let tokens: ThemeTokens

    var body: some View {
        let rows = archive.rows
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                PickerSearchField(text: $archive.searchText, placeholder: "Search chats",
                                  accessibilityLabel: "Search chats", palette: tokens.pickerPalette())
                GlyphButton(.plus, label: "New Chat", help: "New Chat · ⌘N", palette: tokens.pickerPalette(), size: 24) {
                    controller.newChat()
                }
            }
            .padding(8)
            if rows.isEmpty {
                Text(archive.history.conversations.isEmpty ? "Your chats appear here. They are saved on this Mac."
                     : "No chat contains “\(archive.searchText)”.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(tokens.mutedColor)
                    .multilineTextAlignment(.center)
                    .padding(16)
                    .frame(maxHeight: .infinity, alignment: .top)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(rows) { conversation in
                            ChattaHistoryRow(controller: controller, archive: archive, conversation: conversation, tokens: tokens)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 8)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(tokens.elevatedColor.opacity(0.35))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Chats")
    }
}

private struct ChattaHistoryRow: View {
    let controller: ChattaController
    @Bindable var archive: ChattaArchive
    let conversation: ChattaConversation
    let tokens: ThemeTokens
    @State private var hovering = false
    @FocusState private var renaming: Bool

    private var isSelected: Bool { archive.history.selectedID == conversation.id }

    var body: some View {
        if archive.renamingID == conversation.id {
            TextField("Chat name", text: $archive.renameText)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12))
                .focused($renaming)
                .onSubmit { archive.endRename(save: true) }
                .onExitCommand { archive.endRename(save: false) }
                .onAppear { renaming = true }
                .onChange(of: renaming) { _, focused in if !focused { archive.endRename(save: true) } }
                .padding(6)
        } else {
            Button { controller.openConversation(conversation.id) } label: { label }
                .buttonStyle(.plain)
                .overlay(alignment: .bottomTrailing) { if hovering { actions } }
                .onHover { hovering = $0 }
                .contextMenu {
                    Button("Rename…") { archive.beginRename(conversation.id) }
                    Button("Delete…", role: .destructive) { controller.requestDelete(conversation.id) }
                }
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityAction(named: "Rename") { archive.beginRename(conversation.id) }
                .accessibilityAction(named: "Delete") { controller.requestDelete(conversation.id) }
        }
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(conversation.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(tokens.inkColor)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(ChattaHistory.activityLabel(conversation.activeAt))
                    .font(.system(size: 10))
                    .foregroundStyle(tokens.mutedColor)
                    .fixedSize()
            }
            Text(conversation.excerpt)
                .font(.system(size: 11))
                .foregroundStyle(tokens.mutedColor)
                .lineLimit(1)
            if isSelected && controller.isReplying {
                status("Replying…", "ellipsis.bubble")
            } else if conversation.isInterrupted {
                status("Interrupted", "stop.circle")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isSelected ? tokens.selectionColor : hovering ? tokens.hoverColor : .clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(Rectangle())
    }

    private func status(_ text: String, _ image: String) -> some View {
        Label(text, systemImage: image)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(tokens.mutedColor)
    }

    /// The menu of the row for the pointer; the context menu and accessibility actions do the same.
    private var actions: some View {
        Menu {
            Button("Rename…") { archive.beginRename(conversation.id) }
            Button("Delete…", role: .destructive) { controller.requestDelete(conversation.id) }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 22, height: 18)
        .background(tokens.elevatedColor, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .padding(4)
        .accessibilityHidden(true)
    }
}

/// Lines above the chat: a failed save, damaged files, a shortened context, lost attachments.
struct ChattaNotices: View {
    let controller: ChattaController
    let archive: ChattaArchive
    let tokens: ThemeTokens

    var body: some View {
        if controller.mode == .chat {
            VStack(spacing: 0) {
                if let error = archive.saveError {
                    notice(error, image: "exclamationmark.triangle.fill", color: tokens.dangerColor) {
                        Button("Try Again") { archive.retry() }
                            .buttonStyle(QuietButtonStyle(palette: tokens.pickerPalette(), height: 22))
                    }
                }
                if let problem = archive.problem {
                    notice(problem, image: "exclamationmark.triangle.fill", color: tokens.dangerColor) {
                        dismiss { archive.dismissProblem() }
                    }
                }
                if let limit = controller.contextLimit, let provider = controller.provider {
                    notice("This chat is too long to send in full. \(provider.name) gets only its newest part "
                           + "(\(limit.included) of \(limit.total) earlier messages); the whole chat stays " + (controller.keepsHistory ? "saved here." : "in this window."),
                           image: "scissors", color: tokens.accentColor) { EmptyView() }
                }
                if !controller.missingAttachments.isEmpty {
                    notice("Attachments are not saved, only their names. To use them again, attach "
                           + controller.missingAttachments.joined(separator: ", ") + ".",
                           image: "paperclip", color: tokens.accentColor) {
                        dismiss { controller.dismissMissingAttachments() }
                    }
                }
            }
        }
    }

    private func dismiss(_ action: @escaping () -> Void) -> some View {
        GlyphButton(.close, label: "Dismiss", palette: tokens.pickerPalette(), size: 20, action: action)
    }

    private func notice(_ text: String, image: String, color: Color, @ViewBuilder action: () -> some View) -> some View {
        HStack(spacing: 8) {
            Image(systemName: image)
                .foregroundStyle(color)
                .accessibilityHidden(true)
            Text(text)
                .foregroundStyle(tokens.inkColor)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            action()
        }
        .font(.system(size: 11.5))
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(color.opacity(tokens.isDark ? 0.14 : 0.08))
    }
}

/// A saved chat that cannot go on yet: its text, and below it the question who may receive it.
struct ChattaSavedChat: View {
    let controller: ChattaController
    let conversation: ChattaConversation
    let tokens: ThemeTokens
    let onSettings: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ChattaTurns(turns: OpenAIChatSession.turns(conversation.messages), model: conversation.model ?? "",
                                textScale: controller.textScale, tokens: tokens)
                }
                .font(.system(size: 13 * controller.textScale))
                .padding(16)
            }
            .chatTextScale(controller.textScale)
            .defaultScrollAnchor(.bottom)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                if let request = controller.consentRequest {
                    consent(request)
                } else {
                    Text("Set up an API connection to continue this chat.")
                        .font(.system(size: 13, weight: .semibold))
                    Button("Open Chatta Settings", action: onSettings)
                        .buttonStyle(QuietButtonStyle(palette: tokens.pickerPalette(), prominent: true, height: 26))
                }
            }
            .foregroundStyle(tokens.inkColor)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tokens.accentSurfaceColor)
        }
    }

    @ViewBuilder private func consent(_ request: ChattaConsentRequest) -> some View {
        let palette = tokens.pickerPalette()
        Text("Send this chat to \(request.toName)?")
            .font(.system(size: 13, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
        Text("It was with \(request.fromName). If you continue, its earlier messages go to "
             + "\(request.toName) with your next question. Nothing is sent until then.")
            .font(.system(size: 12))
            .foregroundStyle(tokens.mutedColor)
            .fixedSize(horizontal: false, vertical: true)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { consentButtons(request, palette: palette) }
            VStack(alignment: .leading, spacing: 6) { consentButtons(request, palette: palette) }
        }
    }

    @ViewBuilder private func consentButtons(_ request: ChattaConsentRequest, palette: PickerPalette) -> some View {
        Button("Continue with \(request.toName)") { controller.approveHistory() }
            .buttonStyle(QuietButtonStyle(palette: palette, prominent: true, height: 26))
        if let agent = controller.previousAgent {
            Button("Use \(agent.name)") { controller.returnToPreviousAgent() }
                .buttonStyle(QuietButtonStyle(palette: palette, height: 26))
        }
        Button("Don’t Send, New Chat") { controller.declineHistory() }
            .buttonStyle(QuietButtonStyle(palette: palette, height: 26))
    }
}

/// Stop the reply, or delete a chat: asked inside the window, over the dimmed chat.
struct ChattaConfirmationCard: View {
    let controller: ChattaController
    let confirmation: ChattaConfirmation
    let tokens: ThemeTokens

    private var text: (title: String, message: String, stay: String, act: String) {
        switch confirmation {
        case .stopReply where !controller.keepsHistory:
            ("A reply is still arriving", "If you start a new chat now, Ting stops the reply and forgets this chat.",
             "Stay", "Stop and Start New")
        case .stopReply:
            ("A reply is still arriving", "If you switch now, Ting stops it and keeps the text received so far in its chat.",
             "Stay", "Stop and Switch")
        case .delete(let id):
            ("Delete “\(controller.archive.history[id]?.title ?? "this chat")”?",
             "Ting removes this chat from this Mac. You cannot undo it. Copies the provider keeps are not affected.",
             "Cancel", "Delete")
        }
    }

    var body: some View {
        let text = text
        let palette = tokens.pickerPalette()
        ZStack {
            tokens.panelColor.opacity(0.7)
            VStack(alignment: .leading, spacing: 10) {
                Text(text.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tokens.inkColor)
                    .accessibilityAddTraits(.isHeader)
                Text(text.message)
                    .font(.system(size: 12))
                    .foregroundStyle(tokens.mutedColor)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Button(text.stay) { controller.cancelConfirmation() }
                        .buttonStyle(QuietButtonStyle(palette: palette, height: 26))
                        .keyboardShortcut(.cancelAction)
                    Button(text.act) { controller.confirm() }
                        .buttonStyle(QuietButtonStyle(palette: palette, prominent: true, height: 26,
                                                      prominentFill: tokens.dangerNSColor))
                }
            }
            .padding(16)
            .frame(width: 320)
            .background(tokens.elevatedColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(tokens.strokeColor, lineWidth: 1)
            }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
    }
}
