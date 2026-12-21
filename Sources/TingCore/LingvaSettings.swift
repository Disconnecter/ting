import Foundation

/// The `lingva` section of config.json: Lingva, the translator panel. API keys are in the Keychain, not here.
/// Missing keys take their defaults; a bad value takes its default too.
public struct LingvaSettings: Codable, Equatable, Sendable {
    public enum Proxy: String, Codable, Sendable {
        case system, none
    }

    public enum Engine: String, Codable, Sendable, CaseIterable {
        case deepl, google, apple, mock

        public var title: String {
            switch self {
            case .deepl: "DeepL"
            case .google: "Google"
            case .apple: "Apple"
            case .mock: "Mock"
            }
        }

        /// DeepL and Google need an API key; Apple translates on the Mac, the mock from its table.
        public var needsKey: Bool { self == .deepl || self == .google }

        /// What leaves the Mac, beside Translate with in Settings. Nil for Apple, whose own note says that it
        /// translates on this Mac, and for the mock.
        public var privacyNote: String? {
            guard needsKey else { return nil }
            return "After each typing pause, Lingva automatically sends the text to \(title), without waiting for Return. Synonyms of one word send extra requests. Your API key is stored in the Keychain. Apple translates on this Mac instead (macOS 26 or later)."
        }
    }

    public enum LearnFront: String, Codable, Sendable {
        /// Front: the English text (or the first language without English); back: the others and the pronunciation.
        case english
        /// Front: what was typed; back: the others.
        case typed
    }

    /// Lingva is off until turned on: no launcha row, no hotkey, bindings only say how to turn it on.
    public var enabled = false
    /// Global hotkey that opens Lingva. nil (default) means none.
    public var hotkey: Hotkey? = nil
    /// The hotkey while Lingva is on.
    public var activeHotkey: Hotkey? { enabled ? hotkey : nil }
    /// The languages, one row each, in order. Nil: macOS's Preferred Languages, followed as they change.
    public var languages: [LingvaLanguage]?
    public var learnEnabled = false
    public var learnFront = LearnFront.typed
    /// Where ⌘L saves: a path, `~` for the home folder. Nil: `lingva-anki.csv` next to config.json.
    public var learnFile: String?
    /// When the panel opens after being closed this long, the field starts empty. 0: never.
    public var forgetAfterMinutes = 15
    /// Dictionaries asked for a one-word row, best first, by language code. A language not listed gets
    /// `LingvaDictionaryEntry.defaults`; an empty list turns its entries off.
    public var dictionaries: [String: [String]] = [:]
    /// The detail pane (dictionary entry or the selected row's full text) beside the rows; ⌘D flips it for the text.
    public var showDetails = true
    /// Synonyms next to one-word rows: English from the thesaurus, the other languages through the engine.
    public var synonyms = true
    /// `system` (default): Apple's networking (URLSession) applies the macOS proxy settings, an
    /// auto-configuration (PAC) script included. `none`: connect directly, like curl.
    public var proxy = Proxy.system
    /// `apple`: Apple's Translation framework on the Mac, macOS 26 or later, no key.
    /// `mock` translates from a small built-in word table: no key, no network, for tests.
    public var engine = Engine.deepl
    public var timing = LingvaTiming()

    public init() {}

    /// The configured languages, else those of `preferred` (macOS's list); English when both are empty.
    public func languages(preferred: [String]) -> [LingvaLanguage] {
        let list = languages.map { LingvaLanguage.preferred($0.map(\.code)) } ?? LingvaLanguage.preferred(preferred)
        return list.isEmpty ? [.en] : list
    }

    public static let defaultLearnFileName = "lingva-anki.csv"

    /// The learn list's file: `learnFile`, else `lingva-anki.csv` in `folder` (config.json's).
    public func learnURL(folder: URL) -> URL {
        guard let path = learnFile?.trimmingCharacters(in: .whitespaces), !path.isEmpty else {
            return folder.appendingPathComponent(Self.defaultLearnFileName)
        }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, relativeTo: folder).standardizedFileURL
    }

    /// Dictionaries for a word of `language`, best first; empty when its entries are off.
    public func dictionaryNames(for language: LingvaLanguage) -> [String] {
        dictionaries[language.code] ?? LingvaDictionaryEntry.defaults(for: language)
    }

    /// True when the text of a panel closed at `closedAt` is to be forgotten at `now`.
    public func forgets(closedAt: Date?, now: Date) -> Bool {
        guard forgetAfterMinutes > 0, let closedAt else { return false }
        return now.timeIntervalSince(closedAt) >= TimeInterval(forgetAfterMinutes * 60)
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, hotkey, languages, learnEnabled, learnFront, learnFile, forgetAfterMinutes, dictionaries, showDetails, synonyms, proxy, engine, timing
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LingvaSettings()
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? d.enabled
        hotkey = try? c.decodeIfPresent(Hotkey.self, forKey: .hotkey)
        languages = (try? c.decodeIfPresent([LingvaLanguage].self, forKey: .languages)).flatMap { $0?.isEmpty == false ? $0 : nil }
        learnEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .learnEnabled)) ?? d.learnEnabled
        learnFront = (try? c.decodeIfPresent(LearnFront.self, forKey: .learnFront)) ?? d.learnFront
        learnFile = try? c.decodeIfPresent(String.self, forKey: .learnFile)
        forgetAfterMinutes = max(0, (try? c.decodeIfPresent(Int.self, forKey: .forgetAfterMinutes)) ?? d.forgetAfterMinutes)
        synonyms = (try? c.decodeIfPresent(Bool.self, forKey: .synonyms)) ?? d.synonyms
        showDetails = (try? c.decodeIfPresent(Bool.self, forKey: .showDetails)) ?? d.showDetails
        proxy = (try? c.decodeIfPresent(Proxy.self, forKey: .proxy)) ?? d.proxy
        engine = (try? c.decodeIfPresent(Engine.self, forKey: .engine)) ?? d.engine
        timing = (try? c.decodeIfPresent(LingvaTiming.self, forKey: .timing)) ?? d.timing
        dictionaries = ((try? c.decodeIfPresent([String: [String]].self, forKey: .dictionaries)) ?? [:])
            .reduce(into: [:]) { $0[LingvaLanguage($1.key).code] = $1.value }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        if let hotkey { try c.encode(hotkey, forKey: .hotkey) } else { try c.encodeNil(forKey: .hotkey) }
        try c.encodeIfPresent(languages, forKey: .languages)
        try c.encode(learnEnabled, forKey: .learnEnabled)
        try c.encode(learnFront, forKey: .learnFront)
        try c.encodeIfPresent(learnFile, forKey: .learnFile)
        try c.encode(forgetAfterMinutes, forKey: .forgetAfterMinutes)
        try c.encode(dictionaries, forKey: .dictionaries)
        try c.encode(showDetails, forKey: .showDetails)
        try c.encode(synonyms, forKey: .synonyms)
        try c.encode(proxy, forKey: .proxy)
        try c.encode(engine, forKey: .engine)
        try c.encode(timing, forKey: .timing)
    }
}
