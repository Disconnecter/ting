// The text of Scratchpad and its file. Typing is saved after a short pause, and at once when the
// window closes, Ting loses focus or quits. Edits another program makes show in the open window;
// when both sides changed, the other version is kept in a file of its own, so no text is lost.
import BobukSystem
import Foundation

@MainActor
final class ScratchpadFile {
    enum FileError: LocalizedError {
        case notText(String)

        var errorDescription: String? {
            switch self {
            case .notText(let name): "\(name) is not UTF-8 text, so Ting neither shows nor changes it."
            }
        }
    }

    let url: URL
    /// The text as the window has it.
    private(set) var text = ""
    /// Why the last read or save failed; nil when the file and the window agree or a save is due.
    private(set) var problem: String? { didSet { if problem != oldValue { onProblem?(problem) } } }
    /// False until the file was read: nothing is written over a file Ting could not read.
    private(set) var isLoaded = false
    /// The text changed outside this window.
    var onExternalChange: ((String) -> Void)?
    var onProblem: ((String?) -> Void)?

    /// What the file held when last read or written; nil when there was none.
    private var saved: Data?
    private var pending: DispatchWorkItem?
    private var watcher: FileWatcher?
    private let delay: TimeInterval

    init(url: URL, delay: TimeInterval = 0.5) {
        self.url = url
        self.delay = delay
    }

    /// `scratchpad.md` beside the config file; `<config>.scratchpad.md` beside a `$TING_CONFIG` file.
    nonisolated static func url(configURL: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        let folder = configURL.deletingLastPathComponent()
        let standard = home.appendingPathComponent(".config/ting/config.json").standardizedFileURL
        let isStandard = configURL.standardizedFileURL == standard
        return folder.appendingPathComponent(isStandard ? "scratchpad.md" : "\(configURL.lastPathComponent).scratchpad.md")
    }

    var hasUnsavedText: Bool { isLoaded && Data(text.utf8) != (saved ?? Data()) }

    // MARK: Reading

    /// Reads the file again and follows its changes until `stop`.
    func start() {
        // Text an earlier save could not write is tried again.
        if hasUnsavedText { flush() } else { reload() }
        guard watcher == nil else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        watcher = FileWatcher(url: (try? ConfigStore.writeTarget(for: url)) ?? url) { [weak self] in self?.reload() }
    }

    /// Saves what is left and stops following the file.
    func stop() {
        flush()
        watcher?.stop()
        watcher = nil
    }

    func reload() {
        do {
            let disk = try read()
            if isLoaded, disk == saved {
                // Undone edits need no save, so an old save error is over.
                if !hasUnsavedText { problem = nil }
                return
            }
            // Both sides changed: `save` keeps the other version in its own file.
            if hasUnsavedText {
                flush()
                return
            }
            let next = try Self.text(of: disk, name: url.lastPathComponent)
            saved = disk
            isLoaded = true
            problem = nil
            if Data(next.utf8) != Data(text.utf8) {
                text = next
                onExternalChange?(next)
            }
        } catch {
            // Text that is not saved yet stays in the window, and `save` reports the same problem.
            if !hasUnsavedText { isLoaded = false }
            problem = error.localizedDescription
        }
    }

    private func read() throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    private static func text(of data: Data?, name: String) throws -> String {
        guard let data else { return "" }
        guard let text = String(data: data, encoding: .utf8) else { throw FileError.notText(name) }
        return text
    }

    // MARK: Saving

    /// The person typed: save after a pause.
    func edit(_ next: String) {
        guard isLoaded else { return }
        text = next
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { _ = self?.flush() }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Saves now. False when text stays unsaved; `problem` then says why.
    @discardableResult
    func flush() -> Bool {
        pending?.cancel()
        pending = nil
        guard hasUnsavedText else {
            // The edits that could not be saved were undone: read the file again, which clears the
            // error when it still agrees. A file Ting could not read keeps its error.
            if isLoaded, problem != nil { reload() }
            return true
        }
        do {
            try save()
            problem = nil
            return true
        } catch {
            problem = "Not saved: \(error.localizedDescription)"
            return false
        }
    }

    private func save() throws {
        // A symlinked file stays a link, as the config file does.
        let target = try ConfigStore.writeTarget(for: url)
        let disk = try read()
        let data = Data(text.utf8)
        if let disk, disk != saved, disk != data, !disk.isEmpty { try keepOther(disk) }
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: target, options: .atomic)
        // Notes are private: a new file is readable only by its owner.
        if disk == nil { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path) }
        saved = data
        watcher?.fileWasReplaced()
    }

    /// `scratchpad (other version 2026-12-24 15.04.05).md` beside the file.
    private func keepOther(_ data: Data) throws {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH.mm.ss.SSS"
        let name = "\(url.deletingPathExtension().lastPathComponent) (other version \(format.string(from: Date()))).\(url.pathExtension)"
        let copy = url.deletingLastPathComponent().appendingPathComponent(name)
        try data.write(to: copy, options: .withoutOverwriting)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copy.path)
    }
}
