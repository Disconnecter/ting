import Foundation
import NaturalLanguage

/// A language Translate translates between: an ISO 639 code ("en", "pl", "uk"), with a script for Chinese
/// ("zh-Hans", "zh-Hant"). Any number of them, in row order; engines map the code to their own.
public struct LingvaLanguage: Hashable, Codable, Sendable, CustomStringConvertible {
    public let code: String

    /// "EN", "pt_BR" and "en-US" become "en", "pt" and "en"; Chinese keeps its script ("zh-Hant").
    public init(_ identifier: String) {
        let parts = identifier.replacingOccurrences(of: "_", with: "-").split(separator: "-").map(String.init)
        let base = parts.first?.lowercased() ?? ""
        guard base == "zh" else {
            code = base
            return
        }
        let rest = parts.dropFirst().map { $0.lowercased() }
        code = rest.contains("hant") || rest.contains("tw") || rest.contains("hk") || rest.contains("mo") ? "zh-Hant" : "zh-Hans"
    }

    public init(from decoder: Decoder) throws {
        self.init(try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(code)
    }

    public static let en = LingvaLanguage("en")
    public static let pl = LingvaLanguage("pl")
    public static let ru = LingvaLanguage("ru")

    public var description: String { code }
    /// "en" without a script.
    public var base: String { String(code.prefix { $0 != "-" }) }
    /// The badge on its row.
    public var badge: String { code == "zh-Hant" ? "ZH-T" : base.uppercased() }
    /// "Polish", in the user's language.
    public var name: String {
        Locale.current.localizedString(forIdentifier: code) ?? Locale.current.localizedString(forLanguageCode: base) ?? badge
    }

    /// The writing system its words use, for the language guess and the layout fix.
    public var script: LingvaScript {
        switch base {
        case "ru", "uk", "be", "bg", "sr", "mk", "kk", "ky", "tg", "mn": .cyrillic
        case "el": .greek
        case "he", "yi": .hebrew
        case "ar", "fa", "ur", "ps": .arabic
        case "zh": .han
        case "ja": .japanese
        case "ko": .hangul
        case "th": .thai
        case "hi", "mr", "ne": .devanagari
        case "hy": .armenian
        case "ka": .georgian
        default: .latin
        }
    }

    /// The languages of macOS's Preferred Languages ("en-US", "pl-PL", "ru-PL"), in order, without repeats.
    public static func preferred(_ identifiers: [String]) -> [LingvaLanguage] {
        var seen = Set<LingvaLanguage>()
        return identifiers.map(LingvaLanguage.init).filter { !$0.code.isEmpty && seen.insert($0).inserted }
    }

    /// Every language with a name, for the Settings picker: two-letter ISO 639-1 codes and both Chinese scripts.
    public static var all: [LingvaLanguage] {
        let codes = Locale.LanguageCode.isoLanguageCodes.map(\.identifier).filter { $0.count == 2 && $0 != "zh" }
        return (codes.map(LingvaLanguage.init) + [LingvaLanguage("zh-Hans"), LingvaLanguage("zh-Hant")])
            .filter { Locale.current.localizedString(forIdentifier: $0.code) != nil }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The configured language an engine's detected code stands for ("EN", "zh-CN", "pt").
    public static func matching(_ code: String, in languages: [LingvaLanguage]) -> LingvaLanguage? {
        let detected = LingvaLanguage(code)
        return languages.first { $0 == detected } ?? languages.first { $0.base == detected.base }
    }
}

public enum LingvaScript: Sendable, Equatable {
    case latin, cyrillic, greek, hebrew, arabic, han, japanese, hangul, thai, devanagari, armenian, georgian, other

    /// The script of one letter. Kana is Japanese; Han letters alone count as Chinese.
    public init(_ scalar: Unicode.Scalar) {
        switch scalar.value {
        case 0x0041...0x024F, 0x1E00...0x1EFF: self = .latin
        case 0x0400...0x052F: self = .cyrillic
        case 0x0370...0x03FF, 0x1F00...0x1FFF: self = .greek
        case 0x0590...0x05FF: self = .hebrew
        case 0x0600...0x06FF, 0x0750...0x077F: self = .arabic
        case 0x3040...0x30FF: self = .japanese
        case 0x4E00...0x9FFF, 0x3400...0x4DBF: self = .han
        case 0xAC00...0xD7AF, 0x1100...0x11FF: self = .hangul
        case 0x0E00...0x0E7F: self = .thai
        case 0x0900...0x097F: self = .devanagari
        case 0x0530...0x058F: self = .armenian
        case 0x10A0...0x10FF: self = .georgian
        default: self = .other
        }
    }

    /// The script most letters of the text are in, nil without letters.
    public static func dominant(in text: String) -> LingvaScript? {
        var counts: [LingvaScript: Int] = [:]
        for scalar in text.unicodeScalars where CharacterSet.letters.contains(scalar) {
            counts[LingvaScript(scalar), default: 0] += 1
        }
        // Japanese mixes kana and Han: any kana makes it Japanese.
        if counts[.japanese] != nil, counts[.han] != nil { return .japanese }
        return counts.max { $0.value < $1.value || ($0.value == $1.value && $0.key == .other) }?.key
    }

    func fits(_ language: LingvaLanguage) -> Bool {
        self == language.script || (self == .han && language.script == .japanese)
    }
}

public enum LingvaGuess {
    /// Letters only one of a few Latin or Cyrillic languages uses.
    private static let distinctLetters: [String: String] = [
        "pl": "ąćęłńśźżĄĆĘŁŃŚŹŻ",
        "de": "äöüßÄÖÜ",
        "cs": "ěřůĚŘŮ",
        "sk": "ĺľŕôĹĽŔÔ",
        "fr": "œçèêëàâîïûùŒÇÈÊËÀÂÎÏÛÙ",
        "es": "ñ¿¡Ñ",
        "pt": "ãõÃÕ",
        "ro": "ășțȘȚăâ",
        "hu": "őűŐŰ",
        "tr": "ğışĞİŞ",
        "uk": "іїєґІЇЄҐ",
        "be": "ўЎі",
        "ru": "ыэъЫЭЪ",
    ]

    /// The source language among `languages` (non-empty, in row order): the script of the letters first, then
    /// letters only one of them uses, then NaturalLanguage among them. The first one when unsure.
    public static func guess(_ text: String, among languages: [LingvaLanguage]) -> LingvaLanguage {
        let fallback = languages.first ?? .en
        guard let script = LingvaScript.dominant(in: text) else { return fallback }
        var candidates = languages.filter { script.fits($0) }
        if candidates.isEmpty { candidates = languages }
        if candidates.count == 1 { return candidates[0] }
        let marked = candidates.filter { language in
            distinctLetters[language.base].map { text.rangeOfCharacter(from: CharacterSet(charactersIn: $0)) != nil } ?? false
        }
        if marked.count == 1 { return marked[0] }
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = candidates.map { NLLanguage(rawValue: $0.code) }
        recognizer.processString(text)
        let hypotheses = recognizer.languageHypotheses(withMaximum: candidates.count)
        guard let best = hypotheses.max(by: { $0.value < $1.value }), best.value > 0.6,
              let language = LingvaLanguage.matching(best.key.rawValue, in: candidates) else { return candidates[0] }
        return language
    }
}

/// The `timing` section of `translate`: pauses before translating, in milliseconds.
public struct LingvaTiming: Codable, Equatable, Sendable {
    /// After a pause in typing, for short text.
    public var shortDelayMs = 500
    /// After a pause, for text longer than `longTextChars`.
    public var longDelayMs = 200
    public var longTextChars = 15

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LingvaTiming()
        shortDelayMs = max(0, (try? c.decodeIfPresent(Int.self, forKey: .shortDelayMs)) ?? d.shortDelayMs)
        longDelayMs = max(0, (try? c.decodeIfPresent(Int.self, forKey: .longDelayMs)) ?? d.longDelayMs)
        longTextChars = max(0, (try? c.decodeIfPresent(Int.self, forKey: .longTextChars)) ?? d.longTextChars)
    }

    public func delay(for text: String) -> Duration {
        let long = text.trimmingCharacters(in: .whitespacesAndNewlines).count > longTextChars
        return .milliseconds(long ? longDelayMs : shortDelayMs)
    }
}
