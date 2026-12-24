// Scratchpad's one window. Its hotkey shows and hides it; Esc, ⌘W and the close button hide it too.
// Hiding saves the text and gives the keyboard back to the app that had it.
import AppKit
import BobukSystem
import BobukUI
import TingCore

/// ⌘+ and ⌘− change the text size, ⌘0 resets it, ⌘F finds, ⌘, opens the settings page. Matched by
/// the Latin layout, so they also work with Russian or Ukrainian input.
final class ScratchpadWindow: ChromeWindow {
    enum Command { case larger, smaller, standardSize, find, findNext, findPrevious, settings }
    var onCommand: ((Command) -> Void)?

    static func command(latin: String?, flags: NSEvent.ModifierFlags) -> Command? {
        let flags = flags.intersection([.command, .shift, .option, .control])
        switch (latin, flags) {
        case ("=", .command), ("=", [.command, .shift]), ("+", .command), ("+", [.command, .shift]): return .larger
        case ("-", .command): return .smaller
        case ("0", .command): return .standardSize
        case ("f", .command): return .find
        case ("g", .command): return .findNext
        case ("g", [.command, .shift]): return .findPrevious
        case (",", .command): return .settings
        default: return nil
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown,
           let command = Self.command(latin: KeyEquivalent.latin(of: event), flags: event.modifierFlags) {
            onCommand?(command)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class ScratchpadController: NSObject, NSWindowDelegate {
    static let frameName = "TingScratchpad"

    let file: ScratchpadFile
    /// The window is on screen (or would be, without `presentsWindow`).
    private(set) var isOpen = false
    private(set) var window: ScratchpadWindow?
    private(set) var page: ScratchpadView?
    private(set) var settings = ScratchpadSettings()

    private let theme: ThemeStore
    /// False: the window is built but never shown (tests).
    private let presentsWindow: Bool
    private let openSettings: () -> Void
    private let onFontSize: (Double) -> Void
    /// The app in front before Ting: it gets the keyboard back when the window closes.
    private var previousApp: NSRunningApplication?
    private var appAfterFullScreen: NSRunningApplication?
    /// The window closed with text the file did not take.
    var onSaveFailed: ((String) -> Void)?
    nonisolated(unsafe) private var themeObserver: NSObjectProtocol?
    nonisolated(unsafe) private var activationObserver: NSObjectProtocol?

    init(url: URL, theme: ThemeStore, presentsWindow: Bool = true, openSettings: @escaping () -> Void = {},
         onFontSize: @escaping (Double) -> Void = { _ in }) {
        file = ScratchpadFile(url: url)
        self.theme = theme
        self.presentsWindow = presentsWindow
        self.openSettings = openSettings
        self.onFontSize = onFontSize
        super.init()
        file.onExternalChange = { [weak self] text in self?.page?.setText(text) }
        file.onProblem = { [weak self] _ in self?.showProblem() }
        themeObserver = NotificationCenter.default.addObserver(
            forName: ThemeStore.didChangeNotification, object: theme, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyStyle() }
        }
    }

    deinit {
        if let themeObserver { NotificationCenter.default.removeObserver(themeObserver) }
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
    }

    func configure(_ settings: ScratchpadSettings) {
        guard settings != self.settings else { return }
        self.settings = settings
        applyStyle()
    }

    // MARK: Showing

    func open() {
        if !isOpen { trackPreviousApp() }
        isOpen = true
        file.start()
        let window = ensureWindow()
        showProblem()
        guard presentsWindow else { return }
        AppActivation.activate()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        if let text = page?.textView {
            window.makeFirstResponder(text)
            text.scrollRangeToVisible(text.selectedRange())
        }
    }

    func close() { window?.performClose(nil) }

    /// The hotkey: hides the window that has the keyboard, else brings it to the front.
    func toggle() {
        if isOpen, !presentsWindow || window?.isKeyWindow == true { close() } else { open() }
    }

    /// Closing hides the window: the caret, the scroll position and undo are there the next time.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard isOpen else { return false }
        // Text that could not be saved stays in the window and is tried again on the next open or quit.
        file.stop()
        if file.hasUnsavedText, let problem = file.problem { onSaveFailed?("Scratchpad: \(problem)") }
        isOpen = false
        let app = previousApp
        stopTrackingPreviousApp()
        guard presentsWindow else { return false }
        // A full-screen window leaves its Space first; ordering it out there would leave the Space empty.
        if sender.styleMask.contains(.fullScreen) {
            appAfterFullScreen = app
            sender.toggleFullScreen(nil)
        } else {
            hide(sender, returningTo: app)
        }
        return false
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        let app = appAfterFullScreen
        appAfterFullScreen = nil
        // Opened again during the animation: it stays.
        if !isOpen, let window { hide(window, returningTo: app) }
    }

    private func hide(_ sender: NSWindow, returningTo app: NSRunningApplication?) {
        let wasActive = NSApp.isActive
        sender.orderOut(nil)
        let hasOtherWindow = NSApp.windows.contains { $0 !== sender && $0.isVisible && $0.canBecomeMain }
        if wasActive, !hasOtherWindow, let app, !app.isTerminated {
            NSApp.yieldActivation(to: app)
            app.activate(from: .current, options: [])
        }
    }

    func windowDidResignKey(_ notification: Notification) { file.flush() }

    private func trackPreviousApp() {
        guard presentsWindow else { return }
        let own = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != own { previousApp = front }
        guard activationObserver == nil else { return }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != own else { return }
            MainActor.assumeIsolated { self?.previousApp = app }
        }
    }

    private func stopTrackingPreviousApp() {
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
        previousApp = nil
    }

    // MARK: Window

    private func ensureWindow() -> ScratchpadWindow {
        if let window { return window }
        let size = ScratchpadLayout.defaultSize
        let window = ScratchpadWindow(contentRect: NSRect(origin: .zero, size: ChromeMetrics.windowSize(forBody: size)))
        window.title = "Scratchpad"
        window.contentMinSize = ChromeMetrics.windowSize(forBody: ScratchpadLayout.minimumSize)
        // The hotkey brings the note to the Space in use, not the person to the note's Space.
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.delegate = self
        window.onCommand = { [weak self] in self?.run($0) }
        let page = ScratchpadView()
        page.onEdit = { [weak self] in self?.file.edit($0) }
        window.setContent(page)
        self.window = window
        self.page = page
        applyStyle()
        page.setText(file.text, caretAtEnd: true)
        guard presentsWindow else { return window }
        if !window.setFrameUsingName(Self.frameName) {
            window.center()
        } else if let screen = window.screen ?? NSScreen.main {
            // The saved frame may come from a larger or a disconnected screen.
            let visible = screen.visibleFrame
            var frame = window.frame
            frame.size = NSSize(width: min(frame.width, visible.width), height: min(frame.height, visible.height))
            frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
            frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
            window.setFrame(frame, display: false)
        }
        window.setFrameAutosaveName(Self.frameName)
        return window
    }

    private func applyStyle() {
        guard let window, let page else { return }
        let palette = ScratchpadPalette(scheme: settings.scheme, theme: theme)
        window.appearance = palette.tokens.chromeAppearance
        // No line under the strip: the page starts at the top of the window.
        window.setChromeStyle(palette.tokens.chromeStyle(separator: palette.background))
        page.apply(settings, palette: palette)
    }

    private func showProblem() { page?.show(problem: file.problem, editable: file.isLoaded) }

    func run(_ command: ScratchpadWindow.Command) {
        switch command {
        case .larger: onFontSize(ScratchpadSettings.steppedSize(settings.fontSize, up: true))
        case .smaller: onFontSize(ScratchpadSettings.steppedSize(settings.fontSize, up: false))
        case .standardSize: onFontSize(ScratchpadSettings.defaultFontSize)
        case .find: find(.showFindInterface)
        case .findNext: find(.nextMatch)
        case .findPrevious: find(.previousMatch)
        case .settings: openSettings()
        }
    }

    private func find(_ action: NSTextFinder.Action) {
        let sender = NSMenuItem()
        sender.tag = action.rawValue
        page?.textView.performTextFinderAction(sender)
    }
}
