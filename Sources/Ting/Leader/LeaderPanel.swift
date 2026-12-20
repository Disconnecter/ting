// The leader menu window: a non-activating panel that takes keyboard focus at once,
// so keys typed after the leader never reach the front app.
import AppKit
import BobukUI
import SwiftUI
import TingCore
import TingWidga
import BobukSystem

final class LeaderPanel: BobukPanel {
    /// ⌘+ / ⌘− (1 or -1) and ⌘0 (0): the panel text scale.
    var onTextZoom: ((Int) -> Void)?
    /// Every keyDown goes here instead of the responder chain.
    var onKeyDown: ((NSEvent) -> Void)?
    /// Key releases, a second source for the leader release next to Carbon.
    var onKeyUp: ((NSEvent) -> Void)?
    /// ⌘,: open Settings.
    var onOpenSettings: (() -> Void)?
    /// ⌘K: the actions menu.
    var onShowActions: (() -> Void)?
    var scheduleShortcuts: Set<Hotkey> = []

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

    static func sectionJumpDirection(_ event: NSEvent) -> SelectaSchedulePosition? {
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command else { return nil }
        switch event.keyCode {
        case VirtualKey.up: return .top
        case VirtualKey.down: return .bottom
        default: return nil
        }
    }

    /// AppKit also offers plain keys and arrows here before `sendEvent`: they must reach
    /// `onKeyDown`, so only ⌘ shortcuts are handled here (⌘K opens the actions menu, ⌘, Settings;
    /// BobukPanel swallows the rest, so ⌘Q does not quit Ting while the menu is up).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.modifierFlags.contains(.command) else { return false }
        if let steps = PanelTextScale.zoomSteps(event), let onTextZoom { onTextZoom(steps); return true }
        if PanelActionMenu.isShortcut(event) {
            if !event.isARepeat { onShowActions?() }
            return true
        }
        if SettingsOpener.isShortcut(latin: KeyEquivalent.latin(of: event), flags: event.modifierFlags) {
            if !event.isARepeat { onOpenSettings?() }
            return true
        }
        if Self.sectionJumpDirection(event) != nil ||
            scheduleShortcuts.contains(where: { $0.matches(event) }) {
            onKeyDown?(event)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

private extension Hotkey {
    func matches(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, case .combo(let keyCode, let modifiers) = self else { return false }
        let eventModifiers = ModifierSet(event.modifierFlags).subtracting(.function)
        let matchesReturn = VirtualKey.isReturn(keyCode) && VirtualKey.isReturn(event.keyCode)
        return (keyCode == event.keyCode || matchesReturn) && modifiers == eventModifiers
    }
}

struct LeaderScheduleRow: Identifiable, Equatable {
    enum Kind: String { case current, next }

    let kind: Kind
    let event: ScheduleEvent
    let relativeStart: ScheduleGlance.RelativeStart
    var id: String { event.id }
}

/// What the leader menu shows. Updated by `LeaderController`.
@MainActor
@Observable
final class LeaderSession {
    var leader = ""
    var showPanelHeader = true
    var path: [String] = []
    var items: [Item] = []
    var selection: Int? = 0
    var schedulePosition: SelectaSchedulePosition = .bottom
    var scheduleOpenTarget: ScheduleOpenTarget = .mySchedule
    var openScheduleShortcut = ScheduleShortcutRules.defaultShortcut(for: .openEvent)
    var joinScheduleShortcut = ScheduleShortcutRules.defaultShortcut(for: .joinMeeting)

    var scheduleRows: [LeaderScheduleRow] {
        guard path.isEmpty, let scheduleGlance else { return [] }
        var rows: [LeaderScheduleRow] = []
        if let event = scheduleGlance.current, let time = scheduleGlance.currentStart {
            rows.append(LeaderScheduleRow(kind: .current, event: event, relativeStart: time))
        }
        if let event = scheduleGlance.next, let time = scheduleGlance.nextStart {
            rows.append(LeaderScheduleRow(kind: .next, event: event, relativeStart: time))
        }
        return rows
    }

    /// Live widget rows of the Selecta section, kept while the menu is open (`LeaderWidgetSection`).
    var widgetPanelRows: [WidgetPanelRow] = []

    var rowCount: Int { items.count + sectionCount }

    var selectedItem: Item? {
        guard let selection else { return nil }
        let index = schedulePosition == .top ? selection - sectionCount : selection
        return items.indices.contains(index) ? items[index] : nil
    }

    var selectedScheduleRow: LeaderScheduleRow? {
        guard let selection else { return nil }
        let index = schedulePosition == .top ? selection : selection - items.count
        return scheduleRows.indices.contains(index) ? scheduleRows[index] : nil
    }

    func selectionIndex(forItemKey key: String?) -> Int? {
        guard let key, let index = items.firstIndex(where: { $0.key == key }) else { return nil }
        return schedulePosition == .top ? sectionCount + index : index
    }

    func selectionIndex(forScheduleEventID eventID: String?) -> Int? {
        guard let eventID, let index = scheduleRows.firstIndex(where: { $0.event.id == eventID }) else { return nil }
        return schedulePosition == .top ? index : items.count + index
    }

    func clampSelection() {
        if let selection { self.selection = min(max(selection, 0), max(0, rowCount - 1)) }
    }

    func moveSelection(by delta: Int) {
        guard rowCount > 0 else { return }
        selection = selection.map { $0 + delta } ?? (delta > 0 ? 0 : rowCount - 1)
        clampSelection()
    }
    var shakeToken = 0
    /// True only while the panel is actually visible on screen, so idle animations stop when hidden.
    var isVisible = false
    /// The loaded micro-apps, for the names and the "not working" mark of micro-app bindings.
    var microApps = MicroAppCatalog()
    var scheduleGlance: ScheduleGlance?
    var hideScheduleTitles = false
}

/// A command of the leader menu's keys that its footer also offers.
enum LeaderCommand: Equatable {
    /// ↩: the selected binding (or a binding of the Return key itself).
    case open
    /// The join shortcut of the selected calendar event.
    case joinMeeting
    /// The open shortcut of the selected calendar event.
    case openEvent
    /// ⌘↑ / ⌘↓: the first row of the calendar or of the bindings.
    case jump(SelectaSchedulePosition)
    /// ← (and ⌫): one level up; at the top it closes.
    case back
    /// Esc: closes the menu.
    case escape

    /// The key's command for an action of the actions menu or the footer.
    init?(_ id: PanelActionID) {
        switch id {
        case .open: self = .open
        case .joinMeeting: self = .joinMeeting
        case .openEvent: self = .openEvent
        case .jumpTop: self = .jump(.top)
        case .jumpBottom: self = .jump(.bottom)
        case .back: self = .back
        case .close: self = .escape
        default: return nil
        }
    }
}

extension LeaderSession {
    /// What the footer and the actions menu offer for the selected row (`PanelActions.selecta`).
    var actionState: PanelActions.SelectaState {
        let selected: PanelActions.SelectaState.Selected
        if let row = selectedScheduleRow {
            selected = .event(canJoin: scheduleGlance?.join(for: row.event.id) != nil)
        } else if let row = selectedWidgetRow {
            selected = .widget(row.lock == .stopped ? "reload" : row.lock == .accessibility ? "allow" : "approve")
        } else {
            selected = selectedItem == nil ? .none : .binding
        }
        let hasSection = !scheduleRows.isEmpty || !selectableWidgetRows.isEmpty
        return PanelActions.SelectaState(
            selected: selected, hasReturnBinding: items.contains { $0.key == "return" },
            joinKeys: joinScheduleShortcut.display, openEventKeys: openScheduleShortcut.display,
            section: hasSection ? (scheduleRows.isEmpty ? "widgets" : "calendar") : nil,
            sectionAtTop: schedulePosition == .top, hasBindings: !items.isEmpty, inGroup: !path.isEmpty)
    }

    /// The actions with the handler each key calls (`LeaderController.perform`).
    func panelActions(perform: @escaping (LeaderCommand) -> Void) -> [PanelMenuAction] {
        PanelMenuAction.list(PanelActions.selecta(actionState)) { id in
            if let command = LeaderCommand(id) { perform(command) }
        }
    }
}

/// Drives the leader panel with `LeaderMachine`.
@MainActor
final class LeaderController: NSObject {
    /// The menu's width at the standard text size; `textScale` widens it.
    static let width: CGFloat = 340
    let session = LeaderSession()
    /// Called after the panel closed for an action.
    var onRun: ((Item) -> Void)?
    /// A root double tap of the leader: the menu is closed, open launcha.
    var onDoubleTap: (() -> Void)?
    /// ⌘, in the menu.
    var onOpenSettings: (() -> Void)?
    /// The gear or ⌘K: the actions menu over the open menu.
    var onShowActions: (() -> Void)?
    /// The menu opened (true) or closed (false).
    var onVisibilityChange: ((Bool) -> Void)?
    var readScheduleGlance: (() -> ScheduleGlance?)?
    var refreshScheduleGlance: (() -> Void)?
    var onJoinMeeting: ((ScheduleGlance.Join) -> Bool)?
    var onOpenScheduleEvent: ((String) -> Bool)?
    /// Return on a locked widget row: open its approval, Accessibility or reload Widga.
    var onOpenWidgetRow: ((WidgetPanelRow) -> Void)?

    private var machine = LeaderMachine(items: [])
    private var doubleTap = LeaderDoubleTap()
    private var leaderKeyCodes: [LauncherHotkey: UInt16] = [:]
    private var showDelay = Config().showDelay
    private var panel: LeaderPanel?
    private var reveal: DispatchWorkItem?
    private var scheduleBoundary: Task<Void, Never>?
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

    /// The window the actions menu opens over.
    var actionsWindow: NSWindow? { panel }

    /// The actions of the open menu and its selected row; each runs what its key does.
    func panelActions() -> [PanelMenuAction] {
        session.panelActions { [weak self] command in self?.perform(command) }
    }

    func setMicroApps(_ catalog: MicroAppCatalog) {
        if session.microApps != catalog { session.microApps = catalog }
    }

    func configure(_ config: Config) {
        let selectedKey = session.selectedItem?.key
        let selectedScheduleEventID = session.selectedScheduleRow?.event.id
        let selectedWidgetRowID = session.selectedWidgetRow?.id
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
        session.hideScheduleTitles = config.schedule.hideEventTitles
        session.schedulePosition = config.schedule.selectaPosition
        session.scheduleOpenTarget = config.schedule.openTarget
        session.openScheduleShortcut = config.schedule.openShortcut
        session.joinScheduleShortcut = config.schedule.joinShortcut
        panel?.scheduleShortcuts = [config.schedule.openShortcut, config.schedule.joinShortcut]
        if machine.isOpen {
            session.path = machine.path
            session.items = machine.currentItems
        }
        if let selectedScheduleEventID, machine.isOpen {
            session.selection = session.selectionIndex(forScheduleEventID: selectedScheduleEventID)
        } else if let selectedWidgetRowID, machine.isOpen {
            session.selection = session.selectionIndex(forWidgetRowID: selectedWidgetRowID)
        } else if session.selection != nil || !machine.isOpen {
            session.selection = session.selectionIndex(forItemKey: selectedKey) ?? 0
        }
        session.clampSelection()
    }

    /// The leader hotkey went down. `time` is any monotonic clock in seconds.
    /// The first press acts at once; only the second press of a root double tap opens launcha.
    /// `accepted` runs before the press acts, and not at all for an ignored repeat.
    func leaderPressed(at time: TimeInterval = ProcessInfo.processInfo.systemUptime, source: LauncherHotkey = .leader, accepted: () -> Void = {}) {
        let previousPress = doubleTap.lastPressAt
        let press = doubleTap.press(at: time, machine: machine, source: source)
        guard press != .ignored else {
            let held = doubleTap.isHeld
            let sourceName = String(describing: source)
            TingLog.hotkeys.notice("leader \(sourceName, privacy: .public) ignored: held \(held, privacy: .public), previous \(previousPress ?? -1, format: .fixed(precision: 3), privacy: .public)")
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
        if handleScheduleShortcut(event) { return }
        let plain = event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        if plain && handleSelectionArrow(event) { return }
        guard !event.isARepeat else { return }
        // Any key in between: the next leader press is not a double tap.
        doubleTap.sequenceInput()
        if plain && handlePlainNavigation(event) { return }
        // Modified arrows are not sequence keys and must not close or shake the menu.
        if [VirtualKey.left, VirtualKey.right, VirtualKey.down, VirtualKey.up].contains(event.keyCode) { return }
        handleSequenceKey(event)
    }

    private func handleScheduleShortcut(_ event: NSEvent) -> Bool {
        if let direction = LeaderPanel.sectionJumpDirection(event) {
            if !event.isARepeat { perform(.jump(direction)) }
            return true
        }
        guard session.selection == nil || session.selectedScheduleRow != nil else { return false }
        if session.openScheduleShortcut.matches(event) {
            if !event.isARepeat { perform(.openEvent) }
            return true
        }
        if session.joinScheduleShortcut.matches(event) {
            if !event.isARepeat { perform(.joinMeeting) }
            return true
        }
        return false
    }

    private func handleSelectionArrow(_ event: NSEvent) -> Bool {
        guard event.keyCode == VirtualKey.down || event.keyCode == VirtualKey.up else { return false }
        doubleTap.sequenceInput()
        let delta = event.keyCode == VirtualKey.down ? 1 : -1
        session.moveSelection(by: delta)
        reveal?.perform()
        return true
    }

    private func handlePlainNavigation(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case VirtualKey.left:
            back()
            return true
        case VirtualKey.right:
            if let item = session.selectedItem, item.isGroup { select(item.key) }
            return true
        case VirtualKey.returnKey, VirtualKey.keypadEnter:
            openSelection()
            return true
        default:
            return false
        }
    }

    /// A command of the keys, from a click on the footer: does what the key does now.
    func perform(_ command: LeaderCommand) {
        guard machine.isOpen, !keysSuspended else { return }
        switch command {
        case .open:
            doubleTap.sequenceInput()
            openSelection()
        case .joinMeeting:
            joinMeeting()
        case .openEvent:
            if let row = session.selectedScheduleRow { openScheduleEvent(row.event.id) }
        case .jump(let direction):
            jumpToSection(toward: direction)
        case .back:
            doubleTap.sequenceInput()
            back()
        case .escape:
            doubleTap.sequenceInput()
            apply(machine.handle(.escape))
        }
    }

    /// ↩: a locked widget row opens its approval, Accessibility or reload; a selected event takes its
    /// own shortcuts; a binding of the Return key wins over the selection.
    private func openSelection() {
        if let row = session.selectedWidgetRow {
            openWidgetRow(row)
            return
        }
        if session.selection == nil || session.selectedScheduleRow != nil { return }
        if session.items.contains(where: { $0.key == "return" }) {
            apply(machine.handle(.key("return")))
        } else if let item = session.selectedItem {
            select(item.key)
        }
    }

    private func back() {
        apply(machine.handle(.back))
    }

    /// ⇧ with a key picks its "shift+" binding when this menu has one (#73), else the plain key,
    /// as before: ⇧T opens T's binding in a menu without ⇧T.
    static func sequenceKey(_ base: String, shift: Bool, in items: [Item]) -> String {
        guard shift, let shifted = SequenceKey.shifted(base), items.contains(where: { $0.key == shifted }) else { return base }
        return shifted
    }

    private func handleSequenceKey(_ event: NSEvent) {
        switch event.keyCode {
        case VirtualKey.escape:
            apply(machine.handle(.escape))
        case VirtualKey.delete, VirtualKey.forwardDelete:
            back()
        default:
            let flags = event.modifierFlags
            if flags.contains(.command) || flags.contains(.control) { return }
            guard let base = SequenceKey.name(keyCode: event.keyCode, latin: KeyTranslator.latin(event.keyCode)) else {
                // Not a bindable key: same reaction as an unknown binding.
                if machine.unknownKey == .close { close() } else { shake() }
                return
            }
            apply(machine.handle(.key(Self.sequenceKey(base, shift: flags.contains(.shift), in: machine.currentItems))))
        }
    }

    /// A key that only extended key capture reads (Stop, Again…), pressed while the menu is open.
    func handleExtendedKey(_ event: ExtendedKeyEvent) {
        guard machine.isOpen, !keysSuspended, event.pressed else { return }
        if session.selection == nil || session.selectedScheduleRow != nil {
            let hotkey = ScheduleShortcutRules.canonical(event.hotkey)
            if hotkey == session.openScheduleShortcut {
                if let row = session.selectedScheduleRow { openScheduleEvent(row.event.id) }
                return
            }
            if hotkey == session.joinScheduleShortcut {
                joinMeeting()
                return
            }
        }
        guard !event.modifiers.contains(.command), !event.modifiers.contains(.control),
              let name = SequenceKey.name(keyCode: event.keyCode, latin: nil) else { return }
        doubleTap.sequenceInput()
        apply(machine.handle(.key(name)))
    }

    func select(_ key: String) {
        guard machine.isOpen else { return }
        doubleTap.sequenceInput()
        apply(machine.handle(.key(key)))
    }

    func openScheduleEvent(_ eventID: String) {
        guard machine.isOpen, session.path.isEmpty else { return }
        doubleTap.sequenceInput()
        if onOpenScheduleEvent?(eventID) == true { close() } else { updateScheduleGlance() }
    }

    private func jumpToSection(toward direction: SelectaSchedulePosition) {
        guard session.path.isEmpty else { return }
        doubleTap.sequenceInput()
        let index = direction == session.schedulePosition
            ? session.selectionIndex(forScheduleEventID: session.scheduleRows.first?.event.id)
                ?? session.selectionIndex(forWidgetRowID: session.selectableWidgetRows.first?.id)
            : session.selectionIndex(forItemKey: session.items.first?.key)
        guard let index else { return }
        session.selection = index
        reveal?.perform()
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
            session.selection = session.selectionIndex(forItemKey: returningKey) ?? 0
            if path.isEmpty {
                updateScheduleGlance(resize: false)
            } else {
                scheduleBoundary?.cancel()
                scheduleBoundary = nil
                session.scheduleGlance = nil
            }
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

}

// MARK: Panel lifecycle and calendar refresh

extension LeaderController {
    func updateScheduleGlance(resize: Bool = true) {
        guard machine.isOpen, session.path.isEmpty else { return }
        let selectedKey = session.selectedItem?.key
        let selectedScheduleEventID = session.selectedScheduleRow?.event.id
        let selectedWidgetRowID = session.selectedWidgetRow?.id
        let previous = session.scheduleGlance
        let glance = readScheduleGlance?()
        if previous != glance { session.scheduleGlance = glance }
        // Never retarget Enter to a different row when a selected event disappears.
        if let selectedScheduleEventID {
            session.selection = session.selectionIndex(forScheduleEventID: selectedScheduleEventID)
        } else if let selectedWidgetRowID {
            session.selection = session.selectionIndex(forWidgetRowID: selectedWidgetRowID)
        } else if let selection = session.selection {
            session.selection = session.selectionIndex(forItemKey: selectedKey) ?? selection
        }
        session.clampSelection()
        scheduleBoundary?.cancel()
        scheduleBoundary = nil
        if presentsWindow, let boundary = glance?.nextChange {
            let wait = max(0.05, boundary.timeIntervalSinceNow)
            scheduleBoundary = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                self?.scheduleBoundary = nil
                self?.updateScheduleGlance()
            }
        }
        let rowsChanged = (glance?.current == nil) != (previous?.current == nil) ||
            (glance?.next == nil) != (previous?.next == nil) || glance?.join?.isEarly != previous?.join?.isEarly
        if resize && rowsChanged { resizePanel() }
    }

    private func joinMeeting() {
        guard machine.isOpen, session.path.isEmpty, !keysSuspended, let glance = session.scheduleGlance,
              let selected = session.selectedScheduleRow, let shown = glance.join(for: selected.event.id) else { return }
        doubleTap.sequenceInput()
        if onJoinMeeting?(shown) == true { close() } else { updateScheduleGlance() }
    }

    private func present() {
        if session.path != machine.path { session.path = machine.path }
        if session.items != machine.currentItems { session.items = machine.currentItems }
        session.selection = 0
        onVisibilityChange?(true)
        updateScheduleGlance(resize: false)
        refreshScheduleGlance?()
        guard presentsWindow else { return }
        let panel = BobukPanel.onActiveSpace(self.panel, name: "leader menu") ?? makePanel()
        resizePanel()
        // Key at once, visible only after the delay: fast typing never shows the menu.
        let showNow = showDelay <= 0
        panel.alphaValue = showNow ? 1 : 0
        session.isVisible = showNow
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        let screen = TingLog.describe(panel.screen)
        TingLog.windows.notice("leader menu shown on \(screen, privacy: .public), key \(panel.isKeyWindow, privacy: .public), active space \(panel.isOnActiveSpace, privacy: .public)")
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

    func resizePanel() {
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
        let width = min(Self.width * PanelTextScale.ting.value, visible.width - 40)
        let fitting = panel.contentView?.fittingSize ?? NSSize(width: width, height: 640)
        let size = NSSize(width: width, height: min(max(100, fitting.height), visible.height))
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
        scheduleBoundary?.cancel()
        scheduleBoundary = nil
        session.isVisible = false
        session.scheduleGlance = nil
        if panel?.isVisible == true { TingLog.windows.notice("leader menu hidden") }
        panel?.orderOut(nil)
        onVisibilityChange?(false)
    }

    /// Builds the panel without showing it; tests drive its keys.
    func makePanel() -> LeaderPanel {
        let panel = LeaderPanel()
        panel.bindTheme(.ting)
        panel.onTextZoom = { [weak self] steps in
            PanelTextScale.ting.zoom(steps)
            self?.resizePanel()
        }
        panel.scheduleShortcuts = [session.openScheduleShortcut, session.joinScheduleShortcut]
        // Focus loss closes the open menu; Esc and other keys arrive through `onKeyDown`.
        panel.onDismiss = { [weak self] _ in
            guard let self, self.machine.isOpen else { return }
            self.close()
        }
        panel.onKeyDown = { [weak self] event in self?.handleKeyDown(event) }
        panel.onOpenSettings = { [weak self] in self?.onOpenSettings?() }
        panel.onShowActions = { [weak self] in self?.onShowActions?() }
        panel.onKeyUp = { [weak self] event in
            guard let self else { return }
            for (source, code) in self.leaderKeyCodes where code == event.keyCode { self.leaderReleased(source) }
        }
        let view = LeaderMenuView(session: session,
                                  onSelect: { [weak self] key in self?.select(key) },
                                  onSelectSchedule: { [weak self] id in self?.openScheduleEvent(id) },
                                  onCommand: { [weak self] command in self?.perform(command) },
                                  onSelectWidgetRow: { [weak self] row in self?.openWidgetRow(row) },
                                  onDismiss: { [weak self] in self?.close() },
                                  onShowActions: { [weak self] in self?.onShowActions?() })
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = [.intrinsicContentSize]
        panel.contentView = hosting
        self.panel = panel
        return panel
    }
}
