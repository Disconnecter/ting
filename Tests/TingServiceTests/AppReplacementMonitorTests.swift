import AppKit
import BobukTestSupport
import XCTest
import TingCore
@testable import Ting

/// A Ting.app that tests replace at will, without files.
final class FakeAppOnDisk: @unchecked Sendable {
    static let original = AppFiles(bundle: FileIdentity(device: 1, inode: 10), executable: FileIdentity(device: 1, inode: 11))
    static let next = AppFiles(bundle: FileIdentity(device: 1, inode: 20), executable: FileIdentity(device: 1, inode: 21))
    static let missing = AppFiles(bundle: nil, executable: nil)

    private let lock = NSLock()
    private var current = FakeAppOnDisk.original
    private var looks = 0
    private var replaceAtLook: Int?

    var files: AppFiles {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }

    func replace() { files = Self.next }

    /// Replaces the app at the `count`-th look from now: in the middle of what a feature does.
    func replace(afterLooks count: Int) { lock.withLock { looks = 0; replaceAtLook = count } }

    private func look() -> AppFiles {
        lock.withLock {
            looks += 1
            if let at = replaceAtLook, looks >= at { current = Self.next }
            return current
        }
    }

    /// Keeps this fake alive, so `FakeAppOnDisk().gate` is enough for an app that never changes.
    private(set) lazy var gate = AppReplacementGate(app: URL(fileURLWithPath: "/nonexistent/Ting.app"),
                                                    read: { [self] in look() })
}

@MainActor
final class FakeUpdateRestart: UpdateRestartOwning {
    var ownsRestart = false
    var relaunchesAfterQuit = false
    private(set) var cancellations = 0
    func terminationCancelled() { cancellations += 1; ownsRestart = false }
}

@MainActor
final class FakeRelauncher: AppRelaunching {
    final class Prepared: PreparedRelaunch {
        private(set) var isCancelled = false
        func cancel() { isCancelled = true }
    }
    var error: Error?
    var log: (String) -> Void = { _ in }
    private(set) var prepared: [Prepared] = []

    func prepare() throws -> PreparedRelaunch {
        log("prepare")
        if let error { throw error }
        prepared.append(Prepared())
        return prepared.last!
    }
}

/// A monitor on fakes; `events` keeps the order of the prompt, the preparation and the quit.
@MainActor
final class ReplacementHarness {
    let disk = FakeAppOnDisk()
    let updater: UpdateRestartOwning
    let relauncher = FakeRelauncher()
    private(set) var events: [String] = []
    private(set) lazy var monitor = AppReplacementMonitor(gate: disk.gate, updater: updater, relauncher: relauncher,
                                                          terminate: { [unowned self] in self.events.append("quit") })

    init(updater: UpdateRestartOwning? = nil) {
        self.updater = updater ?? FakeUpdateRestart()
        relauncher.log = { [unowned self] in self.events.append($0) }
        monitor.onShowPrompt = { [unowned self] in self.events.append($0 ? "prompt (asked)" : "prompt") }
        monitor.onHidePrompt = { [unowned self] in self.events.append("hide") }
    }
}

@MainActor
final class AppReplacementMonitorTests: XCTestCase {
    private func wait(_ what: String, seconds: Double = 5, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out: \(what)") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: Detection on real files

    /// A real bundle in a temporary folder, replaced by a copy with the same content.
    func testARealBundleIsMonitoredAtItsPath() async throws {
        let temp = try TemporaryDirectory()
        defer { temp.remove() }
        let app = try temp.appBundle("Ting.app", executable: "Ting")
        let gate = AppReplacementGate(app: app, executable: app.appendingPathComponent("Contents/MacOS/Ting"))
        XCTAssertFalse(gate.check())
        var prompts = 0
        let monitor = AppReplacementMonitor(gate: gate, updater: FakeUpdateRestart(), relauncher: FakeRelauncher(), terminate: {})
        monitor.onShowPrompt = { _ in prompts += 1 }
        monitor.start()
        defer { monitor.stop() }
        XCTAssertTrue(monitor.isMonitoring)

        let copy = temp.url.appendingPathComponent("copy.app")
        try FileManager.default.copyItem(at: app, to: copy)
        try FileManager.default.removeItem(at: app)
        XCTAssertFalse(gate.check())
        XCTAssertEqual(gate.state, .missing)
        try FileManager.default.moveItem(at: copy, to: app)
        try await wait("the monitor sees the new copy") { monitor.restartRequired }
        XCTAssertEqual(prompts, 1)
        XCTAssertFalse(monitor.isMonitoring, "nothing is left to look for")
        // The new copy, seen by a new process, is clean.
        XCTAssertFalse(AppReplacementGate(app: app, executable: app.appendingPathComponent("Contents/MacOS/Ting")).check())
    }

    func testADevelopmentBuildIsNeverReplaced() {
        let gate = AppReplacementGate(app: nil, read: { FakeAppOnDisk.next })
        XCTAssertFalse(gate.check())
        let monitor = AppReplacementMonitor(gate: gate, updater: FakeUpdateRestart(), relauncher: FakeRelauncher(), terminate: {})
        monitor.start()
        XCTAssertFalse(monitor.isMonitoring)
        XCTAssertFalse(AppReplacementGate.shared.check(), "the test runner is no Ting.app")
    }

    func testAnActionWaitsForAnAppThatIsAwayForAMoment() async throws {
        let disk = FakeAppOnDisk()
        _ = disk.gate
        disk.files = FakeAppOnDisk.missing
        Task { try await Task.sleep(for: .milliseconds(120)); disk.replace() }
        try await disk.gate.settle(for: .seconds(5))
        XCTAssertEqual(disk.gate.state, .replaced)

        // An app that was moved away delays one action, not each of them.
        let gone = FakeAppOnDisk()
        _ = gone.gate
        gone.files = FakeAppOnDisk.missing
        try await gone.gate.settle(for: .milliseconds(100))
        let start = ContinuousClock.now
        try await gone.gate.settle(for: .seconds(5))
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(1))
        XCTAssertFalse(gone.gate.check(), "missing is not replaced")
    }

    // MARK: Prompt

    func testPromptsOnceAndLaterKeepsTingRunning() {
        let harness = ReplacementHarness()
        harness.monitor.poll()
        harness.disk.files = FakeAppOnDisk.missing
        harness.monitor.poll()
        XCTAssertEqual(harness.events, [])
        XCTAssertFalse(harness.monitor.offersRestart)

        harness.disk.replace()
        harness.monitor.poll()
        XCTAssertEqual(harness.events, ["prompt"])
        harness.monitor.later()
        for _ in 0..<3 { harness.monitor.poll() }
        XCTAssertEqual(harness.events, ["prompt"], "never again by itself, and Ting goes on")
        XCTAssertTrue(harness.monitor.restartRequired)
        XCTAssertTrue(harness.monitor.offersRestart)
        XCTAssertEqual(harness.relauncher.prepared.count, 0, "nothing without consent")
    }

    /// A check of a feature on another thread is enough: the monitor hears of it.
    func testACheckElsewherePrompts() async throws {
        let harness = ReplacementHarness()
        let monitor = harness.monitor
        harness.disk.replace()
        let gate = harness.disk.gate
        let isReplaced = await Task.detached { gate.check() }.value
        XCTAssertTrue(isReplaced)
        try await wait("prompt") { monitor.restartRequired }
        XCTAssertEqual(harness.events, ["prompt"])
    }

    func testRestartPreparesTheNewCopyBeforeItQuits() {
        let harness = ReplacementHarness()
        harness.monitor.restart()
        XCTAssertEqual(harness.events, [], "no restart without a replacement")
        harness.disk.replace()
        harness.monitor.poll()
        harness.monitor.restart()
        harness.monitor.restart()
        XCTAssertEqual(harness.events, ["prompt", "prepare", "hide", "quit"])
    }

    func testAFailedPreparationIsShownAndCanBeTriedAgain() {
        let harness = ReplacementHarness()
        harness.disk.replace()
        harness.monitor.poll()
        harness.relauncher.error = RelaunchError(message: "Not installed yet.")
        harness.monitor.restart()
        XCTAssertEqual(harness.events, ["prompt", "prepare", "prompt (asked)"], "Ting does not quit")
        XCTAssertEqual(harness.monitor.failure, "Not installed yet.")

        harness.relauncher.error = nil
        harness.monitor.restart()
        XCTAssertEqual(harness.events.suffix(3), ["prepare", "hide", "quit"])
        XCTAssertNil(harness.monitor.failure)
    }

    /// Unsaved Scratchpad text keeps Ting running: the helper must not start a copy at a later quit.
    func testACancelledQuitDropsTheHelperAndKeepsRestartAvailable() {
        let harness = ReplacementHarness()
        harness.disk.replace()
        harness.monitor.poll()
        harness.monitor.restart()
        harness.monitor.terminationCancelled()
        XCTAssertEqual(harness.relauncher.prepared.map(\.isCancelled), [true])
        XCTAssertEqual(harness.events, ["prompt", "prepare", "hide", "quit"], "no second prompt")
        XCTAssertTrue(harness.monitor.offersRestart)
        harness.monitor.restart()
        XCTAssertEqual(harness.events.suffix(3), ["prepare", "hide", "quit"])
        XCTAssertEqual(harness.relauncher.prepared.map(\.isCancelled), [true, false])
    }

    func testThePromptWindowIsBuiltWithoutShowingIt() throws {
        let harness = ReplacementHarness()
        let prompt = RestartPromptController(monitor: harness.monitor)
        let window = prompt.prepare()
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(window.title, "Restart Ting")
        XCTAssertGreaterThan(window.frame.height, 150)
    }

    // MARK: Status menu

    func testTheStatusMenuOffersRestartAndTriesAgain() throws {
        let harness = ReplacementHarness()
        let temp = try TemporaryDirectory()
        defer { temp.remove() }
        let model = AppModel(presentsWindows: false, store: ConfigStore(url: temp.url.appendingPathComponent("config.json")),
                             replacement: harness.monitor)
        let controller = StatusItemController(model: model, makesStatusItem: false, openSettings: {}, openWelcome: {})
        func restartItem() -> NSMenuItem? {
            let menu = NSMenu()
            controller.menuNeedsUpdate(menu)
            return menu.items.first { $0.title == "Restart Ting" }
        }
        XCTAssertNil(restartItem())
        harness.disk.replace()
        harness.monitor.poll()
        harness.monitor.later()
        harness.relauncher.error = RelaunchError(message: "Not yet.")
        for expected in ["prompt (asked)", "quit"] {
            let item = try XCTUnwrap(restartItem())
            _ = (item.target as? NSObject)?.perform(try XCTUnwrap(item.action))
            XCTAssertEqual(harness.events.last, expected)
            harness.relauncher.error = nil
        }
        XCTAssertTrue(controller.panelMenuItems().contains { $0.title == "Restart Ting" }, "also without a menu-bar icon")
    }

    // MARK: The real helper, with a fake opener

    func testTheHelperOpensTheInstalledCopyOnlyAfterTheOldProcessEnded() async throws {
        let temp = try TemporaryDirectory(prefix: "ting relaunch")
        defer { temp.remove() }
        let app = try temp.appBundle("Ting.app", executable: "Ting", info: ["CFBundleIdentifier": "io.bobuk.ting"])
        // The first call fails, as Launch Services may while the old process goes away.
        let opened = temp.url.appendingPathComponent("opened")
        let opener = try temp.executable("open", script: """
        [ -e "\(opened.path).first" ] || { : > "\(opened.path).first"; exit 1; }
        printf '%s' "$1" > "\(opened.path)"
        """)
        let old = Process()
        old.executableURL = URL(fileURLWithPath: "/bin/sleep")
        old.arguments = ["30"]
        try old.run()
        defer { if old.isRunning { old.terminate() } }
        let relaunch = try AppRelauncher(app: app, pid: old.processIdentifier, opener: opener).prepare()
        defer { relaunch.cancel() }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(FileManager.default.fileExists(atPath: opened.path + ".first"), "the old process still runs")
        old.terminate()
        try await wait("the new copy opens") { FileManager.default.fileExists(atPath: opened.path) }
        XCTAssertEqual(try String(contentsOf: opened, encoding: .utf8), app.path)
    }

    func testACancelledHelperOpensNothing() async throws {
        let temp = try TemporaryDirectory()
        defer { temp.remove() }
        let app = try temp.appBundle("Ting.app", executable: "Ting", info: ["CFBundleIdentifier": "io.bobuk.ting"])
        let opener = try temp.executable("open", script: ": > \"\(temp.url.path)/opened\"")
        let old = Process()
        old.executableURL = URL(fileURLWithPath: "/bin/sleep")
        old.arguments = ["30"]
        try old.run()
        try AppRelauncher(app: app, pid: old.processIdentifier, opener: opener).prepare().cancel()
        old.terminate()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(FileManager.default.fileExists(atPath: temp.url.path + "/opened"))
    }

    func testPreparationFailsForACopyThatCannotStart() throws {
        let temp = try TemporaryDirectory()
        defer { temp.remove() }
        func message(_ relauncher: AppRelauncher) -> String? {
            do { try relauncher.prepare().cancel(); return nil } catch { return error.localizedDescription }
        }
        let missing = temp.url.appendingPathComponent("Ting.app")
        XCTAssertEqual(message(AppRelauncher(app: missing)), "The new Ting is not completely installed at \(missing.path) yet.")
        let other = try temp.appBundle("Other.app", executable: "Ting", info: ["CFBundleIdentifier": "com.example.other"])
        XCTAssertEqual(message(AppRelauncher(app: other)), "The app at \(other.path) is not Ting.")
        let partial = try temp.appBundle("Partial.app", executable: "Ting", info: ["CFBundleIdentifier": "io.bobuk.ting"])
        try FileManager.default.removeItem(at: partial.appendingPathComponent("Contents/MacOS/Ting"))
        XCTAssertEqual(message(AppRelauncher(app: partial)), "The new Ting is not completely installed at \(partial.path) yet.")
        let whole = try temp.appBundle("Whole.app", executable: "Ting", info: ["CFBundleIdentifier": "io.bobuk.ting"])
        XCTAssertTrue(message(AppRelauncher(app: whole, shell: missing))?.hasPrefix("Ting could not start its restart helper") == true)
        XCTAssertNotNil(message(AppRelauncher(app: nil)))
    }
}
