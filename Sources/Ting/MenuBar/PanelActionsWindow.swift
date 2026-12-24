// The actions list of a Ting panel (#99), in a small window at the gear. Not an NSMenu: that fades before
// it reports a click, keeps the first click outside from the panel, and holds back hotkeys while it is
// open. Not an NSPopover: that always draws an arrow.
import AppKit
import SwiftUI
import BobukUI
import TingCore

/// What the list shows and selects: the menu's items, or those of the submenu opened in place.
@MainActor @Observable
final class PanelActionsListState {
    private(set) var menu: NSMenu { didSet { onMenuChange() } }
    @ObservationIgnored var onMenuChange: () -> Void = {}
    private(set) var selected: NSMenuItem?
    /// The row to scroll to: only the keys scroll, so rows never move under a pointer in use.
    private(set) var scrollTarget: NSMenuItem?
    @ObservationIgnored private var pointer: NSPoint

    init(menu: NSMenu, pointer: NSPoint = NSEvent.mouseLocation) {
        self.menu = menu
        self.pointer = pointer
        selected = Self.selectable(menu).first
    }

    /// The submenu's item, when one is open.
    var parent: NSMenuItem? { menu.supermenu?.items.first { $0.submenu === menu } }

    func select(_ item: NSMenuItem) {
        if Self.isSelectable(item) { selected = item }
    }

    /// SwiftUI also reports a hover when a row moves under a resting pointer: that selects nothing.
    func hover(_ item: NSMenuItem, at location: NSPoint = NSEvent.mouseLocation) {
        guard location != pointer else { return }
        pointer = location
        scrollTarget = nil
        select(item)
    }

    func move(by delta: Int) {
        let items = Self.selectable(menu)
        let index = selected.flatMap { items.firstIndex(of: $0) }
        selected = PickerSelection.move(index, by: delta, count: items.count).map { items[$0] }
        scrollTarget = selected
    }

    func open(_ submenu: NSMenu) {
        selected = Self.selectable(submenu).first
        scrollTarget = selected
        menu = submenu
    }

    func goBack() {
        guard let parent, let supermenu = menu.supermenu else { return }
        selected = parent
        scrollTarget = parent
        menu = supermenu
    }

    /// What VoiceOver says of the selected row: the keyboard stays in the panel, so it follows no focus here.
    var spokenSelection: String? {
        let items = Self.selectable(menu)
        guard let selected, let index = items.firstIndex(of: selected) else { return nil }
        let place = "\(index + 1) of \(items.count)"
        let kind = selected.submenu == nil ? nil : "submenu"
        return [PanelActionMenu.title(of: selected), PanelActionMenu.keys(of: selected), kind, place].compactMap { $0 }.joined(separator: ", ")
    }

    static func isSelectable(_ item: NSMenuItem) -> Bool { item.isEnabled && !item.isSeparatorItem }
    private static func selectable(_ menu: NSMenu) -> [NSMenuItem] { menu.items.filter(isSelectable) }
}

@MainActor
final class PanelActionsWindow {
    let actions: PanelActionMenu
    let state: PanelActionsListState
    private(set) weak var panel: NSWindow?
    private(set) var isOpen = true
    var onClose: () -> Void = {}
    private(set) var window: NSWindow?
    private weak var gear: NSView?
    /// The side of the gear the list opened on; a submenu stays there.
    private var isAbove: Bool?
    /// Where the list may show; nil is the visible part of the gear's screen. Tests keep it off every display.
    var area: NSRect?
    private var monitor: Any?
    private var outsideMonitor: Any?
    private var visibilityObserver: NSKeyValueObservation?
    private var focusObserver: NSObjectProtocol?
    private var spaceObserver: NSObjectProtocol?

    init(actions: PanelActionMenu, panel: NSWindow?) {
        self.actions = actions
        self.panel = panel
        state = PanelActionsListState(menu: actions.menu)
        actions.onChoose = { [weak self] in self?.close() }
        // The panel keeps the keyboard while the list shows. It loses it when it closes and when focus
        // goes elsewhere, which closes the panel as well.
        guard let panel else { return }
        focusObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        // A panel that goes away without the keyboard sends no focus loss.
        visibilityObserver = panel.observe(\.isVisible, options: .new) { [weak self] _, change in
            guard change.newValue == false else { return }
            MainActor.assumeIsolated { self?.close() }
        }
        // Chatta's window stays on its Space and may keep the keyboard; the list would be left alone.
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    func show(at gear: NSView) {
        guard let panel else { return close() }
        // `.hud`: it never takes the keyboard from the panel.
        let window = BobukPanel(kind: .hud)
        window.ignoresMouseEvents = false
        window.hasShadow = true
        // Ting is not the active app under its panels, and cut texts are whole only in their tooltips.
        window.allowsToolTipsWhenApplicationIsInactive = true
        window.level = panel.level
        window.appearance = panel.effectiveAppearance
        window.contentView = FirstMouseHostingView(rootView: PanelActionsList(state: state) { [weak self] in self?.activate($0) }
            .tingPanelTextScale())
        self.window = window
        self.gear = gear
        state.onMenuChange = { [weak self] in
            self?.place()
            self?.announce()
        }
        place()
        panel.addChildWindow(window, ordered: .above)
        announce(after: "Actions")
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self else { return event }
            return self.takes(event) ? nil : event
        }
        // A click on the Dock or the menu bar moves no focus.
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    private func announce(after prefix: String? = nil) {
        guard let window, let selection = state.spokenSelection else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
            .announcement: [prefix, selection].compactMap { $0 }.joined(separator: ", "),
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    /// Fits the window to the rows, at the gear.
    private func place() {
        guard let window, let gear, let gearWindow = gear.window,
              let visible = area ?? (gearWindow.screen ?? NSScreen.main)?.visibleFrame else { return }
        let size = NSHostingView(rootView: PanelActionsRows(state: state, onActivate: { _ in }).tingPanelTextScale()).fittingSize
        let anchor = gearWindow.convertToScreen(gear.convert(gear.bounds, to: nil))
        let area = visible.insetBy(dx: 8, dy: 8)
        let above = isAbove ?? (anchor.minY - Self.gap - size.height < area.minY)
        isAbove = above
        window.setFrame(Self.frame(size: size, gear: anchor, in: area, above: above), display: true)
        window.invalidateShadow()
    }

    nonisolated private static let gap: CGFloat = 6

    /// Above or below the gear with the right edges in line; always whole in `area`, over the gear if it
    /// must. Only a list taller than `area` is cut, and scrolls.
    nonisolated static func frame(size: NSSize, gear: NSRect, in area: NSRect, above: Bool) -> NSRect {
        let height = min(size.height, area.height)
        let y = above ? min(gear.maxY + gap, area.maxY - height) : max(gear.minY - gap - height, area.minY)
        let x = max(area.minX, min(gear.maxX, area.maxX) - size.width)
        return NSRect(x: x, y: y, width: size.width, height: height)
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        [monitor, outsideMonitor].compactMap { $0 }.forEach(NSEvent.removeMonitor)
        visibilityObserver = nil
        if let focusObserver { NotificationCenter.default.removeObserver(focusObserver) }
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        if let window {
            panel?.removeChildWindow(window)
            window.orderOut(nil)
        }
        window = nil
        onClose()
    }

    /// Opens a submenu in place, or closes the list and runs the item.
    func activate(_ item: NSMenuItem) {
        guard isOpen, PanelActionsListState.isSelectable(item) else { return }
        if let submenu = item.submenu { return state.open(submenu) }
        actions.choose(item)
    }

    /// The key that closed the list may still be held: its repeats would close the panel or open its row.
    private static func dropRepeats() {
        var monitor: Any?
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard !event.isARepeat else { return nil }
            monitor.map(NSEvent.removeMonitor)
            monitor = nil
            return event
        }
    }

    /// True for an event the panel must not see.
    func takes(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else {
            guard event.window !== window else { return false }
            close()
            // A click in the panel only closes the list; on the gear it would open it again.
            return panel != nil && event.window === panel
        }
        defer { if !isOpen { Self.dropRepeats() } }
        if PanelActionMenu.isShortcut(event) {
            if !event.isARepeat { close() }
            return true
        }
        if event.keyCode == VirtualKey.escape {
            if !event.isARepeat { close() }
            return true
        }
        let modifiers = ModifierSet(event.modifierFlags).subtracting(.function)
        if !modifiers.isEmpty {
            // The panel runs its own shortcuts. It takes every ⌘ one itself; selecta would run ⌥T as its key T.
            guard modifiers.contains(.command) || lists(event.keyCode, modifiers) else { return true }
            close()
            return false
        }
        switch event.keyCode {
        case VirtualKey.down: moveSelection(by: 1)
        case VirtualKey.up: moveSelection(by: -1)
        case VirtualKey.left: state.goBack()
        case VirtualKey.right: if let submenu = state.selected?.submenu { state.open(submenu) }
        default: if VirtualKey.isReturn(event.keyCode), !event.isARepeat, let item = state.selected { activate(item) }
        }
        return true
    }

    private func moveSelection(by delta: Int) {
        state.move(by: delta)
        announce()
    }

    /// True for the shortcut of an enabled action in the list.
    private func lists(_ keyCode: UInt16, _ modifiers: ModifierSet) -> Bool {
        let keys = Hotkey.combo(keyCode: VirtualKey.isReturn(keyCode) ? VirtualKey.returnKey : keyCode, modifiers: modifiers).display
        return actions.menu.items.contains { $0.isEnabled && PanelActionMenu.keys(of: $0) == keys }
    }
}

/// The window never has the keyboard, and its first click must reach the row.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct PanelActionsList: View {
    let state: PanelActionsListState
    let onActivate: (NSMenuItem) -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        ScrollViewReader { scroll in
            ScrollView { PanelActionsRows(state: state, onActivate: onActivate) }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: state.scrollTarget) { _, item in if let item { scroll.scrollTo(item) } }
        }
        .background(Color.tingPanel)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.tingInk.opacity(0.15)) }
        .ignoresSafeArea()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Actions")
    }
}

private struct PanelActionsRows: View {
    let state: PanelActionsListState
    let onActivate: (NSMenuItem) -> Void
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let parent = state.parent {
                Button { state.goBack() } label: {
                    Label(PanelActionMenu.title(of: parent), systemImage: "chevron.left")
                        .scaledFont(size: 12.5, weight: .semibold)
                        .foregroundStyle(Color.tingMuted)
                        .padding(.horizontal, 9 * scale)
                        .padding(.vertical, 4 * scale)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                separator
            }
            ForEach(state.menu.items, id: \.self) { item in
                if item.isSeparatorItem {
                    separator
                } else {
                    PanelActionsRow(item: item, isSelected: state.selected === item) { onActivate(item) }
                        .onContinuousHover { if case .active = $0 { state.hover(item) } }
                }
            }
        }
        .padding(6 * scale)
        .frame(width: 290 * scale)
    }

    private var separator: some View {
        Rectangle().fill(Color.tingInk.opacity(0.12)).frame(height: 1)
            .padding(.horizontal, 9 * scale)
            .padding(.vertical, 4 * scale)
            .accessibilityHidden(true)
    }
}

private struct PanelActionsRow: View {
    let item: NSMenuItem
    let isSelected: Bool
    let action: () -> Void
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        let title = PanelActionMenu.title(of: item), keys = PanelActionMenu.keys(of: item)
        Button(action: action) {
            HStack(spacing: 8 * scale) {
                if let image = item.image { Image(nsImage: image).renderingMode(.template) }
                Text(verbatim: title).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if item.state == .on { Image(systemName: "checkmark") }
                if let keys { Text(verbatim: keys).foregroundStyle(Color.tingMuted) }
                if item.submenu != nil { Image(systemName: "chevron.right").foregroundStyle(Color.tingMuted) }
            }
            .scaledFont(size: 12.5)
            // The disabled button dims its label itself; twice makes a Needs Attention message unreadable.
            .foregroundStyle(Color.tingInk)
            .padding(.horizontal, 9 * scale)
            .padding(.vertical, 4 * scale)
            .background(Color(nsColor: isSelected ? TingPickerStyle.palette.selection : .clear), in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .disabled(!item.isEnabled)
        .help(item.toolTip ?? title)
        .accessibilityLabel(keys.map { "\(title), \($0)" } ?? title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
