// The menu-bar item: a template Ting mark, dimmed when the leader is off, and the status menu.
import AppKit
import Observation
import TingCore
import BobukUpdates
import BobukSystem

@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    /// Owned by AppDelegate; launcher buttons do not extend its lifetime.
    static weak var current: StatusItemController?
    private let model: AppModel
    /// nil in tests: a status item needs a window server.
    private let statusItem: NSStatusItem?
    /// Opens Settings / Welcome; provided by the app delegate.
    private let openSettings: () -> Void
    private let openWelcome: () -> Void

    init(model: AppModel, makesStatusItem: Bool = true,
         openSettings: @escaping () -> Void, openWelcome: @escaping () -> Void) {
        self.model = model
        self.openSettings = openSettings
        self.openWelcome = openWelcome
        statusItem = makesStatusItem ? NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength) : nil
        super.init()
        Self.current = self
        model.statusMenu = self
        statusItem?.button?.image = StatusIcon.image
        statusItem?.button?.setAccessibilityLabel("Ting")
        let menu = NSMenu()
        menu.delegate = self
        statusItem?.menu = menu
        observe()
    }

    /// Re-renders the button whenever the model changes.
    private func observe() {
        withObservationTracking {
            updateButton()
        } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.observe() } }
        }
    }

    private func updateButton() {
        statusItem?.isVisible = model.config.showMenuBarIcon
        let problem = model.needsAttention
        statusItem?.button?.appearsDisabled = !model.isLeaderActive
        statusItem?.button?.toolTip = model.isPaused ? "Ting is paused"
            : model.needsLeader ? "Ting: no leader key yet"
            : problem ? "Ting: needs attention" : "Ting: \(model.leaderDisplay)"
    }

    // MARK: Menu

    /// Shows a menu and blocks while it tracks; tests replace it and never put a menu on screen.
    var presentMenu: (NSMenu, NSPoint) -> Void = { $0.popUp(positioning: nil, at: $1, in: nil) }

    /// A separate menu instance uses exactly the tray's builder and action targets.
    /// `present` shows the menu and blocks while it tracks; tests replace it.
    func popUp(from view: NSView, present: ((NSMenu, NSPoint) -> Void)? = nil) {
        guard let window = view.window else { return }
        let screenPoint = window.convertPoint(toScreen: view.convert(NSPoint(x: 0, y: view.bounds.maxY), to: nil))
        let menu = NSMenu()
        menu.delegate = self
        menuNeedsUpdate(menu)
        track(menu, at: screenPoint, present: present ?? presentMenu)
    }

    /// The actions menu of a panel (#99), over the panel: its actions, Settings… for its page, then
    /// the status menu's items for panels. The chosen item runs after the menu closed.
    /// `event` (the current one) opened the menu: a click opens it under the pointer, a key at the gear.
    /// Returns the menu, for tests; nil when another menu already tracks.
    @discardableResult
    func popUpActions(_ kind: PanelKind, actions: [PanelMenuAction], in window: NSWindow?,
                      event: NSEvent? = nil,
                      openSettings: @escaping () -> Void) -> PanelActionMenu? {
        guard !model.isMenuTracking else { return nil }
        let menu = PanelActionMenu(kind: kind, actions: actions, openSettings: openSettings, shared: panelMenuItems())
        // The gear may still be where the last results left it.
        window?.contentView?.layoutSubtreeIfNeeded()
        let anchor = PanelActionMenu.anchor(in: window, event: event ?? NSApp.currentEvent)
        // The gear shows pressed while the menu tracks, after ⌘K as after a click; drawn before the menu blocks.
        let gear = PanelActionMenu.gear(in: window)
        gear?.isLit = true
        window?.contentView?.layoutSubtreeIfNeeded()
        window?.displayIfNeeded()
        track(menu.menu, at: anchor, present: presentMenu)
        gear?.isLit = false
        menu.runChosen()
        return menu
    }

    /// The panels stay open under the menu. They ignore keys and hotkeys while it tracks, so keys
    /// (Esc too) go to the menu only; then they take keys again.
    private func track(_ menu: NSMenu, at point: NSPoint, present: (NSMenu, NSPoint) -> Void) {
        model.beginMenuTracking()
        present(menu, point)
        model.endMenuTracking()
    }

    /// The status menu's items that a panel's actions menu repeats: open the panels, Pause Ting,
    /// Needs Attention and Tools.
    func panelMenuItems() -> [NSMenuItem] {
        var items = openPanelItems(includingPoppaAndWindows: false)
        items.append(.separator())
        items.append(pauseItem())
        items.append(.separator())
        if let attention = attentionItem() { items.append(attention) }
        items.append(toolsItem())
        return items
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let leaderItem = NSMenuItem(title: "Leader: \(model.leaderDisplay)", action: nil, keyEquivalent: "")
        if model.needsLeader {
            leaderItem.title = "Leader: Not set — Choose…"
            leaderItem.action = #selector(chooseLeader)
            leaderItem.target = self
        }
        menu.addItem(leaderItem)
        menu.addItem(.separator())
        openPanelItems().forEach(menu.addItem)
        menu.addItem(.separator())
        menu.addItem(pauseItem())
        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(showSettings), key: ","))
        if let attention = attentionItem() { menu.addItem(attention) }
        menu.addItem(toolsItem())

        menu.addItem(.separator())
        let info = NSMenu(title: "Ting")
        info.addItem(item("About Ting", #selector(showAbout)))
        if let title = UpdateService.shared.menuTitle {
            info.addItem(item(title, #selector(checkForUpdates)))
        }
        let infoItem = NSMenuItem(title: "Ting", action: nil, keyEquivalent: "")
        infoItem.submenu = info
        menu.addItem(infoItem)
        menu.addItem(item("Quit Ting", #selector(quit), key: "q"))
    }

    /// Open launcha, Clipbawd (when on), My Schedule, Chatta, Emojja and Scratchpad, Fire Poppa, Switch Window:
    /// each with its hotkey when it works, without an action (disabled) while paused.
    private func openPanelItems(includingPoppaAndWindows: Bool = true) -> [NSMenuItem] {
        var items = [openItem("Open launcha", #selector(openLauncha), model.config.launcha.hotkey, model.launchaHotkeyProblem)]
        // Off in Settings: no menu item at all.
        if model.config.clipbawd.enabled {
            items.append(openItem("Open Clipbawd", #selector(openClipbawd), model.config.clipbawd.hotkey, model.clipbawdHotkeyProblem))
        }
        items.append(openItem("Open My Schedule", #selector(openSchedule), model.config.schedule.hotkey, model.scheduleHotkeyProblem))
        items.append(openItem("Open Chatta", #selector(openChatta), model.config.chatta.hotkey, model.chattaHotkeyProblem))
        items.append(openItem("Open Emojja", #selector(openEmojja), model.config.emojja.hotkey, model.emojjaHotkeyProblem))
        items.append(openItem("Open Scratchpad", #selector(openScratchpad), model.config.scratchpad.hotkey, model.scratchpadHotkeyProblem))
        guard includingPoppaAndWindows else { return items }
        items.append(openItem("Fire Poppa", #selector(firePoppa), model.config.poppa.hotkey, model.poppaHotkeyProblem))
        items.append(openItem("Switch Window", #selector(openWindowSwitch), model.config.windowSwitch.hotkey,
                              model.windowSwitchHotkeyProblem))
        return items
    }

    private func openItem(_ title: String, _ action: Selector, _ hotkey: Hotkey?, _ problem: String?) -> NSMenuItem {
        let item = item(title, action)
        if let hotkey, problem == nil { item.title = "\(title) (\(hotkey.display))" }
        // Menu items auto-enable: without an action the item is disabled while paused.
        if model.isPaused { item.action = nil }
        return item
    }

    private func pauseItem() -> NSMenuItem {
        let pause = item("Pause Ting", #selector(togglePause))
        pause.state = model.isPaused ? .on : .off
        return pause
    }

    /// Needs Attention: every problem of the config, the hotkeys, the micro-apps and the clipboard
    /// history, then Open Settings…; nil when there is none.
    private func attentionItem() -> NSMenuItem? {
        let problems = NSMenu(title: "Needs Attention")
        if let problem = model.hotkeyProblem {
            problems.addItem(note(problem, symbol: "exclamationmark.triangle"))
        }
        let launchaIssues: Set<ConfigIssue.Kind> = [.missingLeader, .invalidLeader, .invalidAlternateLeader, .invalidLaunchaHotkey, .launchaHotkeyConflict,
                                                    .invalidClipbawdHotkey, .clipbawdHotkeyConflict,
                                                    .invalidChattaHotkey, .chattaHotkeyConflict,
                                                    .invalidChattaWithoutHistoryHotkey, .chattaWithoutHistoryHotkeyConflict,
                                                    .invalidEmojjaHotkey, .emojjaHotkeyConflict,
                                                    .invalidLingvaHotkey, .lingvaHotkeyConflict,
                                                    .invalidScratchpadHotkey, .scratchpadHotkeyConflict,
                                                    .invalidPoppaHotkey, .poppaHotkeyConflict,
                                                    .invalidScheduleHotkey, .scheduleHotkeyConflict,
                                                    .invalidWindowSwitchHotkey, .windowSwitchHotkeyConflict]
        if let error = model.configError ?? model.issues.first(where: { !launchaIssues.contains($0.kind) })?.message {
            problems.addItem(note(error, symbol: "exclamationmark.triangle"))
        }
        if let (micro, problem) = model.microHotkeyProblems.min(by: { $0.key < $1.key }) {
            problems.addItem(note("\(micro): \(problem)", symbol: "exclamationmark.triangle"))
        }
        if let issue = model.microAppIssues.first {
            let files = Set(model.microAppIssues.map(\.file)).count
            let text = files == 1 ? "Micro-app \(issue.file), line \(issue.line): \(issue.message)"
                : "\(files) micro-app files have errors. See Settings › Micro-apps."
            problems.addItem(note(text, symbol: "exclamationmark.triangle"))
        }
        let hotkeyProblems = [model.launchaHotkeyProblem,
                              model.config.clipbawd.enabled ? model.clipbawdHotkeyProblem : nil,
                              model.scheduleHotkeyProblem, model.chattaHotkeyProblem, model.chattaWithoutHistoryHotkeyProblem, model.emojjaHotkeyProblem,
                              model.lingvaHotkeyProblem, model.scratchpadHotkeyProblem, model.poppaHotkeyProblem, model.windowSwitchHotkeyProblem]
        for problem in hotkeyProblems.compactMap({ $0 }) {
            problems.addItem(note(problem, symbol: "exclamationmark.triangle"))
        }
        if let error = model.clipbawd.storageError {
            problems.addItem(note(error, symbol: "exclamationmark.triangle"))
        }
        guard !problems.items.isEmpty else { return nil }
        problems.addItem(.separator())
        problems.addItem(item("Open Settings…", #selector(showSettings)))
        let attention = NSMenuItem(title: "Needs Attention", action: nil, keyEquivalent: "")
        attention.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
        attention.submenu = problems
        return attention
    }

    private func toolsItem() -> NSMenuItem {
        let tools = NSMenu(title: "Tools")
        tools.addItem(item("Open Config File", #selector(openConfig)))
        tools.addItem(item("Configure Ting with Chatta", #selector(configureWithChatta)))
        tools.addItem(item("Copy Agent Prompt", #selector(copyAgentPrompt)))
        tools.addItem(item("Reload Config and Micro-apps", #selector(reloadConfig)))
        let toolsItem = NSMenuItem(title: "Tools", action: nil, keyEquivalent: "")
        toolsItem.submenu = tools
        return toolsItem
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    /// A disabled, wrapped line of text (errors).
    private func note(_ text: String, symbol: String) -> NSMenuItem {
        let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        let shown = text.count > 90 ? String(text.prefix(89)) + "…" : text
        item.title = shown
        item.toolTip = text
        return item
    }

    @objc private func chooseLeader() { openWelcome() }
    @objc private func openLauncha() {
        // Let the menu finish closing first, so the panel keeps keyboard focus.
        DispatchQueue.main.async { MainActor.assumeIsolated { self.model.openLauncha() } }
    }
    @objc private func openClipbawd() {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.model.openClipbawd() } }
    }
    @objc private func openSchedule() {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.model.openSchedule() } }
    }
    @objc private func openChatta() { model.openChatta() }
    @objc private func openEmojja() {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.model.openEmojja() } }
    }
    @objc private func openScratchpad() { model.openScratchpad() }
    @objc private func firePoppa() { model.firePoppa() }
    @objc private func openWindowSwitch() {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.model.openWindowSwitch() } }
    }
    @objc private func configureWithChatta() { model.openChatta(mode: .configure) }
    @objc private func togglePause() { model.isPaused.toggle() }
    @objc private func showSettings() { openSettings() }
    @objc private func openConfig() { model.openConfigFile() }
    @objc private func copyAgentPrompt() { model.copyAgentPrompt() }
    @objc private func reloadConfig() { model.reload() }

    @objc private func checkForUpdates() { UpdateService.shared.checkForUpdates() }

    @objc private func showAbout() {
        AppActivation.activate()
        NSApp.orderFrontStandardAboutPanel(options: [.credits: AboutCredits.text()])
    }

    @objc private func quit() { NSApp.terminate(nil) }
}

/// Template menu-bar icon: a tuning fork, the source of the "ting" sound,
/// with two short ticks for its vibration.
enum StatusIcon {
    static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            let s = rect.width / 18
            func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x * s, y: y * s) }
            NSColor.black.setStroke()

            let fork = NSBezierPath()
            fork.move(to: point(5.5, 16.5))
            fork.line(to: point(5.5, 9.5))
            fork.appendArc(withCenter: point(9, 9.5), radius: 3.5 * s, startAngle: 180, endAngle: 360)
            fork.line(to: point(12.5, 16.5))
            fork.move(to: point(9, 6))
            fork.line(to: point(9, 1.5))
            fork.lineWidth = 1.8 * s
            fork.lineCapStyle = .round
            fork.lineJoinStyle = .round
            fork.stroke()

            for x in [2.2, 15.8] as [CGFloat] {
                let tick = NSBezierPath()
                tick.move(to: point(x, 14.5))
                tick.line(to: point(x, 11.5))
                tick.lineWidth = 1.3 * s
                tick.lineCapStyle = .round
                tick.stroke()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Ting"
        return image
    }()
}
