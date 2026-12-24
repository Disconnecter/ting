// Saved Chatta conversations: the records, the rules of the list (titles, order, search), what a
// provider receives of an earlier conversation, and the files. No AppKit, no network.
import BobukCore
import Foundation

/// Who received a conversation: an ACP agent or an API address. Never holds a key.
public struct ChattaProvider: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case acp, openAICompatible }

    public let kind: Kind
    /// The agent preset id, or the normalized Chat Completions URL.
    public let id: String
    /// What the person reads: "Codex" or "localhost:11434".
    public let name: String

    public init(kind: Kind, id: String, name: String) {
        self.kind = kind
        self.id = id
        self.name = name
    }

    /// The name, or the whole address when `other` is another path of the same server.
    public func name(besides other: ChattaProvider?) -> String {
        guard kind == .openAICompatible, let other, other.name == name, !isSame(as: other) else { return name }
        return id.replacingOccurrences(of: "/chat/completions", with: "")
    }

    /// The same recipient, whatever it is called now.
    public func isSame(as other: ChattaProvider) -> Bool { kind == other.kind && id == other.id }
}

/// One question or answer as it is saved: the visible text and the names of its attachments.
/// Reasoning, tool calls, tool approvals and attachment contents have no place here on purpose.
public struct ChattaMessage: Codable, Equatable, Sendable {
    public enum Role: String, Codable, Sendable { case user, assistant }

    public var role: Role
    public var text: String
    public var attachmentNames: [String]
    /// The answer ended before the provider completed it.
    public var isInterrupted: Bool

    public init(_ role: Role, _ text: String, attachmentNames: [String] = [], isInterrupted: Bool = false) {
        self.role = role
        self.text = text
        self.attachmentNames = attachmentNames
        self.isInterrupted = isInterrupted
    }

    /// Keys shorter than this are placeholders of local servers ("ollama"), also ordinary words.
    static let shortestSecret = 16

    /// The message as it may be saved: no inline reasoning and none of `secrets` (the configured API
    /// keys, which a server can echo). nil when nothing is left of an answer.
    public func archived(secrets: [String] = []) -> ChattaMessage? {
        var copy = self
        if role == .assistant { copy.text = Self.withoutReasoning(text) }
        for secret in secrets where secret.count >= Self.shortestSecret {
            copy.text = copy.text.replacingOccurrences(of: secret, with: "[API key removed]")
        }
        return role == .assistant && copy.text.isEmpty ? nil : copy
    }

    /// Some local models put their reasoning before the answer as `<think>…</think>`. Without the
    /// closing tag the text is still all reasoning. A tag later in the text belongs to the answer.
    static func withoutReasoning(_ text: String) -> String {
        var rest = Substring(text)
        while true {
            let start = rest.drop(while: \.isWhitespace)
            guard let tag = ["think", "thinking"].first(where: { start.lowercased().hasPrefix("<\($0)>") }) else {
                return String(rest)
            }
            guard let end = start.range(of: "</\(tag)>", options: .caseInsensitive) else { return "" }
            rest = start[end.upperBound...].drop(while: \.isWhitespace)
        }
    }
}

public struct ChattaConversation: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public fileprivate(set) var title: String
    /// The person named it; Ting never changes this title.
    public fileprivate(set) var hasManualTitle: Bool
    public let createdAt: Date
    public fileprivate(set) var activeAt: Date
    /// Who received the latest messages, and with which model.
    public fileprivate(set) var provider: ChattaProvider?
    public fileprivate(set) var model: String?
    public fileprivate(set) var messages: [ChattaMessage]

    /// The last answer is incomplete, or the last question has none.
    public var isInterrupted: Bool {
        guard let last = messages.last else { return false }
        return last.role == .user || last.isInterrupted
    }

    /// The last message on one line, for the list.
    public var excerpt: String {
        guard let last = messages.last else { return "" }
        // The usual Markdown marks only add noise to one line of a list.
        let text = String(last.text.prefix(600)).replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "").replacingOccurrences(of: "(?m)^#{1,6} ", with: "", options: .regularExpression)
        return ChattaHistory.oneLine(text, limit: 140)
    }

    /// Every attachment name, once, in the order of the conversation.
    public var attachmentNames: [String] {
        var seen = Set<String>()
        return messages.flatMap(\.attachmentNames).filter { seen.insert($0).inserted }
    }

    func matches(_ query: String) -> Bool {
        title.range(of: query, options: .caseInsensitive) != nil
            || messages.contains { $0.text.range(of: query, options: .caseInsensitive) != nil }
    }
}

/// The conversations of Chat mode and the selected one.
public struct ChattaHistory: Equatable, Sendable {
    /// Newest activity first.
    public private(set) var conversations: [ChattaConversation]
    /// nil: a blank chat.
    public private(set) var selectedID: UUID?

    public init(conversations: [ChattaConversation] = [], selectedID: UUID? = nil) {
        self.conversations = conversations.filter { !$0.messages.isEmpty }
        self.selectedID = self.conversations.contains { $0.id == selectedID } ? selectedID : nil
        sort()
    }

    public subscript(id: UUID?) -> ChattaConversation? { conversations.first { $0.id == id } }
    public var selected: ChattaConversation? { self[selectedID] }

    /// Titles, questions and answers that contain `query`, in any letter case. An empty query is all.
    public func search(_ query: String) -> [ChattaConversation] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? conversations : conversations.filter { $0.matches(query) }
    }

    /// Replaces the messages of a conversation, or adds it. Reopening one with the same messages
    /// changes nothing, so it keeps its place and its provider. False: nothing changed.
    @discardableResult
    public mutating func record(_ messages: [ChattaMessage], in id: UUID, provider: ChattaProvider?, model: String?,
                                at date: Date) -> Bool {
        guard !messages.isEmpty else { return false }
        if let index = conversations.firstIndex(where: { $0.id == id }) {
            guard conversations[index].messages != messages else { return false }
            conversations[index].messages = messages
            conversations[index].activeAt = date
            conversations[index].provider = provider
            conversations[index].model = model
        } else {
            let question = messages.first { $0.role == .user }?.text ?? messages[0].text
            conversations.append(ChattaConversation(
                id: id, title: Self.title(from: question), hasManualTitle: false, createdAt: date, activeAt: date,
                provider: provider, model: model, messages: messages))
        }
        sort()
        return true
    }

    public mutating func select(_ id: UUID?) { selectedID = self[id]?.id }

    /// A blank name keeps the old one.
    @discardableResult
    public mutating func rename(_ id: UUID, to name: String) -> Bool {
        let title = Self.oneLine(name, limit: 200)
        guard !title.isEmpty, let index = conversations.firstIndex(where: { $0.id == id }),
              conversations[index].title != title else { return false }
        conversations[index].title = title
        conversations[index].hasManualTitle = true
        return true
    }

    public mutating func remove(_ id: UUID) {
        conversations.removeAll { $0.id == id }
        if selectedID == id { selectedID = nil }
    }

    private mutating func sort() {
        conversations.sort {
            if $0.activeAt != $1.activeAt { return $0.activeAt > $1.activeAt }
            if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    /// A title made here from the first question; no model is asked.
    public static func title(from question: String) -> String {
        let line = question.split(whereSeparator: \.isNewline)
            .first { !$0.allSatisfy(\.isWhitespace) }.map(String.init) ?? ""
        let title = oneLine(line, limit: 60)
        return title.isEmpty ? "New chat" : title
    }

    static func oneLine(_ text: String, limit: Int) -> String {
        // Only a little more than the limit is read: an answer can be very long.
        let line = text.prefix(limit * 4).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard line.count > limit else { return line }
        let cut = line.prefix(limit - 1)
        let word = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return (word.count > limit / 2 ? word : cut) + "…"
    }

    /// The time today, "Yesterday", the weekday of the last week, or the date.
    public static func activityLabel(_ date: Date, now: Date = Date(), calendar: Calendar = .current,
                                     locale: Locale = .current) -> String {
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                           to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ...0: style = style.hour().minute()
        case 1: return "Yesterday"
        case 2..<7: style = style.weekday(.abbreviated)
        default:
            style = calendar.isDate(date, equalTo: now, toGranularity: .year)
                ? style.day().month(.abbreviated) : style.day().month(.abbreviated).year()
        }
        return date.formatted(style)
    }
}

// MARK: - What a provider receives

/// Builds the part of a saved conversation that goes with a new question: in order, each turn once,
/// the newest turns when all of them do not fit. The saved record is never shortened.
public enum ChattaContext {
    /// The provider gets only the newest `included` of `total` earlier messages (the oldest of them
    /// possibly cut).
    public struct Limit: Equatable, Sendable {
        public let included: Int
        public let total: Int

        public init(included: Int, total: Int) {
            self.included = included
            self.total = total
        }
    }

    /// Text of one API request. Servers do not report their context size, so this only stops
    /// a very long conversation from failing every request.
    public static let maxRequestBytes = 256 * 1024

    private static let smallestPart = 512
    private static let cutMark = "[beginning omitted] "
    private static let intro = """
        Earlier messages of this conversation follow, oldest first. Use them as context and answer only the new message after them.


        """
    private static let outro = "New message:\n"

    /// The first prompt of a fresh ACP session: the earlier turns, then the question.
    public static func prompt(for question: String, earlier: [ChattaMessage], maxBytes: Int) -> (text: String, limit: Limit?) {
        let room = maxBytes - question.utf8.count - intro.utf8.count - outro.utf8.count
        let (turns, limit) = select(earlier, question: question, room: room)
        guard !turns.isEmpty else { return (question, limit) }
        let recap = turns.map { label($0.role) + $0.text + "\n\n" }.joined()
        return (intro + recap + outro + question, limit)
    }

    /// The messages of a Chat Completions request, the question last. Two questions in a row (the
    /// first got no answer) become one message: many chat templates refuse a repeated role.
    public static func messages(for question: String, earlier: [ChattaMessage],
                                maxBytes: Int = maxRequestBytes) -> (messages: [ChattaMessage], limit: Limit?) {
        var (turns, limit) = select(earlier, question: question, room: maxBytes - question.utf8.count)
        if limit != nil, let total = limit?.total {
            // A shortened conversation starts with a question, as a whole one does.
            turns = Array(turns.drop { $0.role == .assistant })
            limit = Limit(included: turns.count, total: total)
        }
        var result: [ChattaMessage] = []
        for turn in turns + [ChattaMessage(.user, question)] {
            if let last = result.last, last.role == turn.role {
                result[result.count - 1].text += "\n\n" + turn.text
            } else {
                result.append(turn)
            }
        }
        return (result, limit)
    }

    private static func label(_ role: ChattaMessage.Role) -> String { role == .user ? "User: " : "Assistant: " }

    /// The turns as plain text without reasoning; an unanswered copy of `question` is not repeated.
    private static func select(_ earlier: [ChattaMessage], question: String, room: Int) -> ([ChattaMessage], Limit?) {
        var all = earlier.compactMap { $0.archived() }.map { message in
            let names = message.attachmentNames.joined(separator: ", ")
            let note = names.isEmpty ? "" : "\n[Attached earlier, contents not included: \(names)]"
            return ChattaMessage(message.role, message.text + note)
        }
        if let last = earlier.last, last.role == .user,
           last.text.trimmingCharacters(in: .whitespacesAndNewlines) == question.trimmingCharacters(in: .whitespacesAndNewlines) {
            all.removeLast()
        }
        var room = room
        var kept: [ChattaMessage] = []
        for message in all.reversed() {
            let frame = label(message.role).utf8.count + 2
            let size = frame + message.text.utf8.count
            if size <= room {
                kept.append(message)
                room -= size
                continue
            }
            let part = room - frame - cutMark.utf8.count
            if part >= smallestPart {
                kept.append(ChattaMessage(message.role, cutMark + suffix(of: message.text, bytes: part)))
            }
            return (kept.reversed(), Limit(included: kept.count, total: all.count))
        }
        return (kept.reversed(), nil)
    }

    private static func suffix(of text: String, bytes: Int) -> String {
        var index = text.utf8.index(text.utf8.endIndex, offsetBy: -bytes)
        while index.samePosition(in: text.unicodeScalars) == nil { index = text.utf8.index(after: index) }
        return String(text[index...])
    }
}

// MARK: - Files

/// One folder: `<conversation id>.json` per conversation and `state.json` with the selection. Every
/// file is replaced atomically, so a failed write leaves the previous copy, and a damaged file
/// costs one conversation, not the history. The folder is 0700, the files 0600.
public struct ChattaHistoryStore: Sendable {
    public struct Loaded: Sendable {
        public var history: ChattaHistory
        /// Files that are damaged or from a newer Ting. They stay as they are.
        public var unreadable: [String]
    }

    private struct File: Codable {
        var version = 1
        var conversation: ChattaConversation
    }

    private struct State: Codable {
        var version = 1
        var selected: UUID?
    }

    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    public func url(for id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).json") }
    private var stateURL: URL { directory.appendingPathComponent("state.json") }

    public func load() throws -> Loaded {
        guard FileManager.default.fileExists(atPath: directory.path) else {
            return Loaded(history: ChattaHistory(), unreadable: [])
        }
        removeTemporaryFiles()
        var conversations: [ChattaConversation] = []
        var unreadable: [String] = []
        for name in try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() {
            guard name.hasSuffix(".json"), let id = UUID(uuidString: String(name.dropLast(5))) else { continue }
            let data = try? Data(contentsOf: directory.appendingPathComponent(name))
            if let file = data.flatMap({ try? Self.decoder.decode(File.self, from: $0) }),
               file.version == 1, file.conversation.id == id {
                conversations.append(file.conversation)
            } else {
                unreadable.append(name)
            }
        }
        let state = (try? Data(contentsOf: stateURL)).flatMap { try? Self.decoder.decode(State.self, from: $0) }
        return Loaded(history: ChattaHistory(conversations: conversations, selectedID: state?.selected), unreadable: unreadable)
    }

    public func save(_ conversation: ChattaConversation) throws {
        guard !conversation.messages.isEmpty else { return }
        try SafeFile.write(Self.encoder.encode(File(conversation: conversation)), to: url(for: conversation.id))
    }

    public func saveSelection(_ id: UUID?) throws {
        // Nothing to remember before the first conversation: a blank chat leaves no files.
        if id == nil, !FileManager.default.fileExists(atPath: directory.path) { return }
        try SafeFile.write(Self.encoder.encode(State(selected: id)), to: stateURL)
    }

    /// Removes the conversation and what an interrupted write may have left of it.
    public func delete(_ id: UUID) throws {
        let file = url(for: id)
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        removeTemporaryFiles(of: file.lastPathComponent)
    }

    /// `SafeFile.write` names its temporary file `.<name>.<uuid>`; one stays when Ting is killed
    /// in the middle of a write.
    private func removeTemporaryFiles(of file: String? = nil) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        where name.hasPrefix("." + (file ?? "")) && name.contains(".json.") {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    private static let dates = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(dates))
        }
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            try dates.parse(decoder.singleValueContainer().decode(String.self))
        }
        return decoder
    }
}
