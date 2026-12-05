// The leader menu window: a non-activating panel that takes keyboard focus at once,
// so keys typed after the leader never reach the front app.
import AppKit
import BobukUI
import SwiftUI
import TingCore
import BobukSystem

final class LeaderPanel: BobukPanel {
    /// Every keyDown goes here instead of the responder chain.
    var onKeyDown: ((NSEvent) -> Void)?
    /// Key releases, a second source for the leader release next to Carbon.
    var onKeyUp: ((NSEvent) -> Void)?
    /// ⌘,: open Settings.
    var onOpenSettings: (() -> Void)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 460, height: 640), kind: .launcher)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            onKeyDown?(event)
            return
        }
        if event.type == .keyUp { onKeyUp?(event) }
        super.sendEvent(event)
    }

    /// AppKit also offers plain keys and arrows here before `sendEvent`: they must reach
    /// `onKeyDown`, so only ⌘ shortcuts are handled here (⌘, opens Settings; BobukPanel
    /// swallows the rest, so ⌘Q does not quit Ting while the menu is up).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.modifierFlags.contains(.command) else { return false }
        if SettingsOpener.isShortcut(latin: KeyEquivalent.latin(of: event), flags: event.modifierFlags) {
            if !event.isARepeat { onOpenSettings?() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// What the leader menu shows. Updated by `LeaderController`.
@MainActor
@Observable
final class LeaderSession {
    var leader = ""
    var showPanelHeader = true
    var path: [String] = []
    var items: [Item] = []
    var selection = 0
    var selectedItem: Item? { items.indices.contains(selection) ? items[selection] : nil }
    var shakeToken = 0
    /// True only while the panel is actually visible on screen, so idle animations stop when hidden.
    var isVisible = false
    /// The loaded micro-apps, for the names and the "not working" mark of micro-app bindings.
    var microApps = MicroAppCatalog()
}

/// Drives the leader panel with `LeaderMachine`.
@MainActor
final class LeaderController: NSObject {
    let session = LeaderSession()
    /// Called after the panel closed for an action.
    var onRun: ((Item) -> Void)?
    /// A root double tap of the leader: the menu is closed, open launcha.
    var onDoubleTap: (() -> Void)?
    /// ⌘, in the menu.
    var onOpenSettings: (() -> Void)?
    /// The menu opened (true) or closed (false).
    var onVisibilityChange: ((Bool) -> Void)?

    private var machine = LeaderMachine(items: [])
    private var doubleTap = LeaderDoubleTap()
    private var leaderKeyCodes: [LauncherHotkey: UInt16] = [:]
    private var showDelay = Config().showDelay
    private var panel: LeaderPanel?
    private var reveal: DispatchWorkItem?
    private var spaceObserver: NSObjectProtocol?
    private let presentsWindow: Bool

    /// Tests exercise the controller without showing a window or taking keyboard focus.
    init(presentsWindow: Bool = true) {
        self.presentsWindow = presentsWindow
        super.init()
        // A Space change can leave the panel behind without a key-resign callback.
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    deinit {
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
    }

    var isOpen: Bool { machine.isOpen }

    func setMicroApps(_ catalog: MicroAppCatalog) {
        if session.microApps != catalog { session.microApps = catalog }
    }

    func configure(_ config: Config) {
        let selectedKey = session.selectedItem?.key
        machine.items = config.items
        AppIcons.prepare(config.items)
        if !machine.isOpen {
            session.path = []
            session.items = config.items
        }
        machine.unknownKey = config.unknownKey
        showDelay = config.showDelay
        session.leader = config.leaderDisplay
        doubleTap.isEnabled = config.launcha.doubleTap && !config.leaders.isEmpty
        doubleTap.window = config.launcha.doubleTapWindow
        leaderKeyCodes.removeAll()
        for source in [LauncherHotkey.leader, .alternateLeader] {
            if case .combo(let keyCode, _)? = source.configured(in: config) { leaderKeyCodes[source] = keyCode }
        }
        session.showPanelHeader = config.showPanelHeader
        if machine.isOpen {
            session.path = machine.path
            session.items = machine.currentItems
        }
        session.selection = session.items.firstIndex(where: { $0.key == selectedKey }) ?? 0
    }

    /// The leader hotkey went down. `time` is any monotonic clock in seconds.
    /// The first press acts at once; only the second press of a root double tap opens launcha.
    /// `accepted` runs before the press acts, and not at all for an ignored repeat.
    func leaderPressed(at time: TimeInterval = ProcessInfo.processInfo.systemUptime, source: LauncherHotkey = .leader, accepted: () -> Void = {}) {
        let previousPress = doubleTap.lastPressAt
        let press = doubleTap.press(at: time, machine: machine, source: source)
        guard press != .ignored else {
            TingLog.hotkeys.notice("leader \(String(describing: source), privacy: .public) ignored: held \(self.doubleTap.isHeld, privacy: .public), previous press \(previousPress ?? -1, format: .fixed(precision: 3), privacy: .public)")
            return
        }
        accepted()
        switch press {
        case .ignored:
            return
        case .double:
            TingLog.hotkeys.notice("leader \(String(describing: source), privacy: .public): double tap, opening launcha")
            machine.reset()
            hide()
            onDoubleTap?()
        case .single:
            let effect = machine.handle(.leader)
            if effect != .open {
                TingLog.hotkeys.notice("leader \(String(describing: source), privacy: .public): menu \(String(describing: effect), privacy: .public)")
            }
            apply(effect)
        }
    }

    /// The leader hotkey went up (from Carbon, or the panel saw the key up).
    func leaderReleased(_ source: LauncherHotkey = .leader) {
        doubleTap.release(source)
    }

    func close() {
        machine.reset()
        doubleTap.reset()
        hide()
    }

    /// After sleep, an unlock or a change of screens: close the menu, forget held keys whose
    /// releases may be lost, take keys again and drop the panel. The next press makes a new one,
    /// placed for the screens and Spaces as they are now.
    func recover() {
        machine.reset()
        doubleTap.forgetKeys()
        keysSuspended = false
        hide()
        guard let panel else { return }
        // Ordered out and released, not `close()`d: a closed NSPanel may be released twice.
        panel.onDismiss = nil
        panel.orderOut(nil)
        self.panel = nil
    }

    // MARK: Events

    /// Set while a menu tracks over the panel: no keys, and losing key status keeps it open.
    private(set) var keysSuspended = false

    func suspendKeys() {
        keysSuspended = true
        panel?.suspendDismissal()
    }

    /// The menu is gone: take keys again, or close if another window took focus meanwhile.
    func resumeKeys() {
        keysSuspended = false
        panel?.resumeDismissal()
    }

    func handleKeyDown(_ event: NSEvent) {
        guard machine.isOpen, !keysSuspended else { return }
        let plain = event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        if plain, event.keyCode == VirtualKey.down || event.keyCode == VirtualKey.up {
            doubleTap.sequenceInput()
            let delta = event.keyCode == VirtualKey.down ? 1 : -1
            session.selection = min(max(session.selection + delta, 0), max(0, session.items.count - 1))
            reveal?.perform()
            return
        }
        guard !event.isARepeat else { return }
        // Any key in between: the next leader press is not a double tap.
        doubleTap.sequenceInput()
        if plain {
            switch event.keyCode {
            case VirtualKey.left:
                apply(machine.handle(.back))
                return
            case VirtualKey.right:
                if let item = session.selectedItem, item.isGroup { select(item.key) }
                return
            case VirtualKey.returnKey, VirtualKey.keypadEnter:
                if !session.items.contains(where: { $0.key == "return" }) {
                    if let item = session.selectedItem { select(item.key) }
                    return
                }
            default: break
            }
        }
        // Modified arrows are not sequence keys and must not close or shake the menu.
        if [VirtualKey.left, VirtualKey.right, VirtualKey.down, VirtualKey.up].contains(event.keyCode) { return }
        switch event.keyCode {
        case VirtualKey.escape:
            apply(machine.handle(.escape))
        case VirtualKey.delete, VirtualKey.forwardDelete:
            apply(machine.handle(.back))
        default:
            let flags = event.modifierFlags
            if flags.contains(.command) || flags.contains(.control) { return }
            guard let name = SequenceKey.name(keyCode: event.keyCode, latin: KeyTranslator.latin(event.keyCode)) else {
                // Not a bindable key: same reaction as an unknown binding.
                if machine.unknownKey == .close { close() } else { shake() }
                return
            }
            apply(machine.handle(.key(name)))
        }
    }

    /// A key that only extended key capture reads (Stop, Again…), pressed while the menu is open.
    func handleExtendedKey(_ event: ExtendedKeyEvent) {
        guard machine.isOpen, !keysSuspended, event.pressed,
              !event.modifiers.contains(.command), !event.modifiers.contains(.control),
              let name = SequenceKey.name(keyCode: event.keyCode, latin: nil) else { return }
        doubleTap.sequenceInput()
        apply(machine.handle(.key(name)))
    }

    func select(_ key: String) {
        guard machine.isOpen else { return }
        doubleTap.sequenceInput()
        apply(machine.handle(.key(key)))
    }

    private func apply(_ effect: LeaderEffect) {
        switch effect {
        case .none:
            break
        case .open:
            present()
        case .show(let path):
            let returningKey = session.path.count > path.count ? session.path.last : nil
            session.path = path
            session.items = machine.currentItems
            session.selection = session.items.firstIndex(where: { $0.key == returningKey }) ?? 0
            resizePanel()
        case .run(let item):
            onRun?(item)
            hide()
        case .reject(_, let closed):
            if closed { doubleTap.reset(); hide() } else { shake() }
        case .close:
            doubleTap.reset()
            hide()
        }
    }

    private func shake() {
        reveal?.perform()
        session.shakeToken += 1
    }

    // MARK: Panel

    private func present() {
        if session.path != machine.path { session.path = machine.path }
        if session.items != machine.currentItems { session.items = machine.currentItems }
        session.selection = 0
        onVisibilityChange?(true)
        guard presentsWindow else { return }
        let panel = panelForPresentation()
        resizePanel()
        // Key at once, visible only after the delay: fast typing never shows the menu.
        let showNow = showDelay <= 0
        panel.alphaValue = showNow ? 1 : 0
        session.isVisible = showNow
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        TingLog.windows.notice("leader menu shown on \(TingLog.describe(panel.screen), privacy: .public), key \(panel.isKeyWindow, privacy: .public), on active space \(panel.isOnActiveSpace, privacy: .public)")
        reveal?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.panel?.alphaValue = 1
                self?.session.isVisible = true
            }
        }
        reveal = work
        if !showNow { DispatchQueue.main.asyncAfter(deadline: .now() + showDelay, execute: work) }
    }

    private func panelForPresentation() -> LeaderPanel {
        guard let panel else { return makePanel() }
        // For an ordered-out window this tells us whether ordering it front would put it
        // on the active Space. A cached panel can still belong to a previous full-screen Space.
        guard !panel.isOnActiveSpace else { return panel }
        // Closing the old panel must not dismiss the new leader session on a key-resign callback.
        panel.dismissesOnResignKey = false
        panel.close()
        return makePanel()
    }

    private func resizePanel() {
        fitPanel()
        // SwiftUI may lay out the new rows only after this key press: a menu that kept the height
        // of a short group drew the root clipped inside it (#76). Check again once it has.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.fitPanel(correcting: true) }
        }
    }

    /// Sizes the panel to its content, centered on the screen with the pointer; a menu as tall
    /// as the screen fills it. `correcting`: only when the height is off, and logged.
    private func fitPanel(correcting: Bool = false) {
        guard let panel, !correcting || machine.isOpen else { return }
        panel.contentView?.layoutSubtreeIfNeeded()
        guard let visible = Screens.underPointer?.visibleFrame else { return }
        let fitting = panel.contentView?.fittingSize ?? NSSize(width: 340, height: 640)
        let size = NSSize(width: 340, height: min(max(100, fitting.height), visible.height))
        if correcting {
            guard abs(panel.frame.height - size.height) > 0.5 else { return }
            TingLog.windows.notice("leader menu height corrected from \(panel.frame.height, privacy: .public) to \(size.height, privacy: .public)")
        }
        panel.place(size: size, anchor: .center(), margin: 0)
        panel.invalidateShadow()
    }

    private func hide() {
        reveal?.cancel()
        reveal = nil
        session.isVisible = false
        if panel?.isVisible == true { TingLog.windows.notice("leader menu hidden") }
        panel?.orderOut(nil)
        onVisibilityChange?(false)
    }

    private func makePanel() -> LeaderPanel {
        let panel = LeaderPanel()
        panel.bindTheme(.ting)
        // Focus loss closes the open menu; Esc and other keys arrive through `onKeyDown`.
        panel.onDismiss = { [weak self] _ in
            guard let self, self.machine.isOpen else { return }
            self.close()
        }
        panel.onKeyDown = { [weak self] event in self?.handleKeyDown(event) }
        panel.onOpenSettings = { [weak self] in self?.onOpenSettings?() }
        panel.onKeyUp = { [weak self] event in
            guard let self else { return }
            for (source, code) in self.leaderKeyCodes where code == event.keyCode { self.leaderReleased(source) }
        }
        let view = LeaderMenuView(session: session,
                                  onSelect: { [weak self] key in self?.select(key) },
                                  onDismiss: { [weak self] in self?.close() },
                                  onOpenSettings: { [weak self] in self?.onOpenSettings?() })
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = [.intrinsicContentSize]
        panel.contentView = hosting
        self.panel = panel
        return panel
    }
}
