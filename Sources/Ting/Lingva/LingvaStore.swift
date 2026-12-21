// Lingva's settings as the panel reads them, its API keys (Keychain) and the learn list
// (lingva-anki.csv next to config.json, or where Settings puts it).
import AppKit
import BobukSystem
import Combine
import TingCore
import UniformTypeIdentifiers

/// Where Lingva keeps the DeepL and Google keys: one Keychain item per engine. Tests use memory.
protocol LingvaKeyStore: AnyObject {
    func key(for engine: LingvaSettings.Engine) -> String
    func setKey(_ key: String, for engine: LingvaSettings.Engine) throws
}

final class LingvaMemoryKeys: LingvaKeyStore {
    private var keys: [LingvaSettings.Engine: String] = [:]
    func key(for engine: LingvaSettings.Engine) -> String { keys[engine] ?? "" }
    func setKey(_ key: String, for engine: LingvaSettings.Engine) throws { keys[engine] = key.isEmpty ? nil : key }
}

final class LingvaKeychain: LingvaKeyStore {
    static let service = "io.bobuk.ting.lingva"
    /// Read once per engine: a translation runs on every pause in typing.
    private var cache: [LingvaSettings.Engine: String] = [:]

    private func item(_ engine: LingvaSettings.Engine) -> KeychainItem {
        KeychainItem(service: Self.service, account: engine.rawValue)
    }

    func key(for engine: LingvaSettings.Engine) -> String {
        guard engine.needsKey else { return "" }
        if let hit = cache[engine] { return hit }
        let key = (try? item(engine).readString()) ?? ""
        cache[engine] = key
        return key
    }

    func setKey(_ key: String, for engine: LingvaSettings.Engine) throws {
        guard engine.needsKey else { return }
        if key.isEmpty { try item(engine).delete() } else { try item(engine).write(key) }
        cache[engine] = key
    }
}

@MainActor
final class LingvaStore: ObservableObject {
    @Published private(set) var settings = LingvaSettings()
    /// Why the learn list cannot be used, shown in Settings.
    @Published private(set) var learnProblem: String?
    @Published private(set) var learnedFronts: Set<String> = []
    /// Bumped when a key is saved, so Settings and the panel read it again.
    @Published private(set) var keysRevision = 0
    /// Writes a change to config.json (AppModel's `update`).
    var onUpdate: ((_ change: (inout LingvaSettings) -> Void) -> Void)?

    private let keys: LingvaKeyStore
    /// config.json's folder: the learn list's default place.
    let configFolder: URL
    private var watcher: FileWatcher?

    init(keys: LingvaKeyStore, configFolder: URL) {
        self.keys = keys
        self.configFolder = configFolder
        watchLearn()
    }

    /// The rows' languages: those in config.json, else macOS's Preferred Languages as they are now.
    var languages: [LingvaLanguage] { settings.languages(preferred: Self.systemLanguages) }

    /// Preferred Languages read again each time, so a change in System Settings applies without a relaunch
    /// (`Locale.preferredLanguages` keeps what the app started with).
    static var systemLanguages: [String] {
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        let value = CFPreferencesCopyValue("AppleLanguages" as CFString, kCFPreferencesAnyApplication,
                                           kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return (value as? [String]) ?? Locale.preferredLanguages
    }

    func apply(_ next: LingvaSettings) {
        guard next != settings else { return }
        let moved = next.learnURL(folder: configFolder) != learnURL
        settings = next
        if moved { watchLearn() }
    }

    // MARK: Keys

    /// The key of the selected engine; Apple and the mock need none.
    var apiKey: String { apiKey(for: settings.engine) }

    func apiKey(for engine: LingvaSettings.Engine) -> String { keys.key(for: engine) }

    /// Saves the key, or removes it when empty. Returns why it failed.
    func setKey(_ key: String, for engine: LingvaSettings.Engine) -> String? {
        do {
            try keys.setKey(key.trimmingCharacters(in: .whitespacesAndNewlines), for: engine)
            keysRevision += 1
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: Learn list

    var learnURL: URL { settings.learnURL(folder: configFolder) }

    private func watchLearn() {
        learnedFronts = LingvaLearnCSV.fronts(in: readLearn())
        // The file's folder must exist; a path in a missing folder is reported on the first save.
        guard FileManager.default.fileExists(atPath: learnURL.deletingLastPathComponent().path) else { return watcher = nil }
        watcher = FileWatcher(url: learnURL) { [weak self] in
            MainActor.assumeIsolated { self?.reloadLearn() }
        }
    }

    /// Asks where to save the learn list: a folder (for `lingva-anki.csv` in it) or an existing list to add to.
    /// An open panel, not a save panel: that one would offer to replace an existing list, and nothing is replaced.
    func chooseLearnFile() {
        let panel = NSOpenPanel()
        panel.message = "Choose a folder for \(LingvaSettings.defaultLearnFileName), or an Anki CSV to add to."
        panel.prompt = "Use"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.commaSeparatedText, .folder]
        panel.directoryURL = learnURL.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        setLearnFile(isFolder ? url.appendingPathComponent(LingvaSettings.defaultLearnFileName) : url)
    }

    /// Nil: back to `lingva-anki.csv` next to config.json.
    func setLearnFile(_ url: URL?) {
        let home = NSHomeDirectory()
        let path = url.map { $0.path.hasPrefix(home + "/") ? "~" + $0.path.dropFirst(home.count) : $0.path }
        onUpdate? { $0.learnFile = path }
        learnProblem = nil
    }

    private func reloadLearn() {
        let fronts = LingvaLearnCSV.fronts(in: readLearn())
        if fronts != learnedFronts { learnedFronts = fronts }
    }

    /// Adds the entry, or removes it when its front is saved already. True when it is saved now.
    @discardableResult
    func toggleLearned(_ entry: LingvaLearnEntry) -> Bool {
        let front = LingvaLearnCSV.front(entry, settings.learnFront)
        guard !front.isEmpty else { return false }
        let csv = readLearn()
        let saved = learnedFronts.contains(front)
        let next = saved ? LingvaLearnCSV.removing(front: front, from: csv)
                         : LingvaLearnCSV.adding(LingvaLearnCSV.row(entry, front: settings.learnFront), to: csv)
        do {
            try SafeFile.write(Data(next.utf8), to: learnURL)
            learnedFronts = LingvaLearnCSV.fronts(in: next)
            learnProblem = nil
        } catch {
            learnProblem = "The learn list was not saved: \(error.localizedDescription)"
        }
        return !saved
    }

    func revealLearnFile() {
        if FileManager.default.fileExists(atPath: learnURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([learnURL])
        } else {
            NSWorkspace.shared.open(learnURL.deletingLastPathComponent())
        }
    }

    private func readLearn() -> String {
        (try? String(contentsOf: learnURL, encoding: .utf8)) ?? ""
    }
}
