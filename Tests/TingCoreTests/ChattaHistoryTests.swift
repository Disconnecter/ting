import Foundation
import Testing
import TingCore

/// Saved Chatta conversations: the list rules, the files and the context of a resumed chat.
@Suite struct ChattaHistoryTests {
    private let codex = ChattaProvider(kind: .acp, id: "codex", name: "Codex")
    private let api = ChattaProvider(kind: .openAICompatible, id: "http://localhost:11434/v1/chat/completions",
                                     name: "localhost:11434")
    private func day(_ value: Double) -> Date { Date(timeIntervalSince1970: 1_790_000_000 + value * 86_400) }

    private func withStore(_ body: (ChattaHistoryStore) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ting-history-" + UUID().uuidString)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.appendingPathComponent("h").path)
            try? FileManager.default.removeItem(at: root)
        }
        try body(ChattaHistoryStore(directory: root.appendingPathComponent("h")))
    }

    private func names(_ store: ChattaHistoryStore) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: store.directory.path).sorted()
    }

    @Test func twoConversationsSurviveAReopen() throws {
        try withStore { store in
            let (a, b) = (UUID(), UUID())
            var history = ChattaHistory()
            history.record([.init(.user, "Plan the trip", attachmentNames: ["map.pdf"]), .init(.assistant, "Day one: Lviv")],
                           in: a, provider: codex, model: "m1", at: day(1))
            history.record([.init(.user, "Fix the build"), .init(.assistant, "Partial", isInterrupted: true)],
                           in: b, provider: api, model: "llama", at: day(2))
            history.select(a)
            for conversation in history.conversations { try store.save(conversation) }
            try store.saveSelection(history.selectedID)

            let loaded = try store.load()
            #expect(loaded.unreadable.isEmpty)
            #expect(loaded.history == history)
            #expect(loaded.history.conversations.map(\.id) == [b, a])
            let first = try #require(loaded.history.selected)
            #expect(first.id == a && first.title == "Plan the trip" && !first.isInterrupted)
            #expect(first.provider == codex && first.model == "m1")
            #expect(first.createdAt == day(1) && first.activeAt == day(1))
            #expect(first.messages.map(\.role) == [.user, .assistant])
            #expect(first.messages[0].attachmentNames == ["map.pdf"])
            #expect(loaded.history[b]?.isInterrupted == true)
            #expect(loaded.history[b]?.provider == api)

            // Only this user can read the files.
            func mode(_ path: String) throws -> Int? {
                try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
            }
            #expect(try mode(store.directory.path) == 0o700)
            #expect(try mode(store.url(for: a).path) == 0o600)
        }
    }

    @Test func activityOrdersTheListAndReopeningDoesNot() {
        let (a, b) = (UUID(), UUID())
        var history = ChattaHistory()
        history.record([.init(.user, "A")], in: a, provider: codex, model: nil, at: day(1))
        history.record([.init(.user, "B")], in: b, provider: codex, model: nil, at: day(2))
        #expect(history.conversations.map(\.id) == [b, a])
        let changed1 = history.record([.init(.user, "A")], in: a, provider: api, model: "x", at: day(3))
        #expect(!changed1)
        #expect(history.conversations.map(\.id) == [b, a])
        #expect(history[a]?.provider == codex)
        let changed2 = history.record([.init(.user, "A"), .init(.assistant, "B")], in: a, provider: api, model: "x", at: day(3))
        #expect(changed2)
        #expect(history.conversations.map(\.id) == [a, b])
        #expect(history[a]?.createdAt == day(1) && history[a]?.activeAt == day(3) && history[a]?.provider == api)
    }

    @Test func titlesComeFromTheFirstQuestionAndManualNamesStay() throws {
        let id = UUID()
        var history = ChattaHistory()
        history.record([.init(.user, "\n  How do   I sort\tfiles?\nSecond line")], in: id, provider: nil, model: nil, at: day(1))
        #expect(history[id]?.title == "How do I sort files?")
        let changed3 = history.rename(id, to: "  \n ")
        #expect(!changed3)
        #expect(history[id]?.hasManualTitle == false)
        let changed4 = history.rename(id, to: " My\nfiles ")
        #expect(changed4)
        history.record([.init(.user, "Another first question"), .init(.assistant, "Yes")], in: id, provider: nil, model: nil, at: day(2))
        #expect(history[id]?.title == "My files" && history[id]?.hasManualTitle == true)
        try withStore { store in
            try store.save(try #require(history[id]))
            #expect(try store.load().history[id]?.title == "My files")
        }
        let long = ChattaHistory.title(from: String(repeating: "word ", count: 50))
        #expect(long.count <= 60 && long.hasSuffix("word…"))
        #expect(ChattaHistory.title(from: " \n ") == "New chat")
        history.record([.init(.assistant, "## Done\nUse **bold** `code`")], in: id, provider: nil, model: nil, at: day(3))
        #expect(history[id]?.excerpt == "Done Use bold code")
    }

    @Test func searchReadsTitlesQuestionsAndAnswersInAnyCase() {
        let (a, b) = (UUID(), UUID())
        var history = ChattaHistory()
        history.record([.init(.user, "Про Київ"), .init(.assistant, "The Dnipro flows there")], in: a, provider: nil, model: nil, at: day(1))
        history.record([.init(.user, "Swift actors")], in: b, provider: nil, model: nil, at: day(2))
        history.rename(b, to: "Concurrency")
        #expect(history.search("  ").map(\.id) == [b, a])
        #expect(history.search("київ").map(\.id) == [a])
        #expect(history.search("DNIPRO").map(\.id) == [a])
        #expect(history.search("concurrency").map(\.id) == [b])
        #expect(history.search("ACTORS").map(\.id) == [b])
        #expect(history.search("absent").isEmpty)
    }

    @Test func emptyChatsAreNoConversations() throws {
        var history = ChattaHistory()
        let changed5 = history.record([], in: UUID(), provider: codex, model: nil, at: day(1))
        #expect(!changed5)
        history.select(UUID())
        #expect(history.conversations.isEmpty && history.selectedID == nil)
        try withStore { store in
            try store.saveSelection(nil)
            #expect(!FileManager.default.fileExists(atPath: store.directory.path))
            #expect(try store.load().history == ChattaHistory())
        }
    }

    @Test func deletionRemovesOnlyItsConversation() throws {
        try withStore { store in
            let (a, b) = (UUID(), UUID())
            var history = ChattaHistory()
            history.record([.init(.user, "Secret garden")], in: a, provider: nil, model: nil, at: day(1))
            history.record([.init(.user, "Garden tools")], in: b, provider: nil, model: nil, at: day(2))
            history.select(a)
            for conversation in history.conversations { try store.save(conversation) }
            try store.saveSelection(a)
            let other = try Data(contentsOf: store.url(for: b))
            // A write of the same chat that a crash cut off holds its text too.
            try Data("Secret".utf8).write(to: store.directory.appendingPathComponent(".\(a.uuidString).json.\(UUID().uuidString)"))
            try store.delete(a)
            history.remove(a)
            #expect(history.selectedID == nil && history.search("garden").map(\.id) == [b])
            #expect(try names(store) == ["\(b.uuidString).json", "state.json"].sorted())
            #expect(try Data(contentsOf: store.url(for: b)) == other)
            let loaded = try store.load().history
            #expect(loaded.conversations.map(\.id) == [b] && loaded.selectedID == nil)
        }
    }

    @Test func interruptedAndFailedWritesKeepTheCommittedText() throws {
        try withStore { store in
            let id = UUID()
            var history = ChattaHistory()
            history.record([.init(.user, "Committed")], in: id, provider: codex, model: nil, at: day(1))
            try store.save(try #require(history[id]))
            let committed = try Data(contentsOf: store.url(for: id))

            // Killed in the middle of a write: the temporary file goes, the committed one is read.
            let part = store.directory.appendingPathComponent(".\(id.uuidString).json.\(UUID().uuidString)")
            try committed.prefix(40).write(to: part)
            #expect(try store.load().history[id]?.messages.map(\.text) == ["Committed"])
            #expect(!FileManager.default.fileExists(atPath: part.path))

            // A refused write changes nothing.
            history.record([.init(.user, "Committed"), .init(.assistant, "New")], in: id, provider: codex, model: nil, at: day(2))
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: store.directory.path)
            #expect(throws: (any Error).self) { try store.save(try #require(history[id])) }
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: store.directory.path)
            #expect(try Data(contentsOf: store.url(for: id)) == committed)

            // A damaged file or one from a newer Ting is reported and left alone; the rest loads.
            let (damaged, newer) = (UUID(), UUID())
            try Data("{\"version\":1,".utf8).write(to: store.url(for: damaged))
            try Data("{\"version\":2}".utf8).write(to: store.url(for: newer))
            let loaded = try store.load()
            #expect(Set(loaded.unreadable) == ["\(damaged.uuidString).json", "\(newer.uuidString).json"])
            #expect(loaded.history.conversations.map(\.id) == [id])
            #expect(try Data(contentsOf: store.url(for: damaged)) == Data("{\"version\":1,".utf8))
        }
    }

    @Test func reasoningAndConfiguredKeysAreNotArchived() {
        let key = "sk-synthetic-0123456789"
        #expect(ChattaMessage(.assistant, "<think>plan</think>\n\nAnswer").archived()?.text == "Answer")
        #expect(ChattaMessage(.assistant, "\n<Thinking>a</Thinking><think>b</think>Answer").archived()?.text == "Answer")
        #expect(ChattaMessage(.assistant, "<think>still going", isInterrupted: true).archived() == nil)
        #expect(ChattaMessage(.assistant, "Use the <think> tag").archived()?.text == "Use the <think> tag")
        #expect(ChattaMessage(.user, "<think>mine</think>").archived()?.text == "<think>mine</think>")
        #expect(ChattaMessage(.assistant, "Bearer \(key)!").archived(secrets: [key])?.text == "Bearer [API key removed]!")
        // A placeholder key of a local server is an ordinary word.
        #expect(ChattaMessage(.assistant, "Run ollama").archived(secrets: ["ollama", ""])?.text == "Run ollama")
    }

    @Test func contextKeepsOrderAndNamesItsLimit() {
        let earlier: [ChattaMessage] = [.init(.user, "One", attachmentNames: ["a.pdf"]), .init(.assistant, "<think>x</think>Two"),
                                        .init(.user, "Three")]
        // API: roles in turn, a question without an answer joins the next one.
        let request = ChattaContext.messages(for: "Four", earlier: earlier)
        #expect(request.limit == nil)
        #expect(request.messages.map(\.text) == ["One\n[Attached earlier, contents not included: a.pdf]", "Two", "Three\n\nFour"])
        #expect(request.messages.map(\.role) == [.user, .assistant, .user])
        #expect(ChattaContext.messages(for: "Three", earlier: earlier).messages.map(\.text).last == "Three")

        // ACP: one prompt, each turn once and in order.
        let prompt = ChattaContext.prompt(for: "Four", earlier: earlier, maxBytes: 32_768)
        #expect(prompt.limit == nil && prompt.text.hasSuffix("New message:\nFour"))
        let places = ["User: One", "Assistant: Two", "User: Three", "Four"].map { prompt.text.range(of: $0)!.lowerBound }
        #expect(places == places.sorted())
        #expect(ChattaContext.prompt(for: "Hi", earlier: [], maxBytes: 100).text == "Hi")

        // Too long: the newest turns, within the limit, on a whole character.
        let long = (0..<40).flatMap { [ChattaMessage(.user, "Q\($0) " + String(repeating: "ї", count: 300)),
                                       ChattaMessage(.assistant, "A\($0) " + String(repeating: "🐈", count: 200))] }
        for bytes in 4000..<4010 {
            let cut = ChattaContext.prompt(for: "Now", earlier: long, maxBytes: bytes)
            #expect(cut.text.utf8.count <= bytes)
            #expect(cut.limit?.total == 80 && (1..<80).contains(cut.limit?.included ?? 0))
            #expect(cut.text.contains("A39 ") && !cut.text.contains("Q0 ") && !cut.text.contains("\u{FFFD}"))
        }
        let api = ChattaContext.messages(for: "Now", earlier: long, maxBytes: 4000)
        #expect(api.messages.first?.role == .user && api.messages.last?.text == "Now" && api.limit?.total == 80)
        // A question that fills the prompt alone goes without context, and the limit says so.
        #expect(ChattaContext.prompt(for: "Now", earlier: long, maxBytes: 100).text == "Now")
        #expect(ChattaContext.prompt(for: "Now", earlier: long, maxBytes: 100).limit == .init(included: 0, total: 80))
    }

    @Test func activityTimesAreShort() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let locale = Locale(identifier: "en_GB")
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 12)))
        func label(_ days: Double) -> String {
            ChattaHistory.activityLabel(now.addingTimeInterval(-days * 86_400), now: now, calendar: calendar, locale: locale)
        }
        #expect(label(0) == "12:00")
        #expect(label(1) == "Yesterday")
        #expect(label(3) == "Mon")
        #expect(label(20) == "4 Dec")
        #expect(label(400) == "19 Nov 2025")
    }

    // MARK: - Documents

    private func document(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    @Test func documentsExplainTheHistory() throws {
        let readme = try document("README.md")
        for phrase in ["Chat mode saves your conversations on this Mac", "docs/CONFIGURING.md#chatta-history",
                       "asks before it sends an earlier conversation to another agent or API address"] {
            #expect(readme.contains(phrase), "README.md: \(phrase)")
        }
        let guide = try document("docs/CONFIGURING.md")
        for phrase in ["### Chatta history", "⌃⌘S", "~/Library/Application Support/Ting/chatta-history/", "$TING_CONFIG.chatta-history/",
                       "**Rename…**", "**Delete…**", "Attachments are not saved, only their names",
                       "Opening or searching a chat sends nothing", "**Stop and Switch**",
                       "gets only the newest part", "**Continue with …**", "**Don’t Send, New Chat**",
                       "never saves API keys", "**Configure Ting** and the `chatta:` steps of micro-apps are not saved"] {
            #expect(guide.contains(phrase), "CONFIGURING.md: \(phrase)")
        }
    }
}
