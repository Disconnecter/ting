// Lingva's state: the text, the layout fix or correction, one row per language and their dictionary entries.
// Each change waits for a pause (`timing` in Settings), then translates; a newer change cancels the run.
// From the change until its own results arrive the rows are loading, so nothing takes the old text's results.
import Foundation
import TingCore

@MainActor
final class LingvaModel: ObservableObject {
    struct Row: Identifiable, Equatable {
        enum State: Equatable { case typed, loading, done, failed(String) }
        var language: LingvaLanguage
        var text = ""
        var state = State.loading
        var id: LingvaLanguage { language }
    }

    enum Problem: Equatable { case noKey, other(String) }

    @Published var text = "" { didSet { if text != oldValue { textChanged() } } }
    @Published private(set) var correction: LingvaCorrection?
    /// The text re-typed on the other keyboard layout, when that reads better ("ghbdtn" → "привет").
    @Published private(set) var layoutFix: String?
    @Published private(set) var rows: [Row] = []
    @Published private(set) var selected: LingvaLanguage = .en
    @Published private(set) var source: LingvaLanguage = .en
    /// The row position chosen last (arrows or a click); new text keeps it until the panel forgets the text.
    private var chosenIndex: Int?
    /// Synonyms of rows that hold one word, shown after their text.
    @Published private(set) var synonyms: [LingvaLanguage: [String]] = [:]
    /// Dictionary entries of rows that hold one word.
    @Published private(set) var entries: [LingvaLanguage: LingvaDictionaryEntry] = [:]
    @Published private(set) var problem: Problem?
    /// ⌘D flips the Show details setting until the text is cleared.
    @Published var detailFlipped = false

    let settings: LingvaStore
    /// The pause and the run of the current text; tests wait for it.
    private(set) var task: Task<Void, Never>?
    /// The text changed and its run has not started: the rows, entries and suggestions are those of the old text.
    private var isStale = false
    private let makeEngine: (LingvaSettings, [LingvaLanguage]) -> any LingvaEngine
    /// The engine's synonyms by "pl:receive", so retyping a word costs no quota.
    private var synonymCache: [String: [String]] = [:]

    /// `makeEngine`: the engine for the settings and languages; tests give their own.
    init(settings: LingvaStore,
         makeEngine: @escaping (LingvaSettings, [LingvaLanguage]) -> any LingvaEngine = { $0.translationEngine(languages: $1) }) {
        self.settings = settings
        self.makeEngine = makeEngine
    }

    /// Details on for the current text, shown once there are rows.
    var detailsOn: Bool { settings.settings.showDetails != detailFlipped }

    var showsDetail: Bool { !rows.isEmpty && detailsOn }

    var selectedRow: Row? { rows.first { $0.language == selected } }

    /// The entry of the selected row.
    var entry: LingvaDictionaryEntry? { entries[selected] }

    /// Tab has something to take.
    var hasSuggestion: Bool { layoutFix != nil || correction != nil }

    /// The text of the selected row, when there is something to copy; nil while it loads.
    var selectedText: String? {
        guard let row = selectedRow, row.state == .done || row.state == .typed, !row.text.isEmpty else { return nil }
        return row.text
    }

    var learnEntry: LingvaLearnEntry? {
        guard !rows.isEmpty, rows.allSatisfy({ $0.state == .done || $0.state == .typed }) else { return nil }
        let texts = Dictionary(uniqueKeysWithValues: rows.map { ($0.language, $0.text) })
        // The entry of "we lose" is that of "lose": its pronunciation does not fit the card.
        let english = rows.first { $0.language == .en }.flatMap(oneWord)
        return LingvaLearnEntry(source: source, languages: rows.map(\.language), texts: texts,
                          pronunciation: english == nil ? nil : entries[.en]?.pronunciation)
    }

    func move(_ step: Int) {
        guard let index = rows.firstIndex(where: { $0.language == selected }), !rows.isEmpty else { return }
        select(rows[(index + step + rows.count) % rows.count].language)
    }

    func select(_ language: LingvaLanguage) {
        selected = language
        chosenIndex = rows.firstIndex { $0.language == language }
    }

    /// The panel no longer keeps its text: an empty field, no translation and the default row. The run is
    /// cancelled, so an answer on its way does not bring the old rows back.
    func forget() {
        task?.cancel()
        text = ""
        clear()
        chosenIndex = nil
        selected = .en
    }

    /// For ⌘O: the dictionary's headword, else the selected row's text (a phrase too); nil while the row loads.
    var lookUpText: String? {
        guard let selectedText else { return nil }
        if let entry { return entry.headword.replacingOccurrences(of: "·", with: "") }
        return selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Tab: the corrected text (of the layout fix, when there is one) goes into the field.
    /// Not after a newer edit: the old correction would replace it.
    func takeCorrection() {
        guard !isStale else { return }
        if let correction { text = correction.text } else if let layoutFix { text = layoutFix }
    }

    func translateNow(asTyped: Bool = false) {
        task?.cancel()
        task = Task { await run(asTyped: asTyped) }
    }

    private func textChanged() {
        task?.cancel()
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            clear()
            return
        }
        isStale = true
        for index in rows.indices { rows[index].state = .loading }
        let delay = settings.settings.timing.delay(for: text)
        task = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await run(asTyped: false)
        }
    }

    private func clear() {
        isStale = false
        rows = []
        correction = nil
        layoutFix = nil
        entries = [:]
        synonyms = [:]
        problem = nil
        detailFlipped = false
    }

    /// `hint`: the language the engine detected when the local guess was wrong.
    private func run(asTyped: Bool, hint: LingvaLanguage? = nil) async {
        // Cancelled before it started: the newer run has the text.
        guard !Task.isCancelled else { return }
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return clear() }
        let languages = settings.languages
        // Wrong keyboard layout first: then the swapped text is what gets translated.
        layoutFix = asTyped ? nil : LingvaSpelling.layoutFix(raw, languages: languages)
        let typed = layoutFix ?? raw
        let guessed = hint ?? LingvaGuess.guess(typed, among: languages)
        // A typo the guessed language cannot fix can be another language's ("preciesldy" reads as Polish).
        let (source, fixed) = asTyped || hint != nil
            ? (guessed, LingvaSpelling.correct(typed, language: guessed))
            : LingvaSpelling.correct(typed, guess: guessed, among: languages)
        // A layout fix can still hold typos ("prinounciation"): the correction goes on top of it.
        correction = !asTyped && fixed.isChanged ? fixed : nil
        isStale = false
        let input = correction?.text ?? typed
        problem = nil
        let key = settings.apiKey
        guard !key.isEmpty || !settings.settings.engine.needsKey else {
            rows = []
            problem = .noKey
            return
        }
        layout(source: source, input: input, languages: languages)
        guard languages.count > 1 else { return }
        let targets = languages.filter { $0 != source }
        let results = await translate(input, into: targets, from: hint, key: key, languages: languages)
        guard !Task.isCancelled else { return }
        // The engine knows better than the guess: start again from the language it found (once), when it is one
        // of the rows.
        if hint == nil,
           let detected = results.compactMap({ try? $0.1.get().detected }).first.flatMap({ LingvaLanguage.matching($0, in: languages) }),
           detected != source {
            return await run(asTyped: asTyped, hint: detected)
        }
        apply(results)
        if results.allSatisfy({ (try? $0.1.get()) == nil }), let first = results.first, case .failure(let error) = first.1,
           !(error is LingvaFailure) {
            problem = .other(error.localizedDescription)
        }
        lookUp()
        await findSynonyms(key: key, languages: languages)
    }

    /// Rows in the configured order; the source row holds the input, the others keep their last text while they load.
    private func layout(source: LingvaLanguage, input: String, languages: [LingvaLanguage]) {
        self.source = source
        rows = languages.map { language in
            if language == source { return Row(language: language, text: input, state: .typed) }
            let old = rows.first { $0.language == language && ($0.state == .done || $0.state == .loading) }
            return Row(language: language, text: old?.text ?? "", state: .loading)
        }
        if let chosenIndex, rows.indices.contains(chosenIndex) {
            selected = rows[chosenIndex].language
        } else if selected == source || !rows.contains(where: { $0.language == selected }) {
            selected = languages.first { $0 != source } ?? source
        }
    }

    private func apply(_ results: [(LingvaLanguage, Result<LingvaResult, Error>)]) {
        for (language, result) in results {
            guard let index = rows.firstIndex(where: { $0.language == language }), rows[index].state != .typed else { continue }
            switch result {
            case .success(let translation): rows[index].text = translation.text; rows[index].state = .done
            case .failure(let error): rows[index].text = ""; rows[index].state = .failed("\(error is LingvaFailure ? "\(error)" : error.localizedDescription)")
            }
        }
    }

    private func translate(_ text: String, into targets: [LingvaLanguage], from source: LingvaLanguage?, key: String,
                           languages: [LingvaLanguage]) async -> [(LingvaLanguage, Result<LingvaResult, Error>)] {
        let client = makeEngine(settings.settings, languages)
        return await withTaskGroup(of: (LingvaLanguage, Result<LingvaResult, Error>).self) { group in
            for language in targets {
                group.addTask { await Self.translation(text, to: language, from: source, key: key, client: client) }
            }
            var all: [(LingvaLanguage, Result<LingvaResult, Error>)] = []
            for await result in group { all.append(result) }
            return all
        }
    }

    /// One child task's work, kept out of the closure: with Swift 6.4.2's optimizer (release only), the inline
    /// closure capturing an `any LingvaEngine` tagged every result with the first language, so the PL
    /// translation landed in the EN row and the PL row kept loading.
    private static func translation(_ text: String, to language: LingvaLanguage, from source: LingvaLanguage?, key: String,
                                    client: any LingvaEngine) async -> (LingvaLanguage, Result<LingvaResult, Error>) {
        do { return (language, .success(try await client.translate(text, to: language, from: source, key: key))) }
        catch { return (language, .failure(error)) }
    }

    /// The row's text when it is one word (translated or typed).
    private func oneWord(_ row: Row) -> String? {
        guard row.state == .done || row.state == .typed else { return nil }
        let word = row.text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard !word.isEmpty, !word.contains(" "), word.count <= 40 else { return nil }
        return word
    }

    /// The dictionary entry of each row that holds one word, from a dictionary of its language.
    private func lookUp() {
        var found: [LingvaLanguage: LingvaDictionaryEntry] = [:]
        for row in rows {
            let names = settings.settings.dictionaryNames(for: row.language)
            guard !names.isEmpty, let word = row.language == .en ? englishWord() : oneWord(row) else { continue }
            found[row.language] = LingvaDictionaries.entry(for: word.lowercased(), language: row.language, names: names)
        }
        entries = found
    }

    /// The English word for the dictionary and synonyms: the English row's one word or, when the typed word
    /// became a phrase ("теряем" → "we lose"), the phrase's one content word ("lose").
    private func englishWord() -> String? {
        guard let englishRow = rows.first(where: { $0.language == .en }) else { return nil }
        if let word = oneWord(englishRow) { return word }
        guard englishRow.state == .done, let typed = rows.first(where: { $0.state == .typed }), oneWord(typed) != nil
        else { return nil }
        return LingvaSynonyms.headword(of: englishRow.text)
    }

    /// English synonyms from the thesaurus at once; the other rows' are the engine's translations of them.
    /// Needs an English row: macOS has thesauri for English only.
    private func findSynonyms(key: String, languages: [LingvaLanguage]) async {
        guard settings.settings.synonyms, let english = englishWord() else { return synonyms = [:] }
        let base = LingvaDictionaries.synonyms(of: english.lowercased())
        guard !base.isEmpty else { return synonyms = [:] }
        var found: [LingvaLanguage: [String]] = [.en: base]
        synonyms = found
        let client = makeEngine(settings.settings, languages)
        let cache = synonymCache
        let body = entries[.en]?.body
            ?? LingvaDictionaries.entry(for: english.lowercased(), language: .en, names: settings.settings.dictionaryNames(for: .en))?.body
        let context = LingvaSynonyms.context(word: english, body: body)
        let others = languages.filter { $0 != .en }
        let results = await withTaskGroup(of: (LingvaLanguage, [String]?).self) { group in
            for language in others {
                group.addTask {
                    await Self.translated(base, to: language, word: english, context: context, client: client, key: key, cache: cache)
                }
            }
            var all: [(LingvaLanguage, [String]?)] = []
            for await result in group { all.append(result) }
            return all
        }
        guard !Task.isCancelled else { return }
        for (language, list) in results {
            guard let list, let row = rows.first(where: { $0.language == language }) else { continue }
            synonymCache["\(language.code):\(english.lowercased())"] = list
            found[language] = LingvaSynonyms.distinct(list, excluding: row.text, limit: 6)
        }
        synonyms = found
    }

    /// The engine's translations of the English synonyms, nil when the request fails. A function of its own, not
    /// the task group's closure: see `translation`.
    private static func translated(_ base: [String], to language: LingvaLanguage, word: String, context: String,
                                   client: any LingvaEngine, key: String, cache: [String: [String]]) async
        -> (LingvaLanguage, [String]?) {
        if let hit = cache["\(language.code):\(word.lowercased())"] { return (language, hit) }
        guard let translations = try? await client.translate(base, to: language, from: .en, key: key, context: context)
        else { return (language, nil) }
        return (language, LingvaSynonyms.translatedOnly(sources: base, translations: translations))
    }
}
