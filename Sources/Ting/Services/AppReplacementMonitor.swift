// Ting.app replaced under the running Ting (#137): one shared answer to "must Ting restart?", the
// one prompt about it, and the restart itself. The rules of detection are in TingCore
// (`AppReplacement.swift`).
import AppKit
import BobukCore
import BobukSystem
import Darwin
import Observation
import TingCore

/// Whether the app on disk is still the one this process runs. Every action that needs
/// Accessibility or posts events asks `check()` right before it acts, from any thread; the answer
/// costs two `stat` calls. Independent of the Accessibility permission.
final class AppReplacementGate: @unchecked Sendable {
    /// The gate of this process. `TingMain` creates it before the app starts.
    static let shared = AppReplacementGate(app: AppBundle.applicationURL, executable: AppBundle.executableURL)

    /// How long an action waits for an app that has just disappeared to come back.
    static let settleTime: Duration = .seconds(2)

    /// The installed app; nil for `swift run` and tests, which are never replaced.
    let app: URL?
    private let read: @Sendable () -> AppFiles
    private let lock = NSLock()
    private var detector: AppReplacementDetector?
    /// The app stayed away for a whole `settle()`: it was moved or deleted, so do not wait again.
    private var isGone = false
    private var replacedHandler: (@Sendable () -> Void)?

    init(app: URL?, read: @escaping @Sendable () -> AppFiles) {
        self.app = app
        self.read = read
        detector = app == nil ? nil : AppReplacementDetector(original: read())
    }

    convenience init(app: URL?, executable: URL) {
        self.init(app: app, read: {
            AppFiles(bundle: app.flatMap { Self.identity(of: $0, isFolder: true) },
                     executable: Self.identity(of: executable, isFolder: false))
        })
    }

    /// Runs once, on the thread whose check confirmed the replacement.
    func onReplaced(_ handler: @escaping @Sendable () -> Void) {
        lock.withLock { replacedHandler = handler }
    }

    var state: AppReplacementDetector.State { lock.withLock { detector?.state ?? .unchanged } }

    /// Looks at the disk again. True when Ting was replaced and must restart.
    func check() -> Bool {
        let (isReplaced, handler): (Bool, (@Sendable () -> Void)?) = lock.withLock {
            guard detector != nil else { return (false, nil) }
            if detector?.state == .replaced { return (true, nil) }
            let confirmed = detector?.observe(read()) == true
            if detector?.state != .missing { isGone = false }
            return (confirmed, confirmed ? replacedHandler : nil)
        }
        handler?()
        return isReplaced
    }

    func require(_ error: @autoclosure () -> Error) throws {
        if check() { throw error() }
    }

    /// Waits while an installer has the app away for a moment, so an action does not run in the gap
    /// between the old and the new copy. An app that stays away does not block Ting.
    func settle(for time: Duration = AppReplacementGate.settleTime) async throws {
        guard !check(), state == .missing, !(lock.withLock { isGone }) else { return }
        let deadline = ContinuousClock.now + time
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
            if check() || state != .missing { return }
        }
        lock.withLock { isGone = true }
    }

    /// Nil when there is nothing at `url`.
    static func identity(of url: URL, isFolder: Bool) -> FileIdentity? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        let device = UInt64(UInt32(bitPattern: info.st_dev)), inode = UInt64(info.st_ino)
        if isFolder { return FileIdentity(device: device, inode: inode) }
        return FileIdentity(device: device, inode: inode, size: Int64(info.st_size),
                            modified: Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec))
    }
}

/// Ting's own updater, which may replace the app and restart it by itself.
@MainActor
protocol UpdateRestartOwning: AnyObject {
    /// The updater is at work or about to restart Ting: no prompt beside it.
    var ownsRestart: Bool { get }
    /// The updater's helper waits for Ting to quit and then starts the installed copy, so quitting is enough.
    var relaunchesAfterQuit: Bool { get }
    /// Something kept Ting running although it was asked to quit.
    func terminationCancelled()
}

/// The shared "Ting must restart" state with its prompt and the restart.
@MainActor
@Observable
final class AppReplacementMonitor {
    static let shared = AppReplacementMonitor(gate: .shared, updater: BuiltInUpdateRestart.shared,
                                              relauncher: AppRelauncher(app: AppReplacementGate.shared.app))

    /// How often the disk and the updater are looked at again; changes in the app's folder are seen at once.
    static let pollInterval: TimeInterval = 2

    @ObservationIgnored let gate: AppReplacementGate
    @ObservationIgnored private let updater: UpdateRestartOwning
    @ObservationIgnored private let relauncher: AppRelaunching
    /// Quits Ting; it may refuse (unsaved Scratchpad text), see `terminationCancelled()`.
    @ObservationIgnored private let terminate: @MainActor () -> Void
    /// Puts the prompt on screen: `true` when the person asked for it, so it may take the focus.
    @ObservationIgnored var onShowPrompt: ((_ activate: Bool) -> Void)?
    @ObservationIgnored var onHidePrompt: (() -> Void)?

    /// Confirmed, until this process ends.
    private(set) var restartRequired = false
    /// Why the last restart could not be prepared; the prompt shows it and offers to try again.
    private(set) var failure: String?
    @ObservationIgnored private var hasPrompted = false
    @ObservationIgnored private var isRestarting = false
    @ObservationIgnored private var relaunch: PreparedRelaunch?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var watcher: FileWatcher?

    init(gate: AppReplacementGate, updater: UpdateRestartOwning, relauncher: AppRelaunching,
         terminate: @escaping @MainActor () -> Void = { NSApp.terminate(nil) }) {
        self.gate = gate
        self.updater = updater
        self.relauncher = relauncher
        self.terminate = terminate
        gate.onReplaced { [weak self] in
            Task { @MainActor in self?.poll() }
        }
    }

    /// The status menu offers Restart Ting: not while the updater is about to do it.
    var offersRestart: Bool { restartRequired && !updater.ownsRestart }

    func start() {
        guard let app = gate.app, timer == nil, !hasPrompted else { return }
        // The folder of the app, and the top of the bundle: Homebrew may keep the bundle folder and
        // replace what is in it. The timer sees the rest, and the end of an update.
        watcher = FileWatcher(url: app) { [weak self] in self?.poll() }
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer.tolerance = Self.pollInterval / 4
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        poll()
    }

    func stop() {
        watcher?.stop()
        watcher = nil
        timer?.invalidate()
        timer = nil
    }

    var isMonitoring: Bool { timer != nil }

    /// Looks again. The first time a replacement is confirmed and no updater handles it, prompts once.
    func poll() {
        guard gate.check() else { return }
        if !restartRequired { restartRequired = true }
        guard !hasPrompted, !isRestarting, !updater.ownsRestart else { return }
        hasPrompted = true
        stop()
        onShowPrompt?(false)
    }

    /// Later: Ting goes on and does not ask again; Restart Ting stays in the status menu.
    func later() { failure = nil }

    /// The person chose Restart, in the prompt or in the menu. The new copy is prepared first, so
    /// Ting quits only when something will start it again. While the updater works, it restarts Ting
    /// itself; quitting then would leave its update without a window.
    func restart() {
        guard offersRestart, !isRestarting else { return }
        hasPrompted = true
        do {
            if !updater.relaunchesAfterQuit { relaunch = try relauncher.prepare() }
        } catch {
            failure = error.localizedDescription
            onShowPrompt?(true)
            return
        }
        failure = nil
        isRestarting = true
        onHidePrompt?()
        terminate()
    }

    /// Ting was asked to quit and stays. Nothing may start a second copy later on.
    func terminationCancelled() {
        relaunch?.cancel()
        relaunch = nil
        isRestarting = false
        updater.terminationCancelled()
        poll()
    }
}

// MARK: - Relaunch

/// A helper that waits for Ting to quit.
@MainActor
protocol PreparedRelaunch: AnyObject {
    func cancel()
}

@MainActor
protocol AppRelaunching {
    /// Gets everything ready to start the installed copy once this process has ended. Throws, and
    /// leaves nothing behind, when that copy could not start.
    func prepare() throws -> PreparedRelaunch
}

struct RelaunchError: LocalizedError, Equatable {
    var message: String
    var errorDescription: String? { message }
}

/// Checks the installed copy, then starts a small shell helper that outlives Ting and opens that copy.
struct AppRelauncher: AppRelaunching {
    var app: URL?
    var bundleIdentifier = AppReplacementGate.bundleIdentifier
    var pid = ProcessInfo.processInfo.processIdentifier
    var shell = URL(fileURLWithPath: "/bin/sh")
    var opener = URL(fileURLWithPath: "/usr/bin/open")

    /// Arguments: the pid to wait for, the opener, the app. The opener is tried again because
    /// Launch Services may still know the process that has just ended.
    static let script = """
    trap '' HUP
    while kill -0 "$1" 2>/dev/null; do sleep 0.1; done
    n=0
    until "$2" "$3"; do n=$((n + 1)); [ "$n" -ge 10 ] && exit 1; sleep 0.5; done
    """

    func prepare() throws -> PreparedRelaunch {
        guard let app else { throw RelaunchError(message: "Ting does not run from an app that can be started again.") }
        try verify(app)
        let process = Process()
        process.executableURL = shell
        process.arguments = ["-c", Self.script, "ting-relaunch", String(pid), opener.path, app.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch {
            throw RelaunchError(message: "Ting could not start its restart helper: \(error.localizedDescription)")
        }
        return Helper(process: process)
    }

    /// Reads the files, not `Bundle`, which would answer with the cached old copy.
    private func verify(_ app: URL) throws {
        let contents = app.appendingPathComponent("Contents")
        guard let data = try? Data(contentsOf: contents.appendingPathComponent("Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let name = info["CFBundleExecutable"] as? String else {
            throw RelaunchError(message: "The new Ting is not completely installed at \(app.path) yet.")
        }
        guard info["CFBundleIdentifier"] as? String == bundleIdentifier else {
            throw RelaunchError(message: "The app at \(app.path) is not Ting.")
        }
        guard FileManager.default.isExecutableFile(atPath: contents.appendingPathComponent("MacOS/\(name)").path) else {
            throw RelaunchError(message: "The new Ting is not completely installed at \(app.path) yet.")
        }
    }

    private final class Helper: PreparedRelaunch {
        private let process: Process
        init(process: Process) { self.process = process }
        func cancel() { if process.isRunning { process.terminate() } }
    }
}

extension AppReplacementGate {
    static let bundleIdentifier = "io.bobuk.ting"
}
