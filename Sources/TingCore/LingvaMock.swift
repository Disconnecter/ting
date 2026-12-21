import Foundation

/// `"engine": "mock"`: translations from a small built-in table, for tests without a key or the network.
/// A text the table does not know comes back marked with the target: "[PL] text".
public enum LingvaMock {
    /// English, Polish, Russian.
    static let table: [[String]] = [
        ["cat", "kot", "кот"],
        ["word", "słowo", "слово"],
        ["hello", "cześć", "привет"],
        ["world", "świat", "мир"],
        ["house", "dom", "дом"],
        ["run", "biegać", "бежать"],
        ["receive", "otrzymać", "получить"],
        ["get", "dostać", "получать"],
        ["accept", "przyjąć", "принять"],
        ["pronunciation", "wymowa", "произношение"],
        ["accent", "akcent", "акцент"],
        ["speech", "mowa", "речь"],
        ["diction", "dykcja", "дикция"],
        ["intonation", "intonacja", "интонация"],
    ]
    private static let order: [LingvaLanguage] = [.en, .pl, .ru]

    /// `languages`: the configured ones, for guessing the source of a text the table does not know.
    public static func translate(_ text: String, to target: LingvaLanguage, from source: LingvaLanguage?,
                                 among languages: [LingvaLanguage] = [.en, .pl, .ru]) -> LingvaResult {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for row in table {
            guard let index = row.firstIndex(of: key), let column = order.firstIndex(of: target) else { continue }
            return LingvaResult(text: row[column], detected: (source ?? order[index]).code)
        }
        let detected = source ?? LingvaGuess.guess(text, among: languages)
        return LingvaResult(text: detected == target ? text : "[\(target.badge)] \(text)", detected: detected.code)
    }
}
