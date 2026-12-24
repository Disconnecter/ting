import Foundation
import Testing
import BobukCore
@testable import TingCore

@Suite struct LingvaLanguageTests {
    private let three: [LingvaLanguage] = [.en, .pl, .ru]

    @Test func guessesByScriptAndLetters() {
        #expect(LingvaGuess.guess("получить посылку", among: three) == .ru)
        #expect(LingvaGuess.guess("кот", among: three) == .ru)
        #expect(LingvaGuess.guess("odebrać paczkę", among: three) == .pl)
        #expect(LingvaGuess.guess("receive the package tomorrow", among: three) == .en)
        #expect(LingvaGuess.guess("123 !", among: three) == .en)
        #expect(LingvaGuess.guess("", among: three) == .en)
    }

    @Test func guessesAmongOtherLanguages() {
        let list = [LingvaLanguage("de"), LingvaLanguage("uk"), LingvaLanguage("ja"), LingvaLanguage("en")]
        #expect(LingvaGuess.guess("Straße", among: list) == LingvaLanguage("de"))
        #expect(LingvaGuess.guess("привіт", among: list) == LingvaLanguage("uk"))
        #expect(LingvaGuess.guess("こんにちは世界", among: list) == LingvaLanguage("ja"))
        #expect(LingvaGuess.guess("the weather is nice today", among: list) == .en)
        // A script none of them uses: the first language.
        #expect(LingvaGuess.guess("γειά", among: list) == LingvaLanguage("de"))
        // Cyrillic with Russian and Ukrainian: their own letters decide.
        #expect(LingvaGuess.guess("їжак", among: [.ru, LingvaLanguage("uk")]) == LingvaLanguage("uk"))
        #expect(LingvaGuess.guess("съешь", among: [LingvaLanguage("uk"), .ru]) == .ru)
    }

    @Test func codes() {
        #expect(LingvaLanguage("EN") == .en)
        #expect(LingvaLanguage("pt_BR").code == "pt")
        #expect(LingvaLanguage("zh-Hant-TW").code == "zh-Hant")
        #expect(LingvaLanguage("zh-CN").code == "zh-Hans")
        #expect(LingvaLanguage("zh-Hant").badge == "ZH-T")
        #expect(LingvaDeepL.target(.en) == "EN-US")
        #expect(LingvaDeepL.target(.pl) == "PL")
        #expect(LingvaDeepL.target(LingvaLanguage("pt")) == "PT-BR")
        #expect(LingvaDeepL.target(LingvaLanguage("zh-Hans")) == "ZH-HANS")
        #expect(LingvaDeepL.source(LingvaLanguage("zh-Hant")) == "ZH")
        #expect(LingvaGoogle.code(LingvaLanguage("zh-Hant")) == "zh-TW")
        #expect(LingvaGoogle.code(.ru) == "ru")
        #expect(LingvaLanguage.matching("EN", in: [.pl, .en]) == .en)
        #expect(LingvaLanguage.matching("zh-CN", in: [LingvaLanguage("zh-Hans")]) == LingvaLanguage("zh-Hans"))
        #expect(LingvaLanguage.matching("DE", in: [.pl, .en]) == nil)
    }

    @Test func systemLanguages() {
        #expect(LingvaLanguage.preferred(["en-US", "pl-PL", "ru-PL", "en-GB"]) == [.en, .pl, .ru])
        var s = LingvaSettings()
        #expect(s.languages(preferred: ["pl-PL", "de"]) == [.pl, LingvaLanguage("de")])
        #expect(s.languages(preferred: []) == [.en])
        s.languages = [.ru, .en]
        #expect(s.languages(preferred: ["pl-PL"]) == [.ru, .en])
        #expect(LingvaLanguage.all.contains(LingvaLanguage("zh-Hant")))
        #expect(LingvaLanguage.all.contains(.pl))
    }

    @Test func timingFollowsTextLength() {
        let t = LingvaTiming()
        #expect(t.delay(for: "short") == .milliseconds(500))
        #expect(t.delay(for: "a sentence longer than fifteen") == .milliseconds(200))
        #expect(t.delay(for: "   fifteen chars!!  ") == .milliseconds(500))
        var custom = t
        custom.longTextChars = 3
        custom.longDelayMs = 50
        #expect(custom.delay(for: "four") == .milliseconds(50))
    }
}

@Suite struct LingvaCorrectionTests {
    @Test func marksReplacedWords() {
        let text = "recieve the pakage"
        let c = LingvaCorrection.apply([
            LingvaMisspelling(range: NSRange(location: 12, length: 6), replacement: "package"),
            LingvaMisspelling(range: NSRange(location: 0, length: 7), replacement: "receive"),
        ], to: text)
        #expect(c.text == "receive the package")
        #expect(c.isChanged)
        #expect(c.segments == [.init("receive", changed: true), .init(" the ", changed: false), .init("package", changed: true)])
    }

    @Test func noMisspellingsKeepsText() {
        let c = LingvaCorrection.apply([], to: "fine text")
        #expect(c.text == "fine text")
        #expect(!c.isChanged)
    }

    @Test func ignoresOverlapsAndRangesOutside() {
        let c = LingvaCorrection.apply([
            LingvaMisspelling(range: NSRange(location: 0, length: 3), replacement: "one"),
            LingvaMisspelling(range: NSRange(location: 1, length: 3), replacement: "x"),
            LingvaMisspelling(range: NSRange(location: 50, length: 2), replacement: "y"),
        ], to: "oen two")
        #expect(c.text == "one two")
    }

    @Test func utf16Ranges() {
        let c = LingvaCorrection.apply([LingvaMisspelling(range: NSRange(location: 3, length: 3), replacement: "кот")], to: "😀 кто")
        #expect(c.text == "😀 кот")
    }
}

@Suite struct LingvaDeepLTests {
    @Test func hostByKey() {
        #expect(LingvaDeepL.host(forKey: "abc:fx") == "api-free.deepl.com")
        #expect(LingvaDeepL.host(forKey: "abc") == "api.deepl.com")
    }

    @Test func requestBody() throws {
        let r = LingvaDeepL.request(text: "a&b ą", target: .en, source: .pl, key: "k:fx")
        #expect(r.url?.absoluteString == "https://api-free.deepl.com/v2/translate")
        #expect(r.value(forHTTPHeaderField: "Authorization") == "DeepL-Auth-Key k:fx")
        #expect(String(decoding: try #require(r.httpBody), as: UTF8.self) == "text=a%26b%20%C4%85&target_lang=EN-US&source_lang=PL")
        let auto = LingvaDeepL.request(text: "x", target: .ru, source: nil, key: "k")
        #expect(String(decoding: try #require(auto.httpBody), as: UTF8.self) == "text=x&target_lang=RU")
    }

    @Test func decodesAndFails() throws {
        let t = try LingvaDeepL.decode(Data(#"{"translations":[{"detected_source_language":"PL","text":"cat"}]}"#.utf8))
        #expect(t == LingvaResult(text: "cat", detected: "PL"))
        #expect(throws: LingvaFailure("DeepL: unexpected answer")) { try LingvaDeepL.decode(Data("{}".utf8)) }
        #expect(LingvaDeepL.failure(status: 456, body: Data()).description == "DeepL: quota used up (456)")
        #expect(LingvaDeepL.failure(status: 400, body: Data(#"{"message":"Bad request"}"#.utf8)).description == "DeepL: Bad request")
        #expect(LingvaDeepL.failure(status: 500, body: Data()).description == "DeepL: HTTP 500")
    }
}

@Suite struct LingvaGoogleTests {
    @Test func requestBody() throws {
        let r = LingvaGoogle.request(texts: ["a&b ą", "x"], target: LingvaLanguage("zh-Hans"), source: .pl, key: "g")
        #expect(r.url?.absoluteString == "https://translation.googleapis.com/language/translate/v2")
        #expect(r.value(forHTTPHeaderField: "X-Goog-Api-Key") == "g")
        #expect(String(decoding: try #require(r.httpBody), as: UTF8.self) == "q=a%26b%20%C4%85&q=x&target=zh-CN&format=text&source=pl")
    }

    @Test func decodesAndFails() throws {
        let all = try LingvaGoogle.decodeAll(Data(#"{"data":{"translations":[{"translatedText":"kot","detectedSourceLanguage":"en"},{"translatedText":"pies"}]}}"#.utf8))
        #expect(all == [LingvaResult(text: "kot", detected: "en"), LingvaResult(text: "pies", detected: nil)])
        #expect(throws: LingvaFailure("Google: unexpected answer")) { try LingvaGoogle.decodeAll(Data("{}".utf8)) }
        let badKey = Data(#"{"error":{"code":400,"message":"API key not valid. Please pass a valid API key."}}"#.utf8)
        #expect(LingvaGoogle.failure(status: 400, body: badKey, server: "ESF").description == "Google: the key was refused (400)")
        let badTarget = Data(#"{"error":{"code":400,"message":"Invalid Value"}}"#.utf8)
        #expect(LingvaGoogle.failure(status: 400, body: badTarget, server: "Google Frontend").description == "Google: Invalid Value")
        #expect(LingvaGoogle.failure(status: 403, body: Data("<html>".utf8)).description
                == #"Blocked by a proxy (403), not Google: turn off "Use the macOS proxy settings" in Settings › Lingva"#)
    }
}

@Suite struct LingvaDictionaryEntryTests {
    // Real entry text from New Oxford American Dictionary on macOS 27.
    @Test func parsesHeadwordPronunciationAndSenses() {
        let e = LingvaDictionaryEntry.parse("receive re·ceive | rəˈsēv | verb [with object] 1 be given something: she received her prize. • take delivery of (something). 2 suffer: the event received coverage. PHRASES be at the receiving end", word: "receive")
        #expect(e.headword == "re·ceive")
        #expect(e.pronunciation == "rəˈsēv")
        #expect(e.body == "verb [with object]\n1 be given something: she received her prize.\n• take delivery of (something).\n2 suffer: the event received coverage.\n\nPHRASES be at the receiving end")
    }

    @Test func homographNumberIsNotTheHeadword() {
        let e = LingvaDictionaryEntry.parse("cat 1 | kat | noun 1 a small domesticated mammal.", word: "cat")
        #expect(e.headword == "cat")
        #expect(e.pronunciation == "kat")
    }

    @Test func keepsLaterPipes() {
        let e = LingvaDictionaryEntry.parse("run | rən | verb (, running | ˈrəniNG |) 1 move fast.", word: "run")
        #expect(e.pronunciation == "rən")
        #expect(e.body.hasPrefix("verb (, running | ˈrəniNG |)"))
    }

    @Test func noPronunciation() {
        let e = LingvaDictionaryEntry.parse("plain text only", word: "plain")
        #expect(e == LingvaDictionaryEntry(headword: "plain", pronunciation: nil, body: "plain text only"))
    }
}

@Suite struct LingvaLearnCSVTests {
    private let entry = LingvaLearnEntry(source: .ru, languages: [.en, .pl, .ru], texts: [.en: "cat", .pl: "kot", .ru: "кот \"x\""],
                                   pronunciation: "kat")

    @Test func englishFront() {
        #expect(LingvaLearnCSV.row(entry, front: .english) == #""cat","PL: kot<br>RU: кот ""x""<br>EN | kat |""#)
    }

    @Test func typedFront() {
        #expect(LingvaLearnCSV.row(entry, front: .typed) == #""кот ""x""","EN: cat<br>PL: kot<br>EN | kat |""#)
    }

    @Test func withoutEnglishTheFirstLanguageIsTheFront() {
        let e = LingvaLearnEntry(source: .ru, languages: [.pl, LingvaLanguage("de"), .ru], texts: [.pl: "kot", LingvaLanguage("de"): "Katze", .ru: "кот"],
                           pronunciation: nil)
        #expect(LingvaLearnCSV.row(e, front: .english) == #""kot","DE: Katze<br>RU: кот""#)
    }

    @Test func addFindRemove() {
        var csv = LingvaLearnCSV.adding(LingvaLearnCSV.row(entry, front: .english), to: "")
        #expect(csv.hasPrefix(LingvaLearnCSV.header))
        csv = LingvaLearnCSV.adding(#""dog","PL: pies""#, to: csv)
        #expect(LingvaLearnCSV.fronts(in: csv) == ["cat", "dog"])
        csv = LingvaLearnCSV.removing(front: "cat", from: csv)
        #expect(LingvaLearnCSV.fronts(in: csv) == ["dog"])
        #expect(csv.hasPrefix(LingvaLearnCSV.header))
    }

    @Test func escapesHTML() {
        let e = LingvaLearnEntry(source: .en, languages: [.en, .pl], texts: [.en: "a<b", .pl: "x&y\nz"], pronunciation: nil)
        #expect(LingvaLearnCSV.row(e, front: .english) == #""a<b","PL: x&amp;y<br>z""#)
    }
}

@Suite struct LingvaSettingsTests {
    @Test func missingKeysTakeDefaults() throws {
        let s = try JSONDecoder().decode(LingvaSettings.self, from: Data(#"{"learnEnabled":true,"returnAction":"paste"}"#.utf8))
        var expected = LingvaSettings()
        expected.learnEnabled = true
        #expect(s == expected)
        #expect(s.languages == nil)
        #expect(s.dictionaries.isEmpty)
        #expect(s.dictionaryNames(for: .pl).first == "Uniwersalny słownik języka polskiego")
        #expect(s.dictionaryNames(for: LingvaLanguage("de")).isEmpty)
        #expect(s.timing == LingvaTiming())
        #expect(s.showDetails)
        #expect(!LingvaSettings().learnEnabled)
        #expect(LingvaSettings().engine == .deepl)
        #expect(LingvaSettings().learnFront == .typed)
    }

    @Test func learnFileLocation() {
        let folder = URL(fileURLWithPath: "/cfg")
        var s = LingvaSettings()
        #expect(s.learnURL(folder: folder).path == "/cfg/lingva-anki.csv")
        s.learnFile = "~/Anki/words.csv"
        #expect(s.learnURL(folder: folder).path == NSHomeDirectory() + "/Anki/words.csv")
        s.learnFile = "/tmp/x.csv"
        #expect(s.learnURL(folder: folder).path == "/tmp/x.csv")
        s.learnFile = "  "
        #expect(s.learnURL(folder: folder).path == "/cfg/lingva-anki.csv")
    }

    @Test func hotkeyAndBadValues() throws {
        let s = try JSONDecoder().decode(LingvaSettings.self, from: Data(#"{"hotkey":"cmd+opt+t","learnEnabled":"yes","returnAction":"fly"}"#.utf8))
        #expect(s.hotkey == Hotkey(string: "cmd+opt+t"))
        #expect(!s.learnEnabled)
        let again = try JSONDecoder().decode(LingvaSettings.self, from: JSONEncoder().encode(s))
        #expect(again == s)
    }

    @Test func configKeepsTheSection() throws {
        var config = Config()
        config.lingva.engine = .google
        config.lingva.hotkey = Hotkey(string: "cmd+opt+t")
        let again = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(config))
        #expect(again.lingva == config.lingva)
        // Off by default: its hotkey is not Lingva's until it is turned on.
        #expect(!again.lingva.enabled)
        #expect(LauncherHotkey.owner(of: Hotkey(string: "cmd+opt+t")!, in: again) == nil)
        config.lingva.enabled = true
        #expect(LauncherHotkey.owner(of: Hotkey(string: "cmd+opt+t")!, in: config) == .lingva)
    }

    @Test func newKeysRoundTrip() throws {
        let json = #"{"languages":["en","DE","zh-Hant"],"engine":"google","dictionaries":{"DE":["Duden"],"en":[]},"timing":{"shortDelayMs":300,"longDelayMs":-5}}"#
        let s = try JSONDecoder().decode(LingvaSettings.self, from: Data(json.utf8))
        #expect(s.languages == [.en, LingvaLanguage("de"), LingvaLanguage("zh-Hant")])
        #expect(s.engine == .google)
        #expect(s.dictionaryNames(for: LingvaLanguage("de")) == ["Duden"])
        #expect(s.dictionaryNames(for: .en).isEmpty)
        #expect(s.timing.shortDelayMs == 300)
        #expect(s.timing.longDelayMs == 0)
        let again = try JSONDecoder().decode(LingvaSettings.self, from: JSONEncoder().encode(s))
        #expect(again == s)
        let empty = try JSONDecoder().decode(LingvaSettings.self, from: Data(#"{"languages":[]}"#.utf8))
        #expect(empty.languages == nil)
    }
}

@Suite struct LingvaEngineAndProxyTests {
    @Test func mockTranslatesFromItsTable() {
        #expect(LingvaMock.translate("Kot", to: .en, from: nil) == LingvaResult(text: "cat", detected: "pl"))
        #expect(LingvaMock.translate("receive", to: .ru, from: nil).text == "получить")
        #expect(LingvaMock.translate("good morning", to: .pl, from: nil) == LingvaResult(text: "[PL] good morning", detected: "en"))
        #expect(LingvaMock.translate("cat", to: LingvaLanguage("de"), from: nil).text == "[DE] cat")
    }

    @Test func aProxyPageIsNotAKeyProblem() {
        let html = Data("<html><head>Access denied</head></html>".utf8)
        #expect(LingvaDeepL.failure(status: 403, body: html, server: "SomeProxy/1.0").description
                == #"Blocked by a proxy (403), not DeepL: turn off "Use the macOS proxy settings" in Settings › Lingva"#)
        #expect(LingvaDeepL.failure(status: 403, body: Data(#"{"message":"Forbidden"}"#.utf8)).description == "DeepL: the key was refused (403)")
    }

    @Test func defaults() throws {
        let s = try JSONDecoder().decode(LingvaSettings.self, from: Data(#"{"proxy":"none","engine":"warp"}"#.utf8))
        #expect(s.proxy == .none)
        #expect(s.engine == .deepl)
        #expect(LingvaSettings().proxy == .system)
    }

    @Test func appleNeedsNoKey() throws {
        let s = try JSONDecoder().decode(LingvaSettings.self, from: Data(#"{"engine":"apple"}"#.utf8))
        #expect(s.engine == .apple)
        #expect(!s.engine.needsKey)
        #expect(LingvaSettings.Engine.deepl.needsKey && LingvaSettings.Engine.google.needsKey)
        #expect(!LingvaSettings.Engine.mock.needsKey)
    }
}

@Suite struct LingvaSynonymTests {
    // Real entry text from Oxford American Writer's Thesaurus on macOS 27.
    @Test func firstSenseOfAThesaurusEntry() {
        let receive = "receive verb 1 Tony received his award at a gala lunch in Washington, D.C. | they received $650 in damages. be given, be presented with, be awarded, collect, accept, have conferred on one; get, obtain, gain; informal cop. ANTONYMS give, present. 2 she received a letter. be sent, be in receipt of."
        #expect(LingvaSynonyms.parse(receive, word: "receive") == ["collect", "accept", "get", "obtain", "gain", "be given"])
        let big = "big adjective 1 a big yard | big buildings. large, sizeable, of considerable size, substantial, good-size(d), great; informal whopping. 2 a big man. well built."
        #expect(LingvaSynonyms.parse(big, word: "big", limit: 10) == ["large", "sizeable", "substantial", "great", "of considerable size"])
    }

    @Test func contextCarriesTheFirstSense() {
        #expect(LingvaSynonyms.context(word: "pronunciation", body: "noun the way in which a word is pronounced: spelling does not")
                == #"Synonyms of the English word "pronunciation" (noun the way in which a word is pronounced). Each text is one synonym, in this sense."#)
        #expect(LingvaSynonyms.context(word: "receive", body: "verb [with object]\n1 be given something: she received")
                == #"Synonyms of the English word "receive" (verb [with object] 1 be given something). Each text is one synonym, in this sense."#)
        #expect(LingvaSynonyms.context(word: "cat", body: nil) == #"Synonyms of the English word "cat". Each text is one synonym, in this sense."#)
        let r = LingvaDeepL.request(texts: ["x"], target: .pl, source: .en, key: "k", context: "a b")
        #expect(String(decoding: r.httpBody ?? Data(), as: UTF8.self).hasSuffix("&context=a%20b"))
    }

    @Test func headwordOfAPhrase() {
        #expect(LingvaSynonyms.headword(of: "we lose") == "lose")
        #expect(LingvaSynonyms.headword(of: "I'm losing") == "lose")
        #expect(LingvaSynonyms.headword(of: "they forgot") == "forget")
        #expect(LingvaSynonyms.headword(of: "the cat") == "cat")
        #expect(LingvaSynonyms.headword(of: "a big house") == nil)
        #expect(LingvaSynonyms.headword(of: "to run away") == nil)
    }

    @Test func untranslatedSynonymsAreDropped() {
        #expect(LingvaSynonyms.translatedOnly(sources: ["dart", "rush", "Get"], translations: ["мчаться", "rush", "get"]) == ["мчаться"])
    }

    @Test func distinctKeepsOrder() {
        #expect(LingvaSynonyms.distinct(["otrzymać", "Otrzymać", "dostać", "receive", "", "odebrać."], excluding: "RECEIVE", limit: 5)
                == ["otrzymać", "dostać", "odebrać"])
    }

    @Test func severalTextsInOneRequest() throws {
        let r = LingvaDeepL.request(texts: ["get", "obtain"], target: .pl, source: .en, key: "k:fx")
        #expect(String(decoding: try #require(r.httpBody), as: UTF8.self) == "text=get&text=obtain&target_lang=PL&source_lang=EN")
        let all = try LingvaDeepL.decodeAll(Data(#"{"translations":[{"text":"dostać"},{"text":"uzyskać"}]}"#.utf8))
        #expect(all.map(\.text) == ["dostać", "uzyskać"])
    }
}

@Suite struct LingvaLayoutFixTests {
    /// Key code = position in the row strings; shifted keys use modifier 2.
    static func keymap(_ id: String, _ plain: String, _ shifted: String) -> LingvaKeymap {
        let keys = plain.enumerated().map { (LingvaKeymap.Key(code: UInt16($0.offset), modifiers: 0), $0.element) }
            + shifted.enumerated().map { (LingvaKeymap.Key(code: UInt16($0.offset), modifiers: 2), $0.element) }
        return LingvaKeymap(id: id, keys: keys)
    }
    static let us = keymap("us", "qwertyuiop[]asdfghjkl;'zxcvbnm,./`", "QWERTYUIOP{}ASDFGHJKL:\"ZXCVBNM<>?~")
    static let colemak = keymap("colemak", "qwfpgjluy;[]arstdhneio'zxcvbkm,./`", "QWFPGJLUY:{}ARSTDHNEIO\"ZXCVBKM<>?~")
    static let russian = keymap("ru", "йцукенгшщзхъфывапролджэячсмитьбю.ё", "ЙЦУКЕНГШЩЗХЪФЫВАПРОЛДЖЭЯЧСМИТЬБЮ,Ё")

    /// A toy spell checker.
    private static let words: Set<String> = ["safari", "hello", "world", "send", "привет", "мир", "как", "дела",
                                             "любовь", "хорошо", "я", "тебя", "люблю", "zażółć"]
    private func fix(_ text: String, _ keymaps: [LingvaKeymap] = [us, colemak, russian]) -> String? {
        LingvaLayoutFix.fix(text, keymaps: keymaps) { Self.words.contains($0.lowercased()) }
    }

    @Test func retypesBetweenLatinAndCyrillic() {
        #expect(fix("ghbdtn vbh") == "привет мир")
        let greeting = fix("Ghbdtn, rfr ltkf?")
        #expect(greeting == "Привет, как дела?", "\(greeting ?? "nil")")
        #expect(fix("ыфафкш") == "safari")
        #expect(fix("k.,jdm [jhjij.") == "любовь хорошо.")
    }

    @Test func retypesBetweenLatinLayouts() {
        // "hello" typed on Colemak while QWERTY was active, and back.
        #expect(fix("hkuu;") == "hello")
        #expect(fix("hfiiy") == "hello")
        #expect(fix("hkssr") == nil)  // no layout makes it a word
        #expect(fix("hello world") == nil)
    }

    @Test func typosOnTheWrongLayout() {
        // "pronunciation" misspelled while ЙЦУКЕН was active; the toy checker suggests the right word.
        let guesses: (String) -> [String] = { $0.lowercased() == "prinounciation" ? ["pronunciation"]
                                                : $0.lowercased() == "превет" ? ["привет"] : [] }
        let fix = { (text: String) in
            LingvaLayoutFix.fix(text, keymaps: [Self.us, Self.russian], isWord: { Self.words.contains($0.lowercased()) }, guesses: guesses)
        }
        #expect(fix("зкштщгтсшфешщт") == "prinounciation")
        #expect(fix("превет") == nil)  // a typo in the right layout stays
        #expect(fix("ащщифк") == nil)  // "foobar": no correction near it
        #expect(LingvaLayoutFix.editDistance("prinounciation", "pronunciation") == 2)
    }

    @Test func onlyWrongWordsChange() {
        #expect(fix("send ghbdtn") == "send привет")
        #expect(fix("zażółć") == nil)
    }

    @Test func oneLetterWordsFollowTheOthers() {
        #expect(fix("z nt,z k.,k.") == "я тебя люблю")
        #expect(fix("z") == nil)
    }

    @Test func technicalWordsStay() {
        #expect(fix("ghbdtn_1") == nil)
        #expect(fix("GHBDTN") == nil)
        #expect(fix("ghbDtn") == nil)
        #expect(fix("a/ghbdtn") == nil)
    }

    @Test func needsTwoLayouts() {
        #expect(fix("ghbdtn", [Self.us]) == nil)
    }
}

/// `Config.keepSearchFor` for one panel: Lingva's text, and the search of launcha, Emojja and Clipbawd.
@Suite struct SearchRetentionTests {
    private let closed = ContinuousClock.now

    private func kept(for duration: Duration = .seconds(30)) -> SearchRetention<String> {
        var retention = SearchRetention<String>(duration: duration)
        retention.keep("cat", closedAt: closed)
        return retention
    }

    @Test func keepsStrictlyLessThanTheDuration() {
        for (elapsed, expected) in [(Duration.zero, "cat"), (.milliseconds(29_999), "cat"), (.seconds(30), nil), (.seconds(8 * 3600), nil)] {
            var retention = kept()
            #expect(retention.take(at: closed + elapsed) == expected, "\(elapsed)")
            #expect(!retention.holdsSearch, "given or dropped once")
            #expect(retention.take(at: closed) == nil)
        }
    }

    @Test func offKeepsNothingAndDropsAKeptSearchForGood() {
        #expect(!kept(for: .zero).holdsSearch)
        #expect(!SearchRetention<String>().holdsSearch)
        var retention = kept()
        retention.duration = .zero
        #expect(!retention.holdsSearch)
        retention.duration = .seconds(180)
        #expect(retention.take(at: closed) == nil)
    }

    @Test func theDurationAtTheOpenCounts() {
        var shorter = kept()
        shorter.duration = .seconds(10)
        #expect(shorter.take(at: closed + .seconds(10)) == nil)
        var longer = kept()
        longer.duration = .seconds(60)
        #expect(longer.take(at: closed + .seconds(59)) == "cat")
    }

    @Test func aNewCloseReplacesAndDiscardForgets() {
        var retention = kept()
        retention.keep("house", closedAt: closed + .seconds(20))
        #expect(retention.take(at: closed + .seconds(45)) == "house")
        retention = kept()
        retention.discard()
        #expect(retention.take(at: closed) == nil)
    }
}

@Suite struct LingvaDictionaryLanguageTests {
    @Test func russianSectionsGetTheirOwnLines() {
        let e = LingvaDictionaryEntry.parse("кот -а́, м. Самец кошки. ФРАЗЫКот наплакал. ПРОИЗВОДНЫЕуменьш. ко́тик", word: "кот", dictionary: "D")
        #expect(e.pronunciation == nil)
        #expect(e.dictionary == "D")
        #expect(e.body == "кот -а́, м. Самец кошки.\n\nФРАЗЫ Кот наплакал.\n\nПРОИЗВОДНЫЕ уменьш. ко́тик")
    }

    @Test func examplePipesAreNotAPronunciation() {
        // Real entry text from Толковый словарь русского языка on macOS 27, asked for "тесты".
        let text = "тест [тэ] -а, м. (спец.). Система формализованных заданий. Тест на психологическую совместимость. | Тест на грамотность. | Выбрать верные ответы заданий теста. ПРОИЗВОДНЫЕприл. те́стовый, -ая, -ое."
        let e = LingvaDictionaryEntry.parse(text, word: "тесты")
        #expect(e.headword == "тесты")
        #expect(e.pronunciation == nil)
        #expect(e.body.hasPrefix("тест [тэ] -а, м."))
    }

    @Test func defaultDictionaries() {
        #expect(LingvaDictionaryEntry.defaults(for: .en) == [LingvaDictionaryEntry.americanEnglish])
        #expect(LingvaDictionaryEntry.defaults(for: .pl).first == "Uniwersalny słownik języka polskiego")
        #expect(LingvaDictionaryEntry.defaults(for: .ru).count == 2)
        #expect(LingvaDictionaryEntry.defaults(for: LingvaLanguage("fr")).isEmpty)
    }
}
