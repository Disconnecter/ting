// DeepL and Google over the network (Apple in LingvaApple.swift), the macOS spell checker and Dictionary Services.
import AppKit
import CoreServices
import TingCore

/// What translates: DeepL, Google, Apple, or the mock for tests (`engine` in config.json).
protocol LingvaEngine: Sendable {
    func translate(_ text: String, to target: LingvaLanguage, from source: LingvaLanguage?, key: String) async throws -> LingvaResult
    /// Several texts in one request, answers in their order. `context` steers the meaning where the engine takes it.
    func translate(_ texts: [String], to target: LingvaLanguage, from source: LingvaLanguage?, key: String,
                   context: String?) async throws -> [String]
}

extension LingvaSettings {
    /// `languages`: the configured ones, for the mock's guess.
    func translationEngine(languages: [LingvaLanguage]) -> any LingvaEngine {
        switch engine {
        case .deepl: LingvaDeepLClient(proxy: proxy)
        case .google: LingvaGoogleClient(proxy: proxy)
        case .apple: LingvaApple.engine(languages: languages)
        case .mock: LingvaMockEngine(languages: languages)
        }
    }
}

/// One session per proxy choice, so connections are reused.
enum LingvaHTTP {
    private static let system = URLSession(configuration: .default)
    /// Without the proxy settings: a corporate auto-proxy (PAC) is neither asked nor evaluated.
    private static let direct: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration)
    }()

    /// The body of a 2xx answer; `failure` makes the error of any other status.
    static func send(_ request: URLRequest, proxy: LingvaSettings.Proxy,
                     failure: (Int, Data, String?) -> LingvaFailure) async throws -> Data {
        let (data, response) = try await (proxy == .none ? direct : system).data(for: request)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw failure(status, data, http?.value(forHTTPHeaderField: "Server"))
        }
        return data
    }
}

struct LingvaDeepLClient: LingvaEngine {
    let proxy: LingvaSettings.Proxy

    func translate(_ text: String, to target: LingvaLanguage, from source: LingvaLanguage?, key: String) async throws -> LingvaResult {
        try LingvaDeepL.decode(try await send(LingvaDeepL.request(text: text, target: target, source: source, key: key)))
    }

    func translate(_ texts: [String], to target: LingvaLanguage, from source: LingvaLanguage?, key: String,
                   context: String?) async throws -> [String] {
        let request = LingvaDeepL.request(texts: texts, target: target, source: source, key: key, context: context)
        return try LingvaDeepL.decodeAll(try await send(request)).map(\.text)
    }

    private func send(_ request: URLRequest) async throws -> Data {
        try await LingvaHTTP.send(request, proxy: proxy) { LingvaDeepL.failure(status: $0, body: $1, server: $2) }
    }
}

/// Google Cloud Translation v2. It takes no context: synonyms translate on their own.
struct LingvaGoogleClient: LingvaEngine {
    let proxy: LingvaSettings.Proxy

    func translate(_ text: String, to target: LingvaLanguage, from source: LingvaLanguage?, key: String) async throws -> LingvaResult {
        guard let first = try await translateAll([text], to: target, from: source, key: key).first else {
            throw LingvaFailure("Google: unexpected answer")
        }
        return first
    }

    func translate(_ texts: [String], to target: LingvaLanguage, from source: LingvaLanguage?, key: String,
                   context: String?) async throws -> [String] {
        try await translateAll(texts, to: target, from: source, key: key).map(\.text)
    }

    private func translateAll(_ texts: [String], to target: LingvaLanguage, from source: LingvaLanguage?, key: String) async throws
        -> [LingvaResult] {
        let request = LingvaGoogle.request(texts: texts, target: target, source: source, key: key)
        let data = try await LingvaHTTP.send(request, proxy: proxy) { LingvaGoogle.failure(status: $0, body: $1, server: $2) }
        return try LingvaGoogle.decodeAll(data)
    }
}

/// `"engine": "mock"`: LingvaMock after a short pause, like a fast network.
struct LingvaMockEngine: LingvaEngine {
    let languages: [LingvaLanguage]

    func translate(_ text: String, to target: LingvaLanguage, from source: LingvaLanguage?, key: String) async throws -> LingvaResult {
        try await Task.sleep(for: .milliseconds(120))
        return LingvaMock.translate(text, to: target, from: source, among: languages)
    }

    func translate(_ texts: [String], to target: LingvaLanguage, from source: LingvaLanguage?, key: String,
                   context: String?) async throws -> [String] {
        try await Task.sleep(for: .milliseconds(120))
        return texts.map { LingvaMock.translate($0, to: target, from: source, among: languages).text }
    }
}

@MainActor
enum LingvaSpelling {
    /// The spell checker's code for the language ("en", "pt_BR"), nil when macOS has no checker for it.
    static func code(for language: LingvaLanguage) -> String? {
        let available = NSSpellChecker.shared.availableLanguages
        let base = language.code.replacingOccurrences(of: "-", with: "_")
        if available.contains(base) { return base }
        return available.first { $0.hasPrefix(language.base + "_") } ?? available.first { $0 == language.base }
    }

    /// The text with every misspelled word replaced by the checker's best guess, in `language`. Unchanged when
    /// there is no checker for the language: another language's checker would "correct" every word.
    static func correct(_ text: String, language: LingvaLanguage) -> LingvaCorrection {
        guard let code = code(for: language) else { return LingvaCorrection.apply([], to: text) }
        let checker = NSSpellChecker.shared
        let length = (text as NSString).length
        var found: [LingvaMisspelling] = []
        var start = 0
        while start < length {
            let range = checker.checkSpelling(of: text, startingAt: start, language: code, wrap: false,
                                              inSpellDocumentWithTag: 0, wordCount: nil)
            guard range.location != NSNotFound, range.length > 0 else { break }
            if let guess = checker.correction(forWordRange: range, in: text, language: code, inSpellDocumentWithTag: 0) {
                found.append(LingvaMisspelling(range: range, replacement: guess))
            }
            start = NSMaxRange(range)
        }
        return LingvaCorrection.apply(found, to: text)
    }

    /// True when the checker of `language` finds no misspelled word in `text`, or there is no checker.
    static func isSpelled(_ text: String, language: LingvaLanguage) -> Bool {
        guard let code = code(for: language) else { return true }
        return NSSpellChecker.shared.checkSpelling(of: text, startingAt: 0, language: code, wrap: false,
                                                   inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
    }

    /// The correction in the guessed language. When its checker has no fix for a misspelled text, any other
    /// language of the same script with a fix takes over, as the source too: the recognizer reads "preciesldy" as
    /// Polish, where only English knows "precisely". A fix that leaves no misspelled word wins, else the first fix.
    static func correct(_ text: String, guess: LingvaLanguage,
                        among languages: [LingvaLanguage]) -> (source: LingvaLanguage, correction: LingvaCorrection) {
        let fixed = correct(text, language: guess)
        guard !fixed.isChanged, !isSpelled(text, language: guess), let script = LingvaScript.dominant(in: text) else {
            return (guess, fixed)
        }
        let fixes = languages.lazy.filter { $0 != guess && $0.script == script }
            .map { (source: $0, correction: correct(text, language: $0)) }
            .filter(\.correction.isChanged)
        return fixes.first { isSpelled($0.correction.text, language: $0.source) } ?? fixes.first ?? (guess, fixed)
    }

    /// Checker codes of the languages written in the word's script.
    private static func codes(of word: String, among languages: [LingvaLanguage]) -> [String] {
        guard let script = LingvaScript.dominant(in: word) else { return [] }
        return languages.filter { $0.script == script }.compactMap(code(for:))
    }

    /// True when the spell checker of one of the languages knows the word.
    static func isWord(_ word: String, among languages: [LingvaLanguage]) -> Bool {
        codes(of: word, among: languages).contains { code in
            NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0, language: code, wrap: false,
                                                inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
        }
    }

    /// The spell checker's corrections of a misspelled word.
    static func guesses(_ word: String, among languages: [LingvaLanguage]) -> [String] {
        let range = NSRange(location: 0, length: (word as NSString).length)
        return codes(of: word, among: languages).flatMap { code in
            NSSpellChecker.shared.guesses(forWordRange: range, in: word, language: code, inSpellDocumentWithTag: 0) ?? []
        }
    }

    /// The text with words typed on the wrong keyboard layout re-typed, when there are any.
    static func layoutFix(_ text: String, languages: [LingvaLanguage]) -> String? {
        LingvaLayoutFix.fix(text, keymaps: LingvaKeyboardLayouts.enabled, isWord: { isWord($0, among: languages) },
                      guesses: { guesses($0, among: languages) })
    }
}

/// Entries from named macOS dictionaries. Picking a dictionary uses Dictionary Services functions
/// without headers (stable for years); without them, the default dictionaries answer.
@MainActor
enum LingvaDictionaries {
    private typealias CopyAvailable = @convention(c) () -> Unmanaged<CFSet>?
    private typealias GetName = @convention(c) (AnyObject) -> Unmanaged<CFString>?
    private static var cache: [String: AnyObject] = [:]

    /// The first of the named dictionaries that knows the word.
    static func entry(for word: String, language: LingvaLanguage, names: [String]) -> LingvaDictionaryEntry? {
        guard !names.isEmpty else { return nil }
        let range = CFRange(location: 0, length: (word as NSString).length)
        var found = false
        for name in names {
            guard let candidate = dictionary(named: name) else { continue }
            found = true
            let ref = unsafeBitCast(candidate, to: DCSDictionary.self)
            if let text = DCSCopyTextDefinition(ref, word as CFString, range)?.takeRetainedValue() as String? {
                return LingvaDictionaryEntry.parse(text, word: word, dictionary: name)
            }
        }
        // Without the private functions only English is safe: the default dictionaries are in any language.
        guard !found, language.base == "en",
              let text = DCSCopyTextDefinition(nil, word as CFString, range)?.takeRetainedValue() as String? else { return nil }
        return LingvaDictionaryEntry.parse(text, word: word)
    }

    /// English synonyms of the word's first sense, from the first thesaurus that knows it.
    static func synonyms(of word: String) -> [String] {
        let range = CFRange(location: 0, length: (word as NSString).length)
        for name in LingvaSynonyms.thesauri {
            guard let thesaurus = dictionary(named: name),
                  let text = DCSCopyTextDefinition(unsafeBitCast(thesaurus, to: DCSDictionary.self), word as CFString, range)?
                      .takeRetainedValue() as String? else { continue }
            return LingvaSynonyms.parse(text, word: word)
        }
        return []
    }

    /// The names of the dictionaries in Dictionary.app (downloaded or not), for the Settings picker.
    static var availableNames: [String] {
        guard let functions = privateFunctions, let all = functions.copy()?.takeRetainedValue() as? Set<AnyHashable> else { return [] }
        return all.compactMap { functions.getName($0 as AnyObject)?.takeUnretainedValue() as String? }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private static let privateFunctions: (copy: CopyAvailable, getName: GetName)? = {
        guard let handle = dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices", RTLD_NOW),
              let copySymbol = dlsym(handle, "DCSCopyAvailableDictionaries"),
              let nameSymbol = dlsym(handle, "DCSDictionaryGetName") else { return nil }
        return (unsafeBitCast(copySymbol, to: CopyAvailable.self), unsafeBitCast(nameSymbol, to: GetName.self))
    }()

    private static func dictionary(named name: String) -> AnyObject? {
        if let hit = cache[name] { return hit }
        guard let functions = privateFunctions, let all = functions.copy()?.takeRetainedValue() as? Set<AnyHashable> else { return nil }
        let match = all.first { (functions.getName($0 as AnyObject)?.takeUnretainedValue() as String?) == name }.map { $0 as AnyObject }
        if let match { cache[name] = match }
        return match
    }
}
