// The saved conversations of Chatta's Chat mode: the list the sidebar shows, and its files.
import Foundation
import Observation
import TingCore

/// Every change is made in memory first and then written, so a full disk loses nothing while Ting
/// runs: what could not be written is written again with the next change or by `retry()`.
@MainActor
@Observable
final class ChattaArchive {
    private(set) var history = ChattaHistory()
    private(set) var isLoaded = false
    /// The last write failed; earlier saved text is still in its file.
    private(set) var saveError: String?
    /// A problem to read once: damaged files, or a chat that could not be deleted.
    private(set) var problem: String?
    var searchText = ""
    private(set) var renamingID: UUID?
    var renameText = ""

    /// nil keeps the conversations in memory only (tests).
    @ObservationIgnored let store: ChattaHistoryStore?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var unsaved: Set<UUID> = []
    @ObservationIgnored private var selectionIsUnsaved = false

    init(store: ChattaHistoryStore?, now: @escaping () -> Date = Date.init) {
        self.store = store
        self.now = now
    }

    /// What the sidebar lists: everything, or the chats that match the search. All local.
    var rows: [ChattaConversation] { history.search(searchText) }

    func load() {
        guard !isLoaded else { return }
        isLoaded = true
        guard let store else { return }
        do {
            let loaded = try store.load()
            history = loaded.history
            if !loaded.unreadable.isEmpty {
                let count = loaded.unreadable.count
                problem = "Ting could not read \(count == 1 ? "one saved chat" : "\(count) saved chats") and left "
                    + "\(count == 1 ? "its file" : "their files") unchanged in \(store.directory.path)."
            }
        } catch {
            problem = "Ting could not read the saved chats: \(error.localizedDescription)"
        }
    }

    /// Records the messages of a conversation and selects it.
    func record(_ messages: [ChattaMessage], in id: UUID, provider: ChattaProvider?, model: String?) {
        if history.record(messages, in: id, provider: provider, model: model, at: now()) { unsaved.insert(id) }
        select(id)
    }

    /// nil: a blank chat, which is not a conversation until its first question.
    func select(_ id: UUID?) {
        if history.selectedID != id {
            history.select(id)
            selectionIsUnsaved = true
        }
        write()
    }

    func beginRename(_ id: UUID) {
        guard let conversation = history[id] else { return }
        renameText = conversation.title
        renamingID = id
    }

    func endRename(save: Bool) {
        guard let id = renamingID else { return }
        renamingID = nil
        guard save, history.rename(id, to: renameText) else { return }
        unsaved.insert(id)
        write()
    }

    /// Removes one conversation, its file first. False: the file stays, and so does the chat.
    func delete(_ id: UUID) -> Bool {
        do {
            try store?.delete(id)
        } catch {
            problem = "Ting could not delete “\(history[id]?.title ?? "the chat")”: \(error.localizedDescription)"
            return false
        }
        if renamingID == id { renamingID = nil }
        if history.selectedID == id { selectionIsUnsaved = true }
        unsaved.remove(id)
        history.remove(id)
        write()
        return true
    }

    func retry() { write() }

    func dismissProblem() { problem = nil }

    private func write() {
        guard let store else { return }
        guard !unsaved.isEmpty || selectionIsUnsaved else {
            if saveError != nil { saveError = nil }
            return
        }
        do {
            for conversation in history.conversations where unsaved.contains(conversation.id) {
                try store.save(conversation)
                unsaved.remove(conversation.id)
            }
            if selectionIsUnsaved {
                try store.saveSelection(history.selectedID)
                selectionIsUnsaved = false
            }
            if saveError != nil { saveError = nil }
        } catch {
            saveError = "Ting could not save this chat: \(error.localizedDescription) What was saved before is unchanged."
        }
    }
}
