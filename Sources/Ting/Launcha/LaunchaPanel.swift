// The launcha window: a non-activating panel with a real text input. Unlike the selecta
// panel it never routes keys to the sequence handler, so typing, paste and input methods work.
import AppKit
import BobukUI
import SwiftUI
import TingCore
import BobukSystem

extension Notification.Name {
    static let launchaEditShortcut = Notification.Name("io.bobuk.ting.launcha.editShortcut")
    static let launchaRemoveShortcut = Notification.Name("io.bobuk.ting.launcha.removeShortcut")
}

/// A `BobukPanel`: it closes on focus loss, Esc and ⌘W, sends ⌘C/⌘V/⌘X/⌘A/⌘Z to the field by
/// the Latin layout and swallows other ⌘ shortcuts (⌘Q). launcha adds ⌘K, ⇧⌘K, ⌘↩ and ⌘↓.
final class LaunchaPanel: BobukPanel {
    /// ⌘+ / ⌘− (1 or -1) and ⌘0 (0): the panel text scale.
    var onTextZoom: ((Int) -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // The inline recorder takes ⌘+ as a shortcut (`handleCommand`), not as a text size.
        if onRecordShortcut?(event) == true { return true }
        if let steps = PanelTextScale.zoomSteps(event), let onTextZoom { onTextZoom(steps); return true }
        return super.performKeyEquivalent(with: event)
    }

    /// ⌘↩: show the selected result in Finder.
    var onReveal: (() -> Void)?
    /// List navigation must keep working when Tab moves focus away from the search field.
    var onMove: ((Int) -> Void)?
    /// ⌘↓: select the first file below the apps.
    var onJumpToFiles: (() -> Void)?
    var onEditShortcut: (() -> Void)?
    /// ⌘,: open Settings.
    var onOpenSettings: (() -> Void)?
    /// ⌘K: the actions menu.
    var onShowActions: (() -> Void)?
    /// A layout pass of the window is over and nothing is drawn yet: the window may change its size.
    var onLaidOut: (() -> Void)?
    /// Returns true only while the inline recorder owns the panel's key events.
    var onRecordShortcut: ((NSEvent) -> Bool)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 520, height: 600), kind: .launcher)
        onCommandKey = { [unowned self] event, command in self.handleCommand(event, command) }
    }

    /// AppKit's display cycle lays the window out here, before it draws.
    override func layoutIfNeeded() {
        super.layoutIfNeeded()
        onLaidOut?()
    }

    static func navigationDelta(keyCode: UInt16, flags: NSEvent.ModifierFlags, composing: Bool) -> Int? {
        guard !composing, flags.intersection([.command, .shift, .option, .control]).isEmpty else { return nil }
        switch keyCode {
        case VirtualKey.up: return -1
        case VirtualKey.down: return 1
        case VirtualKey.pageUp: return -8
        case VirtualKey.pageDown: return 8
        default: return nil
        }
    }

    /// ⌘↓ jumps to the first file. In the one-line search field it would only move the caret to the end.
    static func isJumpToFiles(keyCode: UInt16, flags: NSEvent.ModifierFlags, composing: Bool) -> Bool {
        !composing && keyCode == VirtualKey.down && flags.intersection([.command, .shift, .option, .control]) == [.command]
    }

    override func sendEvent(_ event: NSEvent) {
        if (event.type == .keyDown || event.type == .flagsChanged), onRecordShortcut?(event) == true { return }
        if event.type == .keyDown, let onJumpToFiles,
           Self.isJumpToFiles(keyCode: event.keyCode, flags: event.modifierFlags,
                              composing: KeyEquivalent.isComposing(in: self)) {
            onJumpToFiles()
            return
        }
        if event.type == .keyDown, let onMove,
           let delta = Self.navigationDelta(keyCode: event.keyCode, flags: event.modifierFlags,
                                           composing: KeyEquivalent.isComposing(in: self)) {
            onMove(delta)
            return
        }
        super.sendEvent(event)
    }

    /// launcha's own ⌘ shortcuts, on top of BobukPanel's edit routing.
    enum Command: Equatable {
        /// ⇧⌘K: record a shortcut for the selected app, micro-app or panel.
        case editShortcut
        /// ⌘↩: show the selected result in Finder.
        case reveal
        /// ⌘,: open Settings.
        case settings
        /// ⌘K: the actions menu.
        case actions
    }

    /// The launcha shortcut of a ⌘ key, matched by the Latin layout; nil leaves the key to
    /// BobukPanel (text commands, ⌘W, swallowing the rest).
    static func command(_ command: EditCommand, latin: String?, flags: NSEvent.ModifierFlags) -> Command? {
        if latin == "k", flags.intersection([.command, .shift, .option, .control]) == [.command, .shift] { return .editShortcut }
        if latin == "k", flags.intersection([.command, .shift, .option, .control]) == [.command] { return .actions }
        if SettingsOpener.isShortcut(latin: latin, flags: flags) { return .settings }
        return command == .commandReturn ? .reveal : nil
    }

    private func handleCommand(_ event: NSEvent, _ command: EditCommand) -> Bool {
        // The inline recorder takes every key first, including ⌘Q.
        if onRecordShortcut?(event) == true { return true }
        guard let shortcut = Self.command(command, latin: KeyEquivalent.latin(of: event), flags: event.modifierFlags) else {
            return false
        }
        // While an input method composes, the key is swallowed and does nothing.
        guard !KeyEquivalent.isComposing(in: self) else { return true }
        switch shortcut {
        case .editShortcut: onEditShortcut?()
        case .reveal: onReveal?()
        case .settings:
            if !event.isARepeat { onOpenSettings?() }
        case .actions:
            if !event.isARepeat { onShowActions?() }
        }
        return true
    }
}

/// Presentation settings of the launcha panel, from the config.
@MainActor
@Observable
final class LaunchaChrome {
    var showHeader = true
    /// Tooltip and spoken label of the double tuning fork: the real keys that open launcha.
    var tokenDescription = "Open launcha"
    var leader = ""
    var maxListHeight: CGFloat = 360
    /// The tallest card the window can hold; unlimited until the panel is placed.
    var maxCardHeight: CGFloat = .infinity
    /// Bumped on every open to move focus into the search field.
    var focusToken = 0
    /// Configured global shortcuts of apps, micro-apps and Ting's panels.
    var hotkeys: [LaunchaShortcutTarget: Hotkey] = [:]
    var appShortcutProblems: [String: String] = [:]
    var shortcutEditor: LaunchaShortcutEditor?
    @ObservationIgnored let icons = LaunchaIconCache()
}

/// Shows and hides the launcha panel for `LaunchaModel`.
@MainActor
final class LaunchaController: NSObject {
    /// The card's width at the standard text size; `textScale` widens it.
    static let cardWidth: CGFloat = 460
    /// The window's margins around the card: a little above it, room for its shadow at the sides and below.
    static let cardTop: CGFloat = 8
    static let cardMargin: CGFloat = 30
    let model: LaunchaModel
    let chrome = LaunchaChrome()
    private var panel: LaunchaPanel?
    /// The card's last height, and the tallest window its screen allows.
    private(set) var cardHeight: CGFloat?
    private(set) var maxPanelHeight: CGFloat = 640
    /// The resize that follows the card's last reported heights; none after closing.
    private(set) var pendingFit: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []
    private var hasShortcutObservers = false
    private var config = Config()
    var onBeginShortcutRecording: ((HotkeyRecordingOwner) -> Void)?
    var onEndShortcutRecording: ((HotkeyRecordingOwner) -> Void)?
    var onSaveShortcut: ((LaunchaRow, Hotkey?) throws -> Void)?
    /// ⌘, in the panel.
    var onOpenSettings: (() -> Void)?
    /// The gear or ⌘K: the actions menu over the panel.
    var onShowActions: (() -> Void)?
    /// The panel opened (true) or closed (false).
    var onVisibilityChange: ((Bool) -> Void)?

    var isOpen: Bool { model.isOpen }

    /// The window the actions menu opens over.
    var actionsWindow: NSWindow? { panel }

    /// The actions of the panel and its selected row; each runs what its key does.
    func panelActions() -> [PanelMenuAction] {
        LaunchaView.actions(model: model, onActivate: { [weak self] reveal in self?.activate(reveal: reveal) },
                            onEditShortcut: { [weak self] row in self?.editShortcut(for: row) },
                            onDismiss: { [weak self] in self?.close() })
    }

    /// Tests exercise the controller without showing a window or taking keyboard focus.
    private let presentsWindow: Bool

    init(model: LaunchaModel, presentsWindow: Bool = true) {
        self.model = model
        self.presentsWindow = presentsWindow
        super.init()
        model.onRequestClose = { [weak self] in self?.hidePanel() }
        // A Space change leaves the panel behind on the old Space: close it.
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            })
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.recover() }
            })
    }

    func configure(_ config: Config) {
        self.config = config
        chrome.hotkeys = LaunchaShortcuts.all(in: config)
        chrome.showHeader = config.showPanelHeader
        chrome.leader = config.leaderDisplay
        chrome.tokenDescription = Self.tokenDescription(config)
        model.calculator = config.launcha.calculator
        model.converter = config.launcha.converter
        model.systemSettings = config.launcha.systemSettings
        model.windowsEnabled = config.launcha.windows
        model.shortcutsEnabled = config.launcha.shortcuts
        model.quicklinks = config.quicklinks
        model.runningApps = config.launcha.runningApps
        model.keepSearchFor = .seconds(config.launcha.keepSearchFor)
        model.appSwitching = config.launcha.appSwitching
        model.fileLayoutSwap = config.launcha.fileLayoutSwap
        model.fileIgnore = LaunchaFileIgnore(patterns: config.launcha.ignore,
                                             respectGitignore: config.launcha.respectGitignore)
    }

    /// The real keys that open launcha, e.g. "Open launcha: ⌥Space pressed twice, or ⌘K".
    static func tokenDescription(_ config: Config) -> String {
        var ways: [String] = []
        let keys = HotkeyAssignments(config).launchers
        if config.launcha.doubleTap {
            for slot in [LauncherHotkey.leader, .alternateLeader] {
                if let key = keys[slot] { ways.append("\(key.display) pressed twice") }
            }
        }
        if let hotkey = keys[.launcha] { ways.append(hotkey.display) }
        return ways.isEmpty ? "Open launcha" : "Open launcha: " + ways.joined(separator: ", or ")
    }

    func toggle() {
        if isOpen { close(keepSearch: true) } else { open() }
    }

    func open() {
        guard !isOpen else { return }
        onVisibilityChange?(true)
        guard presentsWindow else {
            model.open()
            return
        }
        let panel = BobukPanel.onActiveSpace(self.panel, name: "launcha") ?? makePanel()
        place(panel, in: Screens.underPointer?.visibleFrame)
        model.open()
        // Shown at the size of its first content.
        panel.layoutIfNeeded()
        chrome.focusToken += 1
        panel.alphaValue = 1
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        TingLog.windows.notice("launcha shown on \(TingLog.describe(panel.screen), privacy: .public), key \(panel.isKeyWindow, privacy: .public), on active space \(panel.isOnActiveSpace, privacy: .public)")
    }

    /// Hides launcha and forgets the search. A focus loss, launcha's hotkey, the leader and a switch
    /// to another Ting panel pass `keepSearch: true`: the search stays for `launcha.keepSearchFor`.
    func close(keepSearch: Bool = false) {
        chrome.shortcutEditor?.cancel()
        // The model first: hiding resigns key, and that focus loss must find launcha already closed.
        model.close(keepSearch: keepSearch)
        hidePanel()
    }

    /// After sleep, an unlock or a change of screens. The panel is kept: `open()` places it on the
    /// screen under the pointer, and replaces it when it belongs to another Space. A search kept
    /// before (a lock takes the focus first) is forgotten too.
    func recover() {
        if isOpen { close() }
        model.forgetSearch()
    }

    private func hidePanel() {
        cancelFit()
        if panel?.isVisible == true { TingLog.windows.notice("launcha hidden") }
        panel?.orderOut(nil)
        onVisibilityChange?(false)
    }

    func editShortcut(for row: LaunchaRow? = nil) {
        guard isOpen, let row = row ?? model.selectedRow, let target = row.shortcutTarget else { return }
        chrome.shortcutEditor?.cancel()
        let editor = LaunchaShortcutEditor(row: row, original: chrome.hotkeys[target])
        editor.validate = { [weak self] hotkey in
            guard let self else { return "The launcher closed." }
            return LaunchaShortcuts.problem(for: hotkey, target: target, in: self.config)
        }
        editor.persist = { [weak self] hotkey in
            guard let self, let save = self.onSaveShortcut else {
                throw NSError(domain: "io.bobuk.ting.shortcuts", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Cannot save this shortcut."])
            }
            try save(row, hotkey)
        }
        editor.replacing = { [weak self] hotkey in
            guard let self else { return nil }
            return LaunchaShortcuts.replaced(by: hotkey, target: target, in: self.config)
        }
        editor.onFinish = { [weak self, weak editor] in
            guard let self, let editor else { return }
            self.chrome.shortcutEditor = nil
            self.onEndShortcutRecording?(editor)
            self.chrome.focusToken += 1
        }
        chrome.shortcutEditor = editor
        onBeginShortcutRecording?(editor)
    }

    /// The row menu's Edit and Remove Shortcut, once: a replaced panel must not add them again.
    private func addShortcutObservers() {
        guard !hasShortcutObservers else { return }
        hasShortcutObservers = true
        observers.append(NotificationCenter.default.addObserver(
            forName: .launchaEditShortcut, object: nil, queue: .main) { [weak self] notification in
                MainActor.assumeIsolated {
                    guard let self, let id = notification.object as? String,
                          let row = self.model.rows.first(where: { $0.id == id }) else { return }
                    self.editShortcut(for: row)
                }
            })
        observers.append(NotificationCenter.default.addObserver(
            forName: .launchaRemoveShortcut, object: nil, queue: .main) { [weak self] notification in
                MainActor.assumeIsolated {
                    guard let self, let id = notification.object as? String,
                          let row = self.model.rows.first(where: { $0.id == id }) else { return }
                    do { try self.onSaveShortcut?(row, nil) }
                    catch { self.chrome.appShortcutProblems[id] = error.localizedDescription }
                }
            })
    }

    /// Size and place the panel for the panel text scale: on open, on the screen under the pointer,
    /// and again on its own screen after ⌘+ / ⌘− / ⌘0. Tests give a screen area.
    func place(_ panel: LaunchaPanel, in visible: NSRect?) {
        guard let visible else { return }
        // Card near the upper third, so it does not jump while the list grows.
        let top = PanelPlacement.top(in: visible, anchor: .upper())
        let scale = PanelTextScale.ting.value
        let limit = max(240, min(640 * scale, top - visible.minY - 20))
        // Whole points: AppKit rounds a window's frame, and a fraction would move its top on a resize.
        maxPanelHeight = limit.rounded(.down)
        let width = min(Self.cardWidth * scale + 2 * Self.cardMargin, visible.width)
        let height = fittedHeight
        panel.setFrame(NSRect(x: visible.midX - width / 2, y: top.rounded() - height, width: width, height: height), display: false)
        // Header, input, footer and notices take about 200 points.
        chrome.maxListHeight = max(120, min(420 * scale, limit - 220 * scale))
        chrome.maxCardHeight = maxPanelHeight - Self.cardTop - Self.cardMargin
    }

    /// The window hugs the card, so a window screenshot and the actions menu's anchor (its lower
    /// edge) follow the card, not an empty area below it.
    private var fittedHeight: CGFloat {
        guard let cardHeight else { return maxPanelHeight }
        return min(maxPanelHeight, (cardHeight + Self.cardTop + Self.cardMargin).rounded(.up))
    }

    /// The card has a new height. SwiftUI reports it inside the window's layout pass, where a resize
    /// would lay the window out again: the window follows after the pass, once for all heights
    /// reported until then: before AppKit draws it (`LaunchaPanel.onLaidOut`), or on the next turn of
    /// the main queue when only the content was laid out.
    private func cardHeightChanged(_ height: CGFloat) {
        cardHeight = height
        // Closed, the height only waits for the next `place`.
        guard isOpen, pendingFit == nil else { return }
        let fit = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.pendingFit = nil
                self?.fitPanel()
            }
        }
        pendingFit = fit
        DispatchQueue.main.async(execute: fit)
    }

    /// The window takes the card's last height, its top kept in place.
    private func fitPanel() {
        guard isOpen, let panel else { return }
        let frame = PanelPlacement.resize(panel.frame, toHeight: fittedHeight)
        guard abs(frame.height - panel.frame.height) > 0.5 else { return }
        panel.setFrame(frame, display: panel.isVisible)
    }

    /// A layout pass of the window is over: the card's new height and the window's reach the screen in
    /// one frame. A turn later a grown card would show for a moment with its footer cut off.
    private func fitAfterLayout() {
        guard pendingFit != nil else { return }
        cancelFit()
        fitPanel()
    }

    private func cancelFit() {
        pendingFit?.cancel()
        pendingFit = nil
    }

    /// Builds the panel without showing it; tests drive its keys.
    func makePanel() -> LaunchaPanel {
        let panel = LaunchaPanel()
        panel.bindTheme(.ting)
        panel.onTextZoom = { [weak self, weak panel] steps in
            PanelTextScale.ting.zoom(steps)
            if let self, let panel { self.place(panel, in: panel.screen?.visibleFrame) }
        }
        // Focus loss, Esc and ⌘W close the open launcher (not while a menu tracks over it).
        panel.onDismiss = { [weak self] reason in
            guard let self, self.isOpen else { return }
            self.close(keepSearch: reason == .resignedKey)
        }
        panel.onReveal = { [weak self] in self?.activate(reveal: true) }
        panel.onMove = { [weak self] delta in self?.model.moveSelection(by: delta) }
        panel.onJumpToFiles = { [weak self] in self?.model.selectFirstFile() }
        panel.onEditShortcut = { [weak self] in self?.editShortcut() }
        panel.onOpenSettings = { [weak self] in self?.onOpenSettings?() }
        panel.onShowActions = { [weak self] in self?.onShowActions?() }
        panel.onLaidOut = { [weak self, weak panel] in
            guard let self, let panel, self.panel === panel else { return }
            self.fitAfterLayout()
        }
        addShortcutObservers()
        panel.onRecordShortcut = { [weak self] event in
            guard let editor = self?.chrome.shortcutEditor else { return false }
            return editor.handlePanelEvent(event)
        }
        let view = LaunchaView(model: model, chrome: chrome,
                               onActivate: { [weak self] reveal in self?.activate(reveal: reveal) },
                               onDismiss: { [weak self] in self?.close() },
                               onEditShortcut: { [weak self] row in self?.editShortcut(for: row) },
                               onShowActions: { [weak self] in self?.onShowActions?() },
                               onCardHeight: { [weak self, weak panel] height in
                                   // A replaced panel (another Space) no longer sizes the window.
                                   guard let self, let panel, self.panel === panel else { return }
                                   self.cardHeightChanged(height)
                               })
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = []
        panel.contentView = hosting
        self.panel = panel
        return panel
    }

    private func activate(reveal: Bool) {
        guard isOpen, chrome.shortcutEditor == nil else { return }
        Task { await model.activateSelection(reveal: reveal) }
    }

    /// While a menu tracks over the panel, losing key status keeps it open.
    func suspendKeys() { panel?.suspendDismissal() }

    /// The menu is gone: take keys again, or close if another window took focus meanwhile.
    func resumeKeys() { panel?.resumeDismissal() }
}
