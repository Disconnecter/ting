import Foundation

/// A keyboard layout: which character each key gives, and back.
public struct LingvaKeymap: Sendable {
    /// A key code with Carbon modifier bits (shift 2, option 8).
    public struct Key: Hashable, Sendable {
        public var code: UInt16
        public var modifiers: UInt8
        public init(code: UInt16, modifiers: UInt8) {
            self.code = code
            self.modifiers = modifiers
        }
    }

    public let id: String
    private let characters: [Key: Character]
    private let keysOf: [Character: Key]

    /// `keys` in order of preference: when two keys give the same character, the first one wins.
    public init(id: String, keys: [(Key, Character)]) {
        self.id = id
        var characters: [Key: Character] = [:]
        var keysOf: [Character: Key] = [:]
        for (key, character) in keys {
            characters[key] = characters[key] ?? character
            keysOf[character] = keysOf[character] ?? key
        }
        self.characters = characters
        self.keysOf = keysOf
    }

    /// The character typed on this layout with the key that gives `character` on `other`.
    func character(typing character: Character, from other: LingvaKeymap) -> Character? {
        other.keysOf[character].flatMap { characters[$0] }
    }

    func has(_ character: Character) -> Bool { keysOf[character] != nil }
}

/// Words typed with the wrong keyboard layout ("ghbdtn" meant "привет" on ЙЦУКЕН, "ыфафкш" meant "safari").
/// Word by word, like keyswitch's base detector: a word the spell checker knows, or one that looks
/// technical (digits, `_`, `@`, `/`, camelCase, ABBREVIATION), stays. Another word is re-typed on each
/// other layout and taken when the spell checker knows the result, or else when the result is a typo of a
/// known word and the word as typed is not. One-letter words follow the others.
public enum LingvaLayoutFix {
    /// The fixed text, or nil when no word changes. `isWord` asks the spell checker about one word;
    /// `guesses` gives its corrections of a misspelled word.
    public static func fix(_ text: String, keymaps: [LingvaKeymap], isWord: (String) -> Bool,
                           guesses: (String) -> [String] = { _ in [] }) -> String? {
        guard keymaps.count > 1 else { return nil }
        var parts = runs(of: text)
        var changedLong = false
        var short: [(Int, String)] = []
        for (index, part) in parts.enumerated() where !part.first!.isWhitespace {
            guard let retyped = retype(part, keymaps: keymaps, isWord: isWord, guesses: guesses) else { continue }
            if part.filter(\.isLetter).count > 1 {
                parts[index] = retyped
                changedLong = true
            } else {
                short.append((index, retyped))
            }
        }
        guard changedLong else { return nil }
        for (index, retyped) in short { parts[index] = retyped }
        return parts.joined()
    }

    static func retype(_ word: String, keymaps: [LingvaKeymap], isWord: (String) -> Bool,
                       guesses: (String) -> [String]) -> String? {
        let typed = core(word)
        guard !typed.isEmpty, !isTechnical(word), !isWord(typed) else { return nil }
        let options = variants(of: word, keymaps: keymaps)
        if let known = options.first(where: { isWord(core($0)) }) { return known }
        // A typo on the wrong layout ("зкштщгтсшфешщт" is "prinounciation"): the variant nearest to a
        // correction, when nearer than the word as typed is to its own (then it is a typo, not a layout).
        guard typed.count >= 4 else { return nil }
        var best = distanceToGuess(typed, guesses) ?? Int.max
        var found: String?
        for option in options {
            guard let distance = distanceToGuess(core(option), guesses), distance < best else { continue }
            best = distance
            found = option
        }
        return found
    }

    /// Every distinct re-typing of the word on the other layouts.
    static func variants(of word: String, keymaps: [LingvaKeymap]) -> [String] {
        let characters = Array(word)
        guard let first = characters.firstIndex(where: \.isLetter), let last = characters.lastIndex(where: \.isLetter)
        else { return [] }
        var found: [String] = []
        for from in keymaps where characters.allSatisfy({ !$0.isLetter || from.has($0) }) {
            for to in keymaps where to.id != from.id {
                let converted = characters.map { to.character(typing: $0, from: from) ?? $0 }
                guard converted != characters else { continue }
                // Punctuation keys can be letters on the other layout ("," is "б"): an edge changes only into
                // a letter, and both ways are tried ("Ghbdtn," is "Привет,", "[jhjij." is "хорошо.").
                for (lead, tail) in [(true, true), (true, false), (false, true), (false, false)] {
                    let result = String(characters.indices.map { index -> Character in
                        let edge = index < first ? lead : index > last ? tail : nil
                        guard let edge else { return converted[index] }
                        return edge && converted[index].isLetter ? converted[index] : characters[index]
                    })
                    let candidate = core(result)
                    if !candidate.isEmpty, candidate.allSatisfy(\.isLetter), !found.contains(result) { found.append(result) }
                }
            }
        }
        return found
    }

    /// Edits from the word to its nearest correction, when that is a typo's worth: one per five letters, at least one.
    static func distanceToGuess(_ word: String, _ guesses: (String) -> [String]) -> Int? {
        let lower = word.lowercased()
        let nearest = guesses(word).map { editDistance(lower, $0.lowercased()) }.min()
        guard let nearest, nearest <= max(1, word.count / 5) else { return nil }
        return nearest
    }

    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty, !b.isEmpty else { return max(a.count, b.count) }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return previous[b.count]
    }

    /// The word without punctuation around it.
    static func core(_ word: String) -> String {
        String(word.drop { !$0.isLetter }.reversed().drop { !$0.isLetter }.reversed())
    }

    static func isTechnical(_ word: String) -> Bool {
        if word.contains(where: { $0.isNumber || "_@/\\".contains($0) }) { return true }
        let letters = word.filter(\.isLetter)
        if letters.count > 1, letters.allSatisfy(\.isUppercase) { return true }
        return zip(letters, letters.dropFirst()).contains { $0.isLowercase && $1.isUppercase }
    }

    /// Runs of whitespace and of everything else, in order.
    static func runs(of text: String) -> [String] {
        var parts: [String] = []
        for character in text {
            if let last = parts.last?.last, last.isWhitespace == character.isWhitespace {
                parts[parts.count - 1].append(character)
            } else {
                parts.append(String(character))
            }
        }
        return parts
    }
}
