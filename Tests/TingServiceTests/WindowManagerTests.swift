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

    // MARK: The resulting frame decides (#139)

    private static let attempt = ["set AXSize", "set AXPosition", "set AXSize", "read AXPosition", "read AXSize"]
    private static let leftHalf = CGRect(x: 0, y: 0, width: 500, height: 800)

    private func worker(_ ax: FakeAX) -> WindowAccessibilityWorker {
        WindowAccessibilityWorker(gate: FakeAppOnDisk().gate, api: ax.api)
    }

    private func run(_ worker: WindowAccessibilityWorker, _ command: WindowCommand) -> WindowManagementError? {
        do {
            try worker.run(command, gap: 0, pid: FakeAX.pid, displays: displays)
            return nil
        } catch { return error as? WindowManagementError }
    }

    /// The calls of `setFrame` from its first change on.
    private func changes(_ ax: FakeAX) -> [String] { Array(ax.calls.drop { !$0.hasPrefix("set ") }) }

    func testAnErrorOfAnyChangeIsNoFailureWhenTheFrameIsReached() {
        for failing in [[1], [2], [3], [1, 2, 3]] {
            let ax = FakeAX()
            ax.reply = { failing.contains($0) ? .applied(.attributeUnsupported) : .applied(.success) }
            XCTAssertNil(run(ax), "\(failing)")
            XCTAssertEqual(ax.frame, Self.leftHalf)
            XCTAssertEqual(changes(ax), Self.attempt, "every change is made, then the frame is read once")
        }
    }

    func testAnErrorWithAMissedFrameFailsAfterTwoAttempts() {
        let unchanged = FakeAX()
        unchanged.reply = { _ in .ignored(.attributeUnsupported) }
        XCTAssertEqual(run(unchanged), .operationFailed)
        XCTAssertEqual(unchanged.frame, FakeAX.startFrame)
        XCTAssertEqual(changes(unchanged), Self.attempt + Self.attempt)

        for (name, frame) in [(kAXPositionAttribute, CGRect(x: 100, y: 100, width: 500, height: 800)),
                              (kAXSizeAttribute, CGRect(x: 0, y: 0, width: 400, height: 300))] {
            let ax = FakeAX()
            ax.setErrors[name] = .failure
            XCTAssertEqual(run(ax), .operationFailed, name)
            XCTAssertEqual(ax.frame, frame)
            XCTAssertEqual(changes(ax), Self.attempt + Self.attempt)
        }
    }

    func testAnErrorIsForgivenUpToTwoPointsFromTheTarget() {
        let offsets: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [(1, 0, 0, 0), (0, 1, 0, 0), (0, 0, 1, 0), (0, 0, -1, 0), (0, 0, 0, -1)]
        for (x, y, width, height) in offsets {
            for (points, expected) in [(CGFloat(2), nil), (2.5, WindowManagementError.operationFailed)] {
                let ax = FakeAX()
                ax.reply = { _ in .applied(.attributeUnsupported) }
                ax.acceptedOrigin = { CGPoint(x: $0.x + x * points, y: $0.y + y * points) }
                ax.acceptedSize = { CGSize(width: $0.width + width * points, height: $0.height + height * points) }
                XCTAssertEqual(run(ax), expected, "\((x, y, width, height)) × \(points)")
                XCTAssertEqual(ax.sets.count, expected == nil ? 3 : 6)
            }
        }
    }

    func testTheSecondAttemptRecovers() {
        // The first one is refused or silently dropped; the second one may answer with an error too.
        for first in [AXError.failure, .success] {
            for second in [AXError.success, .attributeUnsupported] {
                let ax = FakeAX()
                ax.reply = { $0 <= 3 ? .ignored(first) : .applied(second) }
                XCTAssertNil(run(ax))
                XCTAssertEqual(ax.frame, Self.leftHalf)
                XCTAssertEqual(changes(ax), Self.attempt + Self.attempt)
            }
        }
    }

    func testAnUnreadableFrameLeavesTheDecisionToTheChanges() {
        for failing in [nil, 1, 2, 3] {
            let ax = FakeAX()
            ax.frameUnreadableAfterSets = 3
            ax.reply = { $0 == failing ? .applied(.attributeUnsupported) : .applied(.success) }
            XCTAssertEqual(run(ax), failing == nil ? nil : .operationFailed, "\(String(describing: failing))")
            XCTAssertEqual(ax.sets.count, 3)
        }
        // The frame of the first attempt spills over the edge: it must not be used after the second.
        for failing in [nil, 4, 5, 6] {
            let ax = FakeAX()
            ax.frameUnreadableAfterSets = 6
            ax.acceptedSize = { CGSize(width: max($0.width, 700), height: $0.height) }
            ax.reply = { $0 == failing ? .applied(.attributeUnsupported) : .applied(.success) }
            XCTAssertEqual(run(ax, .rightHalf), failing == nil ? nil : .operationFailed, "\(String(describing: failing))")
            XCTAssertEqual(ax.sets.count, 6, "no correction from a stale frame")
        }
        // Nor may a failed first attempt count against a second one that was accepted.
        let ax = FakeAX()
        ax.frameUnreadableAfterSets = 6
        ax.reply = { $0 <= 3 ? .ignored(.failure) : .applied(.success) }
        XCTAssertNil(run(ax))
    }

    func testASizeRoundedToTerminalCellsIsASuccess() {
        let ax = FakeAX()
        ax.acceptedSize = { CGSize(width: ($0.width / 30).rounded(.down) * 30, height: ($0.height / 30).rounded(.down) * 30) }
        XCTAssertNil(run(ax))
        XCTAssertEqual(ax.frame, CGRect(x: 0, y: 0, width: 480, height: 780))
        XCTAssertEqual(changes(ax), Self.attempt + Self.attempt)
    }

    /// The saved frame is partly off the display: edge fitting would move it.
    private let offscreen = CGRect(x: 900, y: 100, width: 400, height: 300)

    func testRestoreJudgesItsFrameAndConsumesItOnSuccess() {
        let cases: [(String, (Int) -> FakeAX.Reply, Int)] = [
            ("accepted", { _ in .applied(.success) }, 3),
            ("first size error", { $0 == 1 ? .applied(.attributeUnsupported) : .applied(.success) }, 3),
            ("last size error", { $0 == 3 ? .applied(.attributeUnsupported) : .applied(.success) }, 3),
            ("reached by the second attempt with an error", { $0 <= 3 ? .ignored(.failure) : .applied(.attributeUnsupported) }, 6),
        ]
        for (name, reply, sets) in cases {
            let ax = FakeAX(frame: offscreen), worker = worker(ax)
            XCTAssertNil(run(worker, .maximize), name)
            ax.clearCalls()
            ax.reply = reply
            XCTAssertNil(run(worker, .restore), name)
            XCTAssertEqual(ax.frame, offscreen, name)
            XCTAssertEqual(changes(ax), sets == 3 ? Self.attempt : Self.attempt + Self.attempt, name)
            XCTAssertEqual(run(worker, .restore), .noRestoreFrame, name)
        }
    }

    func testRestoreIsNotFittedToTheEdge() {
        let ax = FakeAX(frame: offscreen), worker = worker(ax)
        XCTAssertNil(run(worker, .maximize))
        ax.clearCalls()
        ax.acceptedSize = { CGSize(width: max($0.width, 600), height: $0.height) }
        XCTAssertNil(run(worker, .restore))
        XCTAssertEqual(ax.frame, CGRect(x: 900, y: 100, width: 600, height: 300))
        XCTAssertEqual(changes(ax), Self.attempt + Self.attempt)
        XCTAssertEqual(run(worker, .restore), .noRestoreFrame)
    }

    func testAFailedRestoreKeepsTheSavedFrame() {
        let ax = FakeAX(frame: offscreen), worker = worker(ax)
        XCTAssertNil(run(worker, .maximize))
        ax.clearCalls()
        ax.reply = { _ in .ignored(.attributeUnsupported) }
        XCTAssertEqual(run(worker, .restore), .operationFailed)
        XCTAssertEqual(changes(ax), Self.attempt + Self.attempt)
        // The second attempt cannot be read, and one of its changes failed.
        ax.clearCalls()
        ax.frameUnreadableAfterSets = 6
        ax.reply = { $0 == 6 ? .ignored(.failure) : .ignored(.success) }
        XCTAssertEqual(run(worker, .restore), .operationFailed)
        XCTAssertEqual(ax.sets.count, 6)
        // Still saved; an unreadable frame after accepted changes consumes it.
        ax.clearCalls()
        ax.frameUnreadableAfterSets = 3
        ax.reply = { _ in .applied(.success) }
        XCTAssertNil(run(worker, .restore))
        XCTAssertEqual(ax.frame, offscreen)
        ax.frameUnreadableAfterSets = nil
        XCTAssertEqual(run(worker, .restore), .noRestoreFrame)
    }

    func testEdgeFittingJudgesTheCorrectedFrame() {
        let spilled = CGRect(x: 500, y: 0, width: 700, height: 800), corrected = CGRect(x: 300, y: 0, width: 700, height: 800)
        let cases: [(String, FakeAX.Reply, Bool, WindowManagementError?, CGRect)] = [
            ("accepted", .applied(.success), true, nil, corrected),
            ("error, reached", .applied(.attributeUnsupported), true, nil, corrected),
            ("error, missed", .ignored(.attributeUnsupported), true, .operationFailed, spilled),
            ("accepted, unreadable", .applied(.success), false, nil, corrected),
            ("error, unreadable", .applied(.attributeUnsupported), false, .operationFailed, corrected),
        ]
        for (name, reply, readable, expected, frame) in cases {
            let ax = FakeAX()
            ax.acceptedSize = { CGSize(width: max($0.width, 700), height: $0.height) }
            ax.reply = { $0 == 7 ? reply : .applied(.success) }
            if !readable { ax.frameUnreadableAfterSets = 7 }
            XCTAssertEqual(run(ax, .rightHalf), expected, name)
            XCTAssertEqual(ax.frame, frame, name)
            // A read stops at the position when that one is refused.
            let readBack = readable ? ["read AXPosition", "read AXSize"] : ["read AXPosition"]
            XCTAssertEqual(changes(ax), Self.attempt + Self.attempt + ["set AXPosition"] + readBack, name)
        }
    }

    func testALostPermissionStopsTheChangesAtOnce() {
        for moment in 1...7 {
            let ax = FakeAX()
            ax.acceptedSize = { CGSize(width: max($0.width, 700), height: $0.height) }
            ax.reply = { $0 == moment ? .ignored(.apiDisabled) : .applied(.success) }
            XCTAssertEqual(run(ax, .rightHalf), .accessDenied, "change \(moment)")
            XCTAssertEqual(ax.sets.count, moment)
        }
    }

    func testAReplacedTingStopsARetryAndACorrection() {
        for moment in 1...6 {
            let ax = FakeAX(), disk = FakeAppOnDisk()
            ax.acceptedSize = { CGSize(width: max($0.width, 700), height: $0.height) }
            ax.reply = {
                if $0 == moment { disk.replace() }
                return .applied(.attributeUnsupported)
            }
            XCTAssertEqual(run(WindowAccessibilityWorker(gate: disk.gate, api: ax.api), .rightHalf), .restartRequired, "change \(moment)")
            XCTAssertEqual(ax.sets.count, moment)
        }
    }

    func testEnhancedUserInterfaceIsPutBackAfterEveryOutcome() {
        let name = "AXEnhancedUserInterface"
        // The first change turns it off.
        let cases: [(FakeAX.Reply, WindowManagementError?, Int)] = [
            (.applied(.success), nil, 3), (.applied(.attributeUnsupported), nil, 3),
            (.ignored(.failure), .operationFailed, 6), (.ignored(.apiDisabled), .accessDenied, 1),
        ]
        for (reply, expected, count) in cases {
            let ax = FakeAX()
            ax.enhancedUserInterface = true
            ax.onCall = { if ax.sets.last == kAXSizeAttribute { XCTAssertEqual(ax.enhancedUserInterface, false) } }
            ax.reply = { ax.sets[$0 - 1] == name ? .applied(.success) : reply }
            XCTAssertEqual(run(ax), expected)
            XCTAssertEqual(ax.enhancedUserInterface, true)
            XCTAssertEqual(ax.sets.first, name)
            XCTAssertEqual(ax.sets.last, name)
            XCTAssertEqual(ax.sets.count, count + 2)
        }
        let ax = FakeAX(), disk = FakeAppOnDisk()
        ax.enhancedUserInterface = true
        ax.reply = {
            if $0 == 2 { disk.replace() }
            return .applied(.success)
        }
        XCTAssertEqual(run(WindowAccessibilityWorker(gate: disk.gate, api: ax.api), .leftHalf), .restartRequired)
        XCTAssertEqual(ax.sets, [name, kAXSizeAttribute, name])
        XCTAssertEqual(ax.enhancedUserInterface, true)
    }

    /// The whole way through `WindowManager`: only Ting's own windows are asked on the main thread.
    func testAccessibilityCallsRunOnTheThreadOfTheirApp() async {
        for (pid, main) in [(ProcessInfo.processInfo.processIdentifier, true), (FakeAX.pid, false)] {
            let ax = FakeAX()
            var threads: Set<Bool> = []
            ax.onCall = { threads.insert(Thread.isMainThread) }
            let manager = WindowManager(gate: FakeAppOnDisk().gate, api: ax.api, isTrusted: { true }, frontmostPID: { pid })
            // A Mac without a display ends in an error after the first reads; the thread is the same.
            try? await manager.run(.leftHalf, gap: 0, respectStageManager: false)
            XCTAssertEqual(threads, [main])
        }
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
    /// What a change does to the window and what the app answers: the two may disagree (#139).
    enum Reply { case applied(AXError), ignored(AXError) }

    static let pid: pid_t = 999_999
    static let startFrame = CGRect(x: 100, y: 100, width: 400, height: 300)

    private let lock = NSRecursiveLock()
    /// In Accessibility coordinates.
    private(set) var frame: CGRect
    private(set) var reads: [String] = []
    private(set) var sets: [String] = []
    /// Reads and changes in their order, as "read AXSize" and "set AXSize".
    private(set) var calls: [String] = []
    /// Replace the ordinary answers, by attribute.
    var answers: [String: Answer] = [:]
    var settable: [String: (AXError, Bool)] = [:]
    var setErrors: [String: AXError] = [:]
    /// The reply to a change by its number, from 1; `setErrors` wins.
    var reply: (Int) -> Reply = { _ in .applied(.success) }
    /// What the app makes of a requested origin or size.
    var acceptedOrigin: (CGPoint) -> CGPoint = { $0 }
    var acceptedSize: (CGSize) -> CGSize = { $0 }
    /// Once this many changes were made, the position and size cannot be read.
    var frameUnreadableAfterSets: Int?
    /// Nil: the app has no such attribute.
    var enhancedUserInterface: Bool?
    /// Runs before every read and every change.
    var onCall: (() -> Void)?

    init(frame: CGRect = FakeAX.startFrame) { self.frame = frame }

    /// Forgets the calls so far, so the numbers of changes start again at 1.
    func clearCalls() { lock.withLock { (reads, sets, calls) = ([], [], []) } }

    var api: WindowAccessibilityAPI {
        WindowAccessibilityAPI(copyAttribute: { [self] _, name in copy(name) },
                               isSettable: { [self] _, name in lock.withLock { settable[name] ?? (.success, true) } },
                               setAttribute: { [self] _, name, value in set(name, value) })
    }

    private func copy(_ name: String) -> (AXError, CFTypeRef?) {
        lock.withLock {
            reads.append(name)
            calls.append("read " + name)
            onCall?()
            switch answers[name] {
            case .value(let value): return (.success, value)
            case .error(let error): return (error, nil)
            case nil: break
            }
            if let limit = frameUnreadableAfterSets, sets.count >= limit,
               name == kAXPositionAttribute || name == kAXSizeAttribute { return (.failure, nil) }
            switch name {
            case kAXFocusedWindowAttribute, kAXMainWindowAttribute: return (.success, AXUIElementCreateApplication(Self.pid + 1))
            case kAXPositionAttribute: return (.success, AXValueCreate(.cgPoint, &frame.origin))
            case kAXSizeAttribute: return (.success, AXValueCreate(.cgSize, &frame.size))
            case "AXEnhancedUserInterface" where enhancedUserInterface != nil:
                return (.success, enhancedUserInterface! ? kCFBooleanTrue : kCFBooleanFalse)
            default: return (.noValue, nil)
            }
        }
    }

    private func set(_ name: String, _ value: CFTypeRef) -> AXError {
        lock.withLock {
            sets.append(name)
            calls.append("set " + name)
            onCall?()
            if let error = setErrors[name] { return error }
            switch reply(sets.count) {
            case .ignored(let error): return error
            case .applied(let error):
                apply(name, value)
                return error
            }
        }
    }

    private func apply(_ name: String, _ value: CFTypeRef) {
        switch name {
        case kAXPositionAttribute:
            var origin = CGPoint.zero
            AXValueGetValue(value as! AXValue, .cgPoint, &origin)
            frame.origin = acceptedOrigin(origin)
        case kAXSizeAttribute:
            var size = CGSize.zero
            AXValueGetValue(value as! AXValue, .cgSize, &size)
            frame.size = acceptedSize(size)
        case "AXEnhancedUserInterface": enhancedUserInterface = value as? Bool
        default: break
        }
    }
}
