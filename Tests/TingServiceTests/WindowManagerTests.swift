import AppKit
import ApplicationServices
import XCTest
import TingCore
@testable import Ting

@MainActor
final class WindowManagerTests: XCTestCase {
    private final class FakeWindowManager: WindowManaging {
        var calls: [(WindowCommand, Double, Bool)] = []
        var error: Error?

        func run(_ command: WindowCommand, gap: Double, respectStageManager: Bool) async throws {
            if let error { throw error }
            calls.append((command, gap, respectStageManager))
        }
    }

    private func model(windowManager: WindowManaging, hotkeys: HotkeyService? = nil) throws -> AppModel {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ting-window-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return AppModel(presentsWindows: false, store: ConfigStore(url: directory.appendingPathComponent("config.json")),
                        hotkeys: hotkeys, windowManager: windowManager)
    }

    private func key(_ value: String) -> Hotkey { Hotkey(string: value)! }

    /// A command runs in a task of its own, which a busy Mac may start late.
    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), what)
    }

    func testAccessibilityAndAppKitCoordinatesRoundTripAcrossPrimaryTop() {
        let accessibility = CGRect(x: -1200, y: 100, width: 800, height: 600)
        let appKit = WindowCoordinates.appKitRect(from: accessibility, primaryTop: 1080)
        XCTAssertEqual(appKit, CGRect(x: -1200, y: 380, width: 800, height: 600))
        XCTAssertEqual(WindowCoordinates.accessibilityRect(from: appKit, primaryTop: 1080), accessibility)
    }

    /// macOS answers Accessibility calls for Ting's own windows inside Ting by calling AppKit, so
    /// they must run on the main thread; other apps' windows run off it.
    func testTingsOwnWindowsAreMovedOnTheMainThread() {
        XCTAssertTrue(WindowManager.runsOnMainThread(pid: ProcessInfo.processInfo.processIdentifier))
        XCTAssertFalse(WindowManager.runsOnMainThread(pid: 1))
    }

    func testModelRunsACommandWithConfiguredGapAndHandlesPermission() async throws {
        let manager = FakeWindowManager()
        let model = try model(windowManager: manager)
        model.update { $0.windowManagement.gap = 13 }
        await model.runWindowCommand(.topRightQuarter).value
        XCTAssertEqual(manager.calls.map { $0.0 }, [.topRightQuarter])
        XCTAssertEqual(manager.calls.first?.1, 13)
        XCTAssertEqual(manager.calls.first?.2, false)

        manager.error = WindowManagementError.accessibility
        await model.runWindowCommand(.leftHalf).value
        XCTAssertEqual(manager.calls.map { $0.0 }, [.topRightQuarter])
    }

    func testRespectStageManagerBindingPersistsAndAppliesToNextCommand() async throws {
        let manager = FakeWindowManager()
        let model = try model(windowManager: manager)
        let binding = model.binding(\.windowManagement.respectStageManager)
        let store = ConfigStore(url: model.store.url)
        for value in [true, false] {
            binding.wrappedValue = value
            XCTAssertEqual(try store.load().get().windowManagement.respectStageManager, value)
            await model.runWindowCommand(.maximize).value
            XCTAssertEqual(manager.calls.last?.2, value)
        }
    }

    func testStageManagerReservesOnlyItsEdgeOfEachDisplay() {
        let leftDisplay = WindowDisplay(frame: CGRect(x: -1600, y: 100, width: 1600, height: 1000),
                                        visibleFrame: CGRect(x: -1550, y: 140, width: 1550, height: 930))
        let rightDisplay = WindowDisplay(frame: CGRect(x: 0, y: 0, width: 800, height: 600),
                                         visibleFrame: CGRect(x: 0, y: 0, width: 770, height: 575))
        XCTAssertEqual(leftDisplay.reservingStageManager(nil).visibleFrame, leftDisplay.visibleFrame)
        XCTAssertEqual(leftDisplay.reservingStageManager(.left).visibleFrame,
                       CGRect(x: -1360, y: 140, width: 1360, height: 930))
        XCTAssertEqual(rightDisplay.reservingStageManager(.right).visibleFrame,
                       CGRect(x: 0, y: 0, width: 600, height: 575))
        XCTAssertEqual(leftDisplay.reservingStageManager(.right).frame, leftDisplay.frame)
        let alreadyInset = WindowDisplay(frame: leftDisplay.frame,
                                         visibleFrame: CGRect(x: -1300, y: 140, width: 1300, height: 930))
        XCTAssertEqual(alreadyInset.reservingStageManager(.left).visibleFrame, alreadyInset.visibleFrame)
    }

    func testDirectWindowHotkeyRegistersAndDispatchesOncePerHold() async throws {
        let manager = FakeWindowManager()
        let service = HotkeyService(register: { _, _ in .active })
        let model = try model(windowManager: manager, hotkeys: service)
        model.update {
            $0.leader = self.key("home")
            $0.windowManagement.gap = 7
            $0.windowManagement.shortcuts = [.init(command: .leftHalf, hotkey: self.key("cmd+f12"))]
        }
        var presses = 0
        service.onPress = { [weak model] in
            presses += 1
            model?.hotkeyPressed($0, at: $1)
        }
        service.onRelease = { [weak model] in model?.hotkeyReleased($0) }

        XCTAssertEqual(HotkeyService.Slot(rawValue: HotkeyService.Slot.windowBase), .window(0))
        XCTAssertEqual(HotkeyService.Slot(rawValue: HotkeyService.Slot.microBase), .micro(0), "Window ids stay below micro-app ids")
        XCTAssertEqual(HotkeyService.Slot(rawValue: HotkeyService.Slot.windowBase - 1),
                       .quicklink(Int(HotkeyService.Slot.windowBase - HotkeyService.Slot.quicklinkBase) - 1), "Quicklink ids stay below window ids")
        XCTAssertEqual(HotkeyService.Slot(rawValue: HotkeyService.Slot.quicklinkBase - 1), .application(Int(HotkeyService.Slot.quicklinkBase) - 4))
        XCTAssertEqual(service.hotkey(.window(0)), key("cmd+f12"))
        service.receive(.window(0), pressed: true)
        service.receive(.window(0), pressed: true)
        XCTAssertEqual(presses, 1, "A repeat of the held key is dropped at once")
        try await wait("the first command") { !manager.calls.isEmpty }
        XCTAssertEqual(manager.calls.map { $0.0 }, [.leftHalf])
        XCTAssertEqual(manager.calls.first?.1, 7)
        service.receive(.window(0), pressed: false)
        service.receive(.window(0), pressed: true)
        XCTAssertEqual(presses, 2)
        try await wait("the second command") { manager.calls.count >= 2 }
        XCTAssertEqual(manager.calls.map { $0.0 }, [.leftHalf, .leftHalf])
    }

    func testWindowHotkeyOSConflictAppearsOnTheCommand() throws {
        let manager = FakeWindowManager()
        let service = HotkeyService(register: { hotkey, _ in
            hotkey == self.key("cmd+f12") ? .failed("Already used by another app.") : .active
        })
        let model = try model(windowManager: manager, hotkeys: service)
        model.update {
            $0.leader = self.key("home")
            $0.windowManagement.shortcuts = [.init(command: .maximize, hotkey: self.key("cmd+f12"))]
        }
        XCTAssertEqual(model.windowHotkeyProblem(.maximize), "Already used by another app.")
        XCTAssertTrue(model.needsAttention)
    }

    // MARK: Accessibility answers (#137)

    private let displays = [WindowDisplay(frame: CGRect(x: 0, y: 0, width: 1000, height: 800),
                                          visibleFrame: CGRect(x: 0, y: 0, width: 1000, height: 800))]

    private func run(_ ax: FakeAX, _ command: WindowCommand = .leftHalf) -> WindowManagementError? {
        do {
            try WindowAccessibilityWorker(gate: FakeAppOnDisk().gate, api: ax.api)
                .run(command, gap: 0, pid: FakeAX.pid, displays: displays)
            return nil
        } catch { return error as? WindowManagementError }
    }

    func testAFocusedWindowMovesAndTheMainWindowStandsInForAMissingOne() {
        let ax = FakeAX()
        XCTAssertNil(run(ax))
        XCTAssertEqual(ax.frame, CGRect(x: 0, y: 0, width: 500, height: 800))
        XCTAssertFalse(ax.reads.contains(kAXMainWindowAttribute))
        // Absent, unsupported, or unreadable for a reason of that attribute alone.
        for answer in [FakeAX.Answer.error(.noValue), .error(.attributeUnsupported), .error(.failure), .value("text" as CFString)] {
            let ax = FakeAX()
            ax.answers[kAXFocusedWindowAttribute] = answer
            XCTAssertNil(run(ax), "\(answer)")
            XCTAssertEqual(ax.frame, CGRect(x: 0, y: 0, width: 500, height: 800))
        }
    }

    func testNoWindowIsReportedOnlyWhenTheAppSaysSo() {
        for error in [AXError.noValue, .attributeUnsupported] {
            let ax = FakeAX()
            ax.answers = [kAXFocusedWindowAttribute: .error(error), kAXMainWindowAttribute: .error(error)]
            XCTAssertEqual(run(ax), .noFocusedWindow)
        }
        // The focused window is unknown, not absent.
        let ax = FakeAX()
        ax.answers = [kAXFocusedWindowAttribute: .error(.failure), kAXMainWindowAttribute: .error(.noValue)]
        XCTAssertEqual(run(ax), .accessibilityFailure(AXError.failure.rawValue))
        ax.answers = [kAXFocusedWindowAttribute: .error(.noValue), kAXMainWindowAttribute: .error(.invalidUIElement)]
        XCTAssertEqual(run(ax), .accessibilityFailure(AXError.invalidUIElement.rawValue))
    }

    func testARefusalAndAMissingAnswerAreReportedAsSuch() {
        for (error, expected) in [(AXError.apiDisabled, WindowManagementError.accessDenied), (.cannotComplete, .notResponding)] {
            for name in [kAXFocusedWindowAttribute, kAXPositionAttribute, kAXSizeAttribute] {
                let ax = FakeAX()
                ax.answers[name] = .error(error)
                XCTAssertEqual(run(ax), expected, name)
                XCTAssertEqual(ax.sets, [])
                XCTAssertFalse(ax.reads.contains(kAXMainWindowAttribute), "the app would answer the same again")
            }
        }
    }

    func testMalformedAnswersAreNotAMissingWindow() {
        let ax = FakeAX()
        ax.answers = [kAXFocusedWindowAttribute: .value("text" as CFString), kAXMainWindowAttribute: .error(.noValue)]
        XCTAssertEqual(run(ax), .invalidResponse)
        for name in [kAXPositionAttribute, kAXSizeAttribute] {
            var range = CFRange(location: 0, length: 1)
            for value in ["text" as CFString, AXValueCreate(.cfRange, &range)!] as [CFTypeRef] {
                let ax = FakeAX()
                ax.answers[name] = .value(value)
                XCTAssertEqual(run(ax), .invalidResponse, name)
            }
            let ax = FakeAX()
            ax.answers[name] = .error(.noValue)
            XCTAssertEqual(run(ax), .frameUnavailable, "a missing value stays what it was")
        }
    }

    func testAFailedSettableCheckIsNotAFixedWindow() {
        for (name, fixed) in [(kAXPositionAttribute, WindowManagementError.windowCannotMove), (kAXSizeAttribute, .windowCannotResize)] {
            let cases: [(AXError, Bool, WindowManagementError)] = [
                (.success, false, fixed), (.attributeUnsupported, false, fixed), (.noValue, false, fixed),
                (.apiDisabled, false, .accessDenied), (.cannotComplete, false, .notResponding),
                (.illegalArgument, false, .accessibilityFailure(AXError.illegalArgument.rawValue)),
            ]
            for (error, settable, expected) in cases {
                let ax = FakeAX()
                ax.settable[name] = (error, settable)
                XCTAssertEqual(run(ax), expected, "\(name) \(error.rawValue)")
                XCTAssertEqual(ax.sets, [])
            }
        }
    }

    func testAFailedMoveAndRestoreBehaveAsBefore() throws {
        let ax = FakeAX()
        ax.setErrors[kAXPositionAttribute] = .failure
        XCTAssertEqual(run(ax), .operationFailed)
        ax.setErrors[kAXPositionAttribute] = .apiDisabled
        XCTAssertEqual(run(ax), .accessDenied)
        XCTAssertEqual(run(FakeAX(), .restore), .noRestoreFrame)

        let moved = FakeAX()
        let worker = WindowAccessibilityWorker(gate: FakeAppOnDisk().gate, api: moved.api)
        try worker.run(.maximize, gap: 0, pid: FakeAX.pid, displays: displays)
        XCTAssertEqual(moved.frame, CGRect(x: 0, y: 0, width: 1000, height: 800))
        try worker.run(.restore, gap: 0, pid: FakeAX.pid, displays: displays)
        XCTAssertEqual(moved.frame, FakeAX.startFrame)
    }

    func testPermissionAndAMissingAppAreReportedAsBefore() async {
        func error(trusted: Bool, pid: pid_t?) async -> WindowManagementError? {
            let manager = WindowManager(gate: FakeAppOnDisk().gate, api: FakeAX().api, isTrusted: { trusted }, frontmostPID: { pid })
            do { try await manager.run(.leftHalf, gap: 0, respectStageManager: false); return nil } catch { return error as? WindowManagementError }
        }
        let denied = await error(trusted: false, pid: FakeAX.pid), noApp = await error(trusted: true, pid: nil)
        XCTAssertEqual(denied, .accessibility)
        XCTAssertEqual(noApp, .noFocusedApplication)
    }
}

/// One app with one window, answering without Accessibility.
final class FakeAX: @unchecked Sendable {
    enum Answer { case value(CFTypeRef), error(AXError) }

    static let pid: pid_t = 999_999
    static let startFrame = CGRect(x: 100, y: 100, width: 400, height: 300)

    private let lock = NSRecursiveLock()
    /// In Accessibility coordinates.
    private(set) var frame = FakeAX.startFrame
    private(set) var reads: [String] = []
    private(set) var sets: [String] = []
    /// Replace the ordinary answers, by attribute.
    var answers: [String: Answer] = [:]
    var settable: [String: (AXError, Bool)] = [:]
    var setErrors: [String: AXError] = [:]
    /// Runs before every read and every change.
    var onCall: (() -> Void)?

    var api: WindowAccessibilityAPI {
        WindowAccessibilityAPI(copyAttribute: { [self] _, name in copy(name) },
                               isSettable: { [self] _, name in lock.withLock { settable[name] ?? (.success, true) } },
                               setAttribute: { [self] _, name, value in set(name, value) })
    }

    private func copy(_ name: String) -> (AXError, CFTypeRef?) {
        lock.withLock {
            reads.append(name)
            onCall?()
            switch answers[name] {
            case .value(let value): return (.success, value)
            case .error(let error): return (error, nil)
            case nil: break
            }
            switch name {
            case kAXFocusedWindowAttribute, kAXMainWindowAttribute: return (.success, AXUIElementCreateApplication(Self.pid + 1))
            case kAXPositionAttribute: return (.success, AXValueCreate(.cgPoint, &frame.origin))
            case kAXSizeAttribute: return (.success, AXValueCreate(.cgSize, &frame.size))
            default: return (.noValue, nil)
            }
        }
    }

    private func set(_ name: String, _ value: CFTypeRef) -> AXError {
        lock.withLock {
            sets.append(name)
            onCall?()
            if let error = setErrors[name] { return error }
            if name == kAXPositionAttribute { AXValueGetValue(value as! AXValue, .cgPoint, &frame.origin) }
            if name == kAXSizeAttribute { AXValueGetValue(value as! AXValue, .cgSize, &frame.size) }
            return .success
        }
    }
}
