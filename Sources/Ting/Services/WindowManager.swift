import AppKit
import ApplicationServices
import TingCore

@MainActor
protocol WindowManaging: AnyObject {
    func run(_ command: WindowCommand, gap: Double, respectStageManager: Bool) async throws
}

enum WindowManagementError: LocalizedError, Equatable {
    case accessibility
    case noFocusedApplication
    case noFocusedWindow
    case windowCannotMove
    case windowCannotResize
    case frameUnavailable
    case noOtherDisplay
    case noRestoreFrame
    case operationFailed
    /// Ting.app was replaced: Accessibility no longer answers this process reliably (#137).
    case restartRequired
    /// macOS or the app refused the Accessibility request, although Ting has the permission.
    case accessDenied
    case notResponding
    /// The app answered with a value of the wrong type.
    case invalidResponse
    /// Any other `AXError`, by its code.
    case accessibilityFailure(Int32)

    /// The failure of an Accessibility call; nil when it means that there is no such value.
    init?(_ error: AXError) {
        switch error {
        case .success, .noValue, .attributeUnsupported: return nil
        case .apiDisabled: self = .accessDenied
        case .cannotComplete: self = .notResponding
        default: self = .accessibilityFailure(error.rawValue)
        }
    }

    /// The failure concerns the whole app, so asking it for something else cannot help.
    var concernsWholeApp: Bool { self == .accessDenied || self == .notResponding }

    var errorDescription: String? {
        switch self {
        case .accessibility: "Allow Accessibility to move and resize windows."
        case .noFocusedApplication: "No application is active."
        case .noFocusedWindow: "The active application has no movable window."
        case .windowCannotMove: "This window does not allow other apps to move it."
        case .windowCannotResize: "This window does not allow other apps to resize it."
        case .frameUnavailable: "Ting could not read this window's frame."
        case .noOtherDisplay: "There is no other display."
        case .noRestoreFrame: "Ting has no saved frame for this window yet."
        case .operationFailed: "macOS did not move or resize the window."
        case .restartRequired: AppReplacementText.error
        case .accessDenied: "The active application refused Ting's Accessibility request."
        case .notResponding: "The active application did not answer Ting's Accessibility request."
        case .invalidResponse: "The active application gave an Accessibility answer that Ting cannot read."
        case .accessibilityFailure(let code): "Accessibility failed for the active application (error \(code))."
        }
    }
}

/// Converts between Accessibility's top-left desktop coordinates and AppKit's bottom-left coordinates.
enum WindowCoordinates {
    static func appKitRect(from accessibilityRect: CGRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x: accessibilityRect.minX, y: primaryTop - accessibilityRect.maxY,
               width: accessibilityRect.width, height: accessibilityRect.height)
    }

    static func accessibilityRect(from appKitRect: CGRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x: appKitRect.minX, y: primaryTop - appKitRect.maxY,
               width: appKitRect.width, height: appKitRect.height)
    }
}

/// The Accessibility calls of window commands; tests replace them.
struct WindowAccessibilityAPI: Sendable {
    var copyAttribute: @Sendable (AXUIElement, String) -> (AXError, CFTypeRef?) = { element, name in
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return (error, value)
    }
    var isSettable: @Sendable (AXUIElement, String) -> (AXError, Bool) = { element, name in
        var settable = DarwinBoolean(false)
        let error = AXUIElementIsAttributeSettable(element, name as CFString, &settable)
        return (error, settable.boolValue)
    }
    var setAttribute: @Sendable (AXUIElement, String, CFTypeRef) -> AXError = {
        AXUIElementSetAttributeValue($0, $1 as CFString, $2)
    }
}

/// Moves the focused window through the public macOS Accessibility API.
///
/// Only the permission check, the frontmost app and the display layout are read on the main
/// thread. The Accessibility calls for another app's window run off the main thread, so an app
/// that does not answer can never freeze Ting's panels. A window of Ting itself (Settings is in
/// front while you record a window hotkey) is the exception: macOS answers those calls inside
/// Ting by calling AppKit directly, which must happen on the main thread.
@MainActor
final class WindowManager: WindowManaging {
    private let worker: WindowAccessibilityWorker
    private let gate: AppReplacementGate
    private let isTrusted: () -> Bool
    private let frontmostPID: () -> pid_t?

    /// The defaults act on this Mac; tests pass their own.
    init(gate: AppReplacementGate = .shared, api: WindowAccessibilityAPI = WindowAccessibilityAPI(),
         isTrusted: @escaping () -> Bool = { AXIsProcessTrusted() },
         frontmostPID: @escaping () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }) {
        worker = WindowAccessibilityWorker(gate: gate, api: api)
        self.gate = gate
        self.isTrusted = isTrusted
        self.frontmostPID = frontmostPID
    }

    /// Ting's own windows are AppKit windows of this process: move them on the main thread.
    nonisolated static func runsOnMainThread(pid: pid_t) -> Bool {
        pid == ProcessInfo.processInfo.processIdentifier
    }

    func run(_ command: WindowCommand, gap: Double, respectStageManager: Bool) async throws {
        // First: a replaced Ting must restart, whatever macOS says about its permission.
        try gate.require(WindowManagementError.restartRequired)
        guard isTrusted() else { throw WindowManagementError.accessibility }
        try await gate.settle()
        guard let pid = frontmostPID() else { throw WindowManagementError.noFocusedApplication }
        let stageManager = respectStageManager && command != .restore ? StageManagerLayout.current : nil
        let displays = NSScreen.screens.map { screen in
            WindowDisplay(frame: screen.frame, visibleFrame: screen.visibleFrame)
                .reservingStageManager(stageManager)
        }
        if Self.runsOnMainThread(pid: pid) {
            try worker.run(command, gap: gap, pid: pid, displays: displays)
            return
        }
        try await Task.detached(priority: .userInitiated) { [worker] in
            try worker.run(command, gap: gap, pid: pid, displays: displays)
        }.value
    }
}

/// A display as AppKit reports it, copied on the main thread.
struct WindowDisplay: Sendable {
    var frame: CGRect
    var visibleFrame: CGRect

    func reservingStageManager(_ layout: StageManagerLayout?) -> WindowDisplay {
        guard let layout else { return self }
        return WindowDisplay(frame: frame, visibleFrame: layout.usableFrame(screen: frame, visible: visibleFrame))
    }
}

/// Runs the Accessibility calls of window commands on the thread it is called from, and keeps the
/// frames that `restore` returns to. Safe to call from any thread: only the saved frames are shared,
/// under a lock.
final class WindowAccessibilityWorker: @unchecked Sendable {
    private struct WindowIdentity: Hashable {
        var pid: pid_t
        var elementHash: Int
    }

    /// Seconds an unresponsive app may take to answer one Accessibility call.
    static let messagingTimeout: Float = 1
    /// Saved frames kept for `restore`; beyond this the oldest are forgotten.
    static let restoreLimit = 64

    private let gate: AppReplacementGate
    private let api: WindowAccessibilityAPI
    private let lock = NSLock()
    private var restoreFrames: [WindowIdentity: CGRect] = [:]
    private var restoreOrder: [WindowIdentity] = []

    init(gate: AppReplacementGate = .shared, api: WindowAccessibilityAPI = WindowAccessibilityAPI()) {
        self.gate = gate
        self.api = api
    }

    func run(_ command: WindowCommand, gap: Double, pid: pid_t, displays: [WindowDisplay]) throws {
        try reportingReplacement { try move(command, gap: gap, pid: pid, displays: displays) }
    }

    /// Checks before the work and again when it fails: the files, never the failure itself, say
    /// that Ting was replaced meanwhile, and then that is the reason to show.
    private func reportingReplacement(_ work: () throws -> Void) throws {
        try gate.require(WindowManagementError.restartRequired)
        do { try work() } catch {
            try gate.require(WindowManagementError.restartRequired)
            throw error
        }
    }

    private func move(_ command: WindowCommand, gap: Double, pid: pid_t, displays: [WindowDisplay]) throws {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, Self.messagingTimeout)
        let window = try commandWindow(of: application)
        AXUIElementSetMessagingTimeout(window, Self.messagingTimeout)
        let identity = WindowIdentity(pid: pid, elementHash: Int(CFHash(window)))
        let accessibilityFrame = try frame(of: window)
        guard let primary = displays.first(where: { $0.frame.origin == .zero }) ?? displays.first else {
            throw WindowManagementError.operationFailed
        }
        let primaryTop = primary.frame.maxY
        let current = WindowCoordinates.appKitRect(from: accessibilityFrame, primaryTop: primaryTop)
        guard let screenIndex = WindowDisplays.indexOfLargestOverlap(windowRect(current),
                                                                     among: displays.map { windowRect($0.frame) }) else {
            throw WindowManagementError.operationFailed
        }
        let screen = displays[screenIndex]

        if command == .restore {
            guard let original = savedFrame(for: identity) else { throw WindowManagementError.noRestoreFrame }
            try setFrame(original, of: window, in: application, primaryTop: primaryTop)
            forget(identity)
            return
        }

        let hadRestoreFrame = !remember(current, for: identity)
        do {
            let destination: CGRect
            let destinationDisplay: WindowDisplay
            switch command {
            case .previousDisplay, .nextDisplay:
                guard displays.count > 1 else { throw WindowManagementError.noOtherDisplay }
                let ordered = displays.indices.sorted {
                    let lhs = displays[$0].frame, rhs = displays[$1].frame
                    if lhs.minX != rhs.minX { return lhs.minX < rhs.minX }
                    return lhs.maxY > rhs.maxY
                }
                guard let index = ordered.firstIndex(of: screenIndex) else {
                    throw WindowManagementError.operationFailed
                }
                let offset = command == .previousDisplay ? -1 : 1
                let next = displays[ordered[(index + offset + ordered.count) % ordered.count]]
                destinationDisplay = next
                destination = cgRect(WindowGeometry.movedFrame(
                    windowRect(current), from: windowRect(screen.visibleFrame),
                    to: windowRect(next.visibleFrame), gap: gap))
            case .restore:
                throw WindowManagementError.noRestoreFrame
            default:
                guard let calculated = WindowGeometry.frame(for: command, current: windowRect(current),
                                                            visibleFrame: windowRect(screen.visibleFrame), gap: gap) else {
                    throw WindowManagementError.operationFailed
                }
                destination = cgRect(calculated)
                destinationDisplay = screen
            }
            try setFrame(destination, of: window, in: application, primaryTop: primaryTop,
                         layout: (destinationDisplay.visibleFrame, gap))
        } catch {
            if !hadRestoreFrame { forget(identity) }
            throw error
        }
    }

    /// Puts a window of a saved layout at `appKitFrame`: un-minimizes it, then sets the frame as
    /// window commands do. When the app keeps a larger size, the window keeps its position and is
    /// clamped inside `visibleFrame` (`WindowGeometry.fittedOrigin`, no gap).
    func place(_ window: AXUIElement, pid: pid_t, appKitFrame: CGRect, visibleFrame: CGRect,
               primaryTop: CGFloat) throws {
        try reportingReplacement {
            let application = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(application, Self.messagingTimeout)
            AXUIElementSetMessagingTimeout(window, Self.messagingTimeout)
            if isOn(kAXMinimizedAttribute, of: window) { _ = try set(kAXMinimizedAttribute, of: window, to: kCFBooleanFalse) }
            try setFrame(appKitFrame, of: window, in: application, primaryTop: primaryTop, layout: (visibleFrame, 0))
        }
    }

    /// The focused window, or the main window of an app that has no focused one. "No window" only
    /// when the app says so for both; a failed read is reported as what it is.
    private func commandWindow(of application: AXUIElement) throws -> AXUIElement {
        var focusedFailure: WindowManagementError?
        do {
            if let window = try element(application, kAXFocusedWindowAttribute) { return window }
        } catch let error as WindowManagementError {
            if error.concernsWholeApp { throw error }
            focusedFailure = error
        }
        if let window = try element(application, kAXMainWindowAttribute) { return window }
        throw focusedFailure ?? .noFocusedWindow
    }

    private func savedFrame(for identity: WindowIdentity) -> CGRect? {
        lock.withLock { restoreFrames[identity] }
    }

    /// Saves the frame before Ting first moves the window. Returns false when one was already saved.
    private func remember(_ frame: CGRect, for identity: WindowIdentity) -> Bool {
        lock.withLock {
            guard restoreFrames[identity] == nil else { return false }
            restoreFrames[identity] = frame
            restoreOrder.append(identity)
            while restoreOrder.count > Self.restoreLimit {
                restoreFrames[restoreOrder.removeFirst()] = nil
            }
            return true
        }
    }

    private func forget(_ identity: WindowIdentity) {
        lock.withLock {
            restoreFrames[identity] = nil
            restoreOrder.removeAll { $0 == identity }
        }
    }

    private func frame(of window: AXUIElement) throws -> CGRect {
        guard let positionValue = try attribute(window, kAXPositionAttribute),
              let sizeValue = try attribute(window, kAXSizeAttribute) else {
            throw WindowManagementError.frameUnavailable
        }
        guard CFGetTypeID(positionValue) == AXValueGetTypeID(), CFGetTypeID(sizeValue) == AXValueGetTypeID() else {
            throw WindowManagementError.invalidResponse
        }
        let positionAXValue = unsafeDowncast(positionValue, to: AXValue.self)
        let sizeAXValue = unsafeDowncast(sizeValue, to: AXValue.self)
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionAXValue, .cgPoint, &position),
              AXValueGetValue(sizeAXValue, .cgSize, &size) else {
            throw WindowManagementError.invalidResponse
        }
        return CGRect(origin: position, size: size)
    }

    /// Points the frame read back may differ from the target and still count as reached.
    static let frameTolerance: CGFloat = 2
    /// Not in the public headers. With it on (agterm, Chrome) the app animates Accessibility
    /// changes and drops a size set while the move is still running.
    private static let enhancedUserInterface = "AXEnhancedUserInterface"

    private func setFrame(_ appKitFrame: CGRect, of window: AXUIElement, in application: AXUIElement,
                          primaryTop: CGFloat, layout: (visibleFrame: CGRect, gap: Double)? = nil) throws {
        guard try isSettable(kAXPositionAttribute, on: window) else { throw WindowManagementError.windowCannotMove }
        guard try isSettable(kAXSizeAttribute, on: window) else { throw WindowManagementError.windowCannotResize }
        let accessibilityFrame = WindowCoordinates.accessibilityRect(from: appKitFrame, primaryTop: primaryTop)
        var position = accessibilityFrame.origin
        var size = accessibilityFrame.size
        guard let positionValue = AXValueCreate(.cgPoint, &position),
              let sizeValue = AXValueCreate(.cgSize, &size) else {
            throw WindowManagementError.operationFailed
        }
        let enhanced = isOn(Self.enhancedUserInterface, of: application)
        if enhanced { _ = try set(Self.enhancedUserInterface, of: application, to: kCFBooleanFalse) }
        defer {
            // Without the check of `set`: the app gets its own setting back even when Ting was just replaced.
            if enhanced { _ = api.setAttribute(application, Self.enhancedUserInterface, kCFBooleanTrue) }
        }
        // Resize first so the window does not straddle two displays at its old size, move, then resize
        // again: macOS may have limited the size while the window was on the other display.
        var accepted = false
        var actualAX: CGRect?
        for _ in 0..<2 {
            // All three, whatever each one answers: Dia reports an error for a size it applies (#139).
            let results = [try set(kAXSizeAttribute, of: window, to: sizeValue),
                           try set(kAXPositionAttribute, of: window, to: positionValue),
                           try set(kAXSizeAttribute, of: window, to: sizeValue)]
            accepted = results.allSatisfy { $0 }
            // An app may keep a slightly different size (a terminal rounds to its cells): that is
            // not an error, only a missed frame is worth one more try. An app that does not even
            // tell its frame is not asked again: each unanswered call may take `messagingTimeout`.
            actualAX = try? frame(of: window)
            guard let actualAX, !Self.isClose(actualAX, to: accessibilityFrame) else { break }
        }
        try Self.requireResult(accepted: accepted, actual: actualAX, target: accessibilityFrame)

        // A minimum window size can make the final frame spill past the planned display edge.
        // Move the size the app actually accepted, without asking it to resize again. Restore
        // bypasses this correction so it requests the original saved frame exactly.
        if let layout, let actualAX {
            let actual = windowRect(WindowCoordinates.appKitRect(from: actualAX, primaryTop: primaryTop))
            let fitted = WindowGeometry.fittedOrigin(for: actual, requested: windowRect(appKitFrame),
                                                     visibleFrame: windowRect(layout.visibleFrame), gap: layout.gap)
            if fitted != actual {
                let fittedFrame = WindowCoordinates.accessibilityRect(from: cgRect(fitted), primaryTop: primaryTop)
                var fittedPosition = fittedFrame.origin
                guard let value = AXValueCreate(.cgPoint, &fittedPosition) else {
                    throw WindowManagementError.operationFailed
                }
                let moved = try set(kAXPositionAttribute, of: window, to: value)
                try Self.requireResult(accepted: moved, actual: try? frame(of: window), target: fittedFrame)
            }
        }
    }

    /// The frame outweighs an error of the calls that set it. A missed frame alone is no failure:
    /// the app took the values and chose its own size. `actual` is nil when it cannot be read.
    private static func requireResult(accepted: Bool, actual: CGRect?, target: CGRect) throws {
        if accepted { return }
        guard let actual, isClose(actual, to: target) else { throw WindowManagementError.operationFailed }
    }

    private static func isClose(_ lhs: CGRect, to rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) <= frameTolerance && abs(lhs.minY - rhs.minY) <= frameTolerance
            && abs(lhs.width - rhs.width) <= frameTolerance && abs(lhs.height - rhs.height) <= frameTolerance
    }

    /// Every change goes through here, so nothing is changed once Ting was replaced. False when the
    /// app answered with an error, which does not prove that it ignored the value.
    private func set(_ name: String, of element: AXUIElement, to value: CFTypeRef) throws -> Bool {
        try gate.require(WindowManagementError.restartRequired)
        let error = api.setAttribute(element, name, value)
        if error == .apiDisabled { throw WindowManagementError.accessDenied }
        return error == .success
    }

    /// False also for an attribute the element does not have.
    private func isSettable(_ name: String, on element: AXUIElement) throws -> Bool {
        let (error, settable) = api.isSettable(element, name)
        if let failure = WindowManagementError(error) { throw failure }
        return error == .success && settable
    }

    /// Nil when the element has no such value; a failed read throws.
    private func attribute(_ element: AXUIElement, _ name: String) throws -> CFTypeRef? {
        let (error, value) = api.copyAttribute(element, name)
        if let failure = WindowManagementError(error) { throw failure }
        return error == .success ? value : nil
    }

    /// An optional switch: off when it cannot be read.
    private func isOn(_ name: String, of element: AXUIElement) -> Bool {
        (try? attribute(element, name)) as? Bool == true
    }

    private func element(_ element: AXUIElement, _ name: String) throws -> AXUIElement? {
        guard let value = try attribute(element, name) else { return nil }
        guard CFGetTypeID(value) == AXUIElementGetTypeID() else { throw WindowManagementError.invalidResponse }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private func windowRect(_ rect: CGRect) -> WindowRect {
        WindowRect(originX: rect.minX, originY: rect.minY, width: rect.width, height: rect.height)
    }

    private func cgRect(_ rect: WindowRect) -> CGRect {
        CGRect(x: rect.originX, y: rect.originY, width: rect.width, height: rect.height)
    }
}
