// Settings › Lingva: engine and key (Keychain), languages, network, opening and forgetting, Return,
// timing, details, dictionaries and the learn list.
import AppKit
import BobukUI
import SwiftUI
import TingCore

struct LingvaSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        LingvaSettingsForm(store: model.lingva.store)
    }
}

private struct LingvaSettingsForm: View {
    @Environment(AppModel.self) private var model
    @ObservedObject var store: LingvaStore
    @State private var key = ""
    @State private var keyProblem: String?
    /// Read once: listing the dictionaries asks Dictionary Services for all of them.
    @State private var dictionaryNames: [String] = []

    private var settings: LingvaSettings { model.config.lingva }
    private var engine: LingvaSettings.Engine { settings.engine }

    var body: some View {
        Form {
            Section {
                SettingsToggle("Use Lingva", detail: settings.enabled
                    ? "Open it from launcha, a binding or its hotkey."
                    : "Lingva is off. launcha does not list it, and its hotkey and bindings do nothing.",
                    isOn: model.binding(\.lingva.enabled))
            } header: { SettingsSectionTitle("Lingva") }
            .id("lingva")
            if settings.enabled { sections }
        }
        .tingSettingsForm()
        .onAppear { dictionaryNames = LingvaDictionaries.availableNames }
    }

    @ViewBuilder private var sections: some View {
        Section {
            LabeledContent("Hotkey") { LingvaHotkeyField() }
            Picker("Translate with", selection: model.binding(\.lingva.engine)) {
                ForEach(LingvaSettings.Engine.allCases.filter { $0 != .mock || engine == .mock }, id: \.self) {
                    // Greyed out, not hidden: the choice exists, this Mac cannot run it.
                    Text($0 == .apple && !LingvaApple.isAvailable ? "Apple (macOS 26 or later)" : $0.title)
                        .tag($0)
                        .disabled($0 == .apple && !LingvaApple.isAvailable)
                }
            }
            if let privacy = engine.privacyNote { note(privacy) }
            if engine == .apple {
                note(LingvaApple.isAvailable
                     ? "Translates on this Mac, no key. Download each language in \(LingvaApple.downloadHint)."
                     : "Apple translation needs macOS 26 or later. Choose DeepL or Google.")
                if LingvaApple.isAvailable {
                    HStack {
                        Spacer()
                        Button("Download Languages…") { NSWorkspace.shared.open(LingvaApple.settingsURL) }
                    }
                }
            }
            if engine.needsKey {
                SecureField("\(engine.title) API key", text: $key, prompt: Text(keySaved ? "Saved in Keychain" : "Paste your key"))
                    .onSubmit(saveKey)
                HStack {
                    Text(keyProblem ?? keyStatus).foregroundStyle(keyProblem == nil ? Color.secondary : Color.red)
                        .font(.caption)
                    Spacer()
                    if keySaved { Button("Remove Key") { key = ""; saveKey() } }
                    Button("Save Key", action: saveKey).disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        } header: { SettingsSectionTitle("Engine") }
        .onChange(of: engine) { _, _ in key = ""; keyProblem = nil }

        languagesSection

        Section {
            Picker("Forget the text after", selection: model.binding(\.lingva.forgetAfterMinutes)) {
                ForEach(Self.forgetChoices(including: settings.forgetAfterMinutes), id: \.self) { minutes in
                    Text(minutes == 0 ? "Never" : "\(minutes) min").tag(minutes)
                }
            }
            Toggle("Show details beside the translations", isOn: model.binding(\.lingva.showDetails))
            note("The dictionary entry, or the selected row's full text. ⌘D shows or hides them for the current text.")
            Toggle("Use the macOS proxy settings", isOn: Binding(
                get: { settings.proxy == .system },
                set: { on in model.update { $0.lingva.proxy = on ? .system : .none } }))
            note("On (default): Apple's networking component (URLSession) applies the macOS proxy settings, including an auto-configuration (PAC) script. Off: Lingva connects directly, like curl.")
        } header: { SettingsSectionTitle("Panel") }

        Section {
            timingRow("Short text: pause before translating", \.shortDelayMs, unit: "ms", max: 3000, step: 50)
            timingRow("Long text: pause before translating", \.longDelayMs, unit: "ms", max: 3000, step: 50)
            timingRow("Text counts as long over", \.longTextChars, unit: "chars", max: 200, step: 5)
            note("When you stop typing, Lingva waits this long, then fixes the layout and spelling and translates, so half-typed words are left alone. Typing again starts over.")
        } header: { SettingsSectionTitle("Pause after typing") }

        Section {
            ForEach(store.languages, id: \.self) { language in
                Picker(language.name, selection: dictionaryBinding(language)) {
                    Text("Off").tag(DictionaryChoice.off)
                    Text(defaultTitle(language)).tag(DictionaryChoice.standard)
                    if case .custom = dictionaryChoice(language) {
                        Text("As in config.json").tag(dictionaryChoice(language))
                    }
                    Divider()
                    ForEach(dictionaryNames, id: \.self) { Text($0).tag(DictionaryChoice.named($0)) }
                }
            }
            note("A one-word row gets its entry from the dictionary of its language. English: New Oxford American gives respelling, Oxford Dictionary of English gives IPA; download them in Dictionary › Settings.")
            Toggle("Synonyms of one word (English thesaurus; the other languages through \(engine.title))",
                   isOn: model.binding(\.lingva.synonyms))
        } header: { SettingsSectionTitle("Dictionaries") }

        learnSection
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }

    // MARK: Key

    private var keySaved: Bool {
        _ = store.keysRevision
        return !store.apiKey(for: engine).isEmpty
    }

    private var keyStatus: String {
        let saved = store.apiKey(for: engine)
        guard !saved.isEmpty else { return "No key saved. Ting keeps it in the Keychain." }
        guard engine == .deepl else { return "Saved in Keychain" }
        return saved.hasSuffix(":fx") ? "Saved in Keychain · free plan" : "Saved in Keychain · pro plan"
    }

    private func saveKey() {
        keyProblem = store.setKey(key, for: engine)
        if keyProblem == nil { key = "" }
    }

    // MARK: Timing

    /// A title, then the value as an editable number with its unit and a stepper.
    private func timingRow(_ title: String, _ path: WritableKeyPath<LingvaTiming, Int>, unit: String, max: Int,
                           step: Int) -> some View {
        let value = Binding(get: { settings.timing[keyPath: path] },
                            set: { next in model.update { $0.lingva.timing[keyPath: path] = min(max, Swift.max(0, next)) } })
        return LabeledContent(title) {
            HStack(spacing: 6) {
                TextField(title, value: value, format: .number)
                    .labelsHidden().multilineTextAlignment(.trailing).frame(width: 56)
                // As wide as the widest unit: the numbers line up.
                ZStack(alignment: .leading) {
                    Text("chars").hidden()
                    Text(unit).foregroundStyle(.secondary)
                }
                Stepper(title, value: value, in: 0...max, step: step).labelsHidden()
            }
        }
    }

    // MARK: Languages

    @ViewBuilder private var languagesSection: some View {
        Section {
            Toggle("Follow Preferred Languages in System Settings", isOn: Binding(
                get: { settings.languages == nil },
                set: { follow in
                    let current = store.languages
                    model.update { $0.lingva.languages = follow ? nil : current }
                }))
            let languages = store.languages
            ForEach(Array(languages.enumerated()), id: \.element) { index, language in
                HStack {
                    Text(language.badge).font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary).frame(width: 34, alignment: .leading)
                    Text(language.name)
                    Spacer()
                    if settings.languages != nil {
                        Button { moveLanguage(index, by: -1) } label: { Image(systemName: "chevron.up") }
                            .buttonStyle(.borderless).disabled(index == 0)
                        Button { moveLanguage(index, by: 1) } label: { Image(systemName: "chevron.down") }
                            .buttonStyle(.borderless).disabled(index == languages.count - 1)
                        Button { removeLanguage(index) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).disabled(languages.count == 1)
                    }
                }
            }
            if settings.languages != nil {
                Picker("Add", selection: Binding<LingvaLanguage?>(get: { nil }, set: { $0.map(addLanguage) })) {
                    Text("Choose a language").tag(LingvaLanguage?.none)
                    ForEach(LingvaLanguage.all.filter { !languages.contains($0) }, id: \.self) {
                        Text($0.name).tag(LingvaLanguage?.some($0))
                    }
                }
            }
            note("One row per language, in this order. The first one is the default when the source is unclear.")
        } header: { SettingsSectionTitle("Languages") }
    }

    private func moveLanguage(_ index: Int, by step: Int) {
        guard var list = settings.languages, list.indices.contains(index + step) else { return }
        list.swapAt(index, index + step)
        model.update { $0.lingva.languages = list }
    }

    private func removeLanguage(_ index: Int) {
        guard var list = settings.languages, list.count > 1 else { return }
        list.remove(at: index)
        model.update { $0.lingva.languages = list }
    }

    private func addLanguage(_ language: LingvaLanguage) {
        let list = (settings.languages ?? store.languages) + [language]
        model.update { $0.lingva.languages = list }
    }

    // MARK: Dictionaries

    enum DictionaryChoice: Hashable {
        case off, standard, named(String), custom([String])
    }

    private func dictionaryChoice(_ language: LingvaLanguage) -> DictionaryChoice {
        guard let names = settings.dictionaries[language.code] else { return .standard }
        switch names.count {
        case 0: return .off
        case 1: return .named(names[0])
        default: return .custom(names)
        }
    }

    private func defaultTitle(_ language: LingvaLanguage) -> String {
        guard let first = LingvaDictionaryEntry.defaults(for: language).first else { return "Default (none)" }
        return "Default (\(first))"
    }

    private func dictionaryBinding(_ language: LingvaLanguage) -> Binding<DictionaryChoice> {
        Binding(
            get: { dictionaryChoice(language) },
            set: { choice in
                model.update {
                    switch choice {
                    case .off: $0.lingva.dictionaries[language.code] = []
                    case .standard: $0.lingva.dictionaries[language.code] = nil
                    case .named(let name): $0.lingva.dictionaries[language.code] = [name]
                    case .custom(let names): $0.lingva.dictionaries[language.code] = names
                    }
                }
            })
    }

    /// The usual choices, plus a value set by hand in config.json.
    static func forgetChoices(including current: Int) -> [Int] {
        Array(Set([0, 5, 15, 30, 60, current])).sorted { ($0 == 0 ? Int.max : $0) < ($1 == 0 ? Int.max : $1) }
    }

    // MARK: Learn

    private var learnSection: some View {
        Section {
            Toggle("Save words to an Anki CSV with ⌘L", isOn: model.binding(\.lingva.learnEnabled))
            if settings.learnEnabled { learnOptions }
            note("⌘L adds the selected entry to a CSV file, or removes it when it is there: the front in one language, the other languages and the English pronunciation on the back. Import the file in Anki with File › Import.")
        } header: { SettingsSectionTitle("Learn") }
    }

    @ViewBuilder private var learnOptions: some View {
        Picker("Card front", selection: model.binding(\.lingva.learnFront)) {
            Text("English").tag(LingvaSettings.LearnFront.english)
            Text("What I typed").tag(LingvaSettings.LearnFront.typed)
        }
        LabeledContent("File") {
            Text(store.learnURL.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        }
        HStack {
            Spacer()
            if settings.learnFile != nil {
                Button("Use Default") { store.setLearnFile(nil) }
            }
            Button("Change…") { store.chooseLearnFile() }
            Button("Reveal in Finder") { store.revealLearnFile() }
        }
        if let problem = store.learnProblem {
            Text(problem).font(.caption).foregroundStyle(.red)
        }
    }
}
