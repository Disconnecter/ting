// The actions menu of a Ting panel (#99): the gear and ⌘K open it over the panel, which stays open
// with its input and selection. The panel's actions with their keys, Settings… for the panel's page,
// then the status menu's own items. A chosen item runs once, after the menu closed and the panel
// took keys again, so it acts as its key or its status-menu item would; Esc closes only the menu.
import AppKit
import BobukUI
import TingCore

/// One action of a panel: TingCore's description and the handler its key calls.
struct PanelMenuAction {
    let action: PanelAction
    let perform: () -> Void

    init(_ action: PanelAction, perform: @escaping () -> Void) {
        self.action = action
        self.perform = perform
    }

    /// The panel's actions with one handler that takes the action's id.
    static func list(_ actions: [PanelAction], perform: @escaping (PanelActionID) -> Void) -> [PanelMenuAction] {
        actions.map { action in PanelMenuAction(action) { perform(action.id) } }
    }
}

extension Array where Element == PanelMenuAction {
    /// The footer's commands: the main action and the way out (`PanelActions.footer`).
    var footerCommands: [PanelFooterCommand] {
        let shown = Set(PanelActions.footer(map(\.action)).map(\.id))
        return filter { shown.contains($0.action.id) }.map {
            PanelFooterCommand($0.action.keys, $0.action.label, spoken: $0.action.spoken, perform: $0.perform)
        }
    }

    /// The same for BobukKit's `ShortcutFooter` (Chatta, Switch Window).
    var footerHints: [ShortcutHint] {
        let shown = Set(PanelActions.footer(map(\.action)).map(\.id))
        return filter { shown.contains($0.action.id) }.map { ShortcutHint($0.action.keys, $0.action.label) }
    }
}

extension PanelFooterSettings {
    /// The footer gear: it opens the actions menu, as ⌘K does.
    static func actions(_ action: @escaping () -> Void) -> PanelFooterSettings {
        PanelFooterSettings(label: PanelActions.gearLabel, help: PanelActions.gearHelp, action: action)
    }
}

/// What a menu item runs once the menu is gone.
final class PanelMenuChoice: NSObject {
    enum Kind {
        /// A panel action or Settings….
        case action(PanelActionID?, () -> Void)
        /// A status-menu item: its own selector and target, as the menu bar sends it.
        case send(Selector, AnyObject?)
    }

    let kind: Kind
    /// The title without its key: the item shows `title⇥keys` as its attributed title.
    let title: String?
    /// The key the item shows at its right edge; nil for the status menu's items.
    let keys: String?

    init(_ kind: Kind, title: String? = nil, keys: String? = nil) {
        self.kind = kind
        self.title = title
        self.keys = keys
    }

    /// The status-menu selector this item sends; nil for panel actions.
    var selector: Selector? {
        if case .send(let selector, _) = kind { return selector }
        return nil
    }

    /// The panel action; nil for Settings… and the status-menu items.
    var actionID: PanelActionID? {
        if case .action(let id, _) = kind { return id }
        return nil
    }

    @MainActor func run(from item: NSMenuItem) {
        switch kind {
        case .action(_, let perform): perform()
        case .send(let selector, let target):
            if let target = target as? NSObject, target.responds(to: selector) {
                target.perform(selector, with: item)
            } else {
                NSApp.sendAction(selector, to: target, from: item)
            }
        }
    }
}

/// Sits behind a footer's gear: where ⌘K opens the actions menu, and what lights the gear while
/// the menu shows, as under the pointer after a click.
final class PanelActionsGearView: NSView {
    var onLit: ((Bool) -> Void)?
    var isLit = false {
        didSet { if isLit != oldValue { onLit?(isLit) } }
    }

    /// Only a marker: clicks and hover belong to the gear in front of it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
final class PanelActionMenu: NSObject {
    let kind: PanelKind
    let menu: NSMenu
    /// The item chosen while the menu tracked; nil after Esc or a click outside.
    private(set) var chosen: NSMenuItem?

    /// `shared`: the status menu's items for panels (`StatusItemController.panelMenuItems()`), taken over
    /// so that they too run after the menu closed.
    init(kind: PanelKind, actions: [PanelMenuAction], openSettings: @escaping () -> Void, shared: [NSMenuItem]) {
        self.kind = kind
        menu = NSMenu(title: "\(kind.title) Actions")
        super.init()
        menu.autoenablesItems = false
        let byID = Dictionary(actions.map { ($0.action.id, $0) }, uniquingKeysWith: { first, _ in first })
        var scope: PanelAction.Scope?
        for action in PanelActions.menu(actions.map(\.action)) {
            guard let entry = byID[action.id] else { continue }
            if let scope, scope != action.scope { menu.addItem(.separator()) }
            scope = action.scope
            let item = self.item(action.title, keys: action.keys, choice: .init(.action(action.id, entry.perform),
                                                                                title: action.title, keys: action.keys))
            item.isEnabled = action.isEnabled
            item.toolTip = action.spoken.map { "\($0.prefix(1).uppercased())\($0.dropFirst()) · \(action.keys)" }
            menu.addItem(item)
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let settings = item(PanelActions.settingsTitle, keys: PanelActions.settingsKeys,
                            choice: .init(.action(nil, openSettings), title: PanelActions.settingsTitle, keys: PanelActions.settingsKeys))
        settings.toolTip = "\(kind.settingsPage.title) settings"
        menu.addItem(settings)
        if !shared.isEmpty { menu.addItem(.separator()) }
        for item in shared {
            adopt(item)
            menu.addItem(item)
        }
    }

    /// The panel's own items, then Settings… and the status menu's: their titles as a person reads them.
    var titles: [String] { menu.items.map { $0.isSeparatorItem ? "—" : Self.title(of: $0) } }

    /// The item with this title, at the top level or in a submenu.
    func item(titled title: String) -> NSMenuItem? {
        func find(_ menu: NSMenu) -> NSMenuItem? {
            for item in menu.items {
                if Self.title(of: item) == title { return item }
                if let submenu = item.submenu, let found = find(submenu) { return found }
            }
            return nil
        }
        return find(menu)
    }

    /// The title a person reads, without the key at the right edge.
    static func title(of item: NSMenuItem) -> String { choice(of: item)?.title ?? item.title }

    /// The shortcut a panel item shows; nil for the status menu's items, whose titles carry their hotkeys.
    static func keys(of item: NSMenuItem) -> String? { choice(of: item)?.keys }

    static func choice(of item: NSMenuItem) -> PanelMenuChoice? { item.representedObject as? PanelMenuChoice }

    /// Runs the chosen item once and forgets it.
    func runChosen() {
        guard let item = chosen, let choice = Self.choice(of: item) else { return }
        chosen = nil
        choice.run(from: item)
    }

    @objc func choose(_ sender: NSMenuItem) {
        chosen = sender
    }

    /// An item with its key at the right edge, in the menu's secondary color.
    private func item(_ title: String, keys: String, choice: PanelMenuChoice) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(choose(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = choice
        item.attributedTitle = Self.title(title, keys: keys)
        item.setAccessibilityLabel("\(title), \(keys)")
        return item
    }

    static func title(_ title: String, keys: String) -> NSAttributedString {
        let font = NSFont.menuFont(ofSize: 0)
        let width = (title as NSString).size(withAttributes: [.font: font]).width
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .right, location: max(220, width + 90))]
        let text = NSMutableAttributedString(string: title, attributes: [.font: font, .paragraphStyle: style])
        text.append(NSAttributedString(string: "\t\(keys)", attributes: [
            .font: font, .paragraphStyle: style, .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        return text
    }

    /// Takes a status-menu item and its submenu: they record the choice here and send their own
    /// selector after the menu closed. An item without an action stays disabled (paused, notes).
    private func adopt(_ item: NSMenuItem) {
        if let submenu = item.submenu {
            submenu.autoenablesItems = false
            submenu.items.forEach(adopt)
            item.isEnabled = true
            return
        }
        guard !item.isSeparatorItem else { return }
        guard let action = item.action else {
            item.isEnabled = false
            return
        }
        item.representedObject = PanelMenuChoice(.send(action, item.target), title: item.title)
        item.action = #selector(choose(_:))
        item.target = self
        item.isEnabled = true
    }

    // MARK: Opening

    /// True for exactly ⌘K by the Latin layout; ⇧⌘K stays launcha's row shortcut.
    static func isShortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let flags = event.modifierFlags
        return PanelActions.isMenuShortcut(latin: KeyEquivalent.latin(of: event), command: flags.contains(.command),
                                           shift: flags.contains(.shift), option: flags.contains(.option),
                                           control: flags.contains(.control))
    }

    /// Where the menu opens: under the pointer after a click on the gear; after ⌘K at the gear's
    /// center, as if it were clicked; without a gear near the panel's lower right corner.
    static func anchor(in window: NSWindow?, event: NSEvent?) -> NSPoint {
        if let event, [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp].contains(event.type) {
            return NSEvent.mouseLocation
        }
        guard let window else { return NSEvent.mouseLocation }
        if let gear = gear(in: window) {
            let rect = window.convertToScreen(gear.convert(gear.bounds, to: nil))
            return NSPoint(x: rect.midX, y: rect.midY)
        }
        let frame = window.frame
        return NSPoint(x: max(frame.minX, frame.maxX - 280), y: frame.minY + 56)
    }

    /// The view behind the footer's gear of this window (`PanelFooterGear`), if it shows one.
    static func gear(in window: NSWindow?) -> PanelActionsGearView? {
        func find(_ view: NSView) -> PanelActionsGearView? {
            if let gear = view as? PanelActionsGearView, !gear.isHiddenOrHasHiddenAncestor { return gear }
            for subview in view.subviews {
                if let found = find(subview) { return found }
            }
            return nil
        }
        return window?.contentView.flatMap(find)
    }
}

extension AppModel {
    /// The actions menu of a panel (#99), from its gear or ⌘K: over the open panel, which keeps its
    /// input and selection. Its Settings… opens the panel's page, as ⌘, does.
    /// `chat`: the Chatta window that asks; nil is the one with history.
    func showPanelActions(_ kind: PanelKind, chat: ChattaController? = nil) {
        guard let statusMenu else { return }
        let actions: [PanelMenuAction]
        let window: NSWindow?
        switch kind {
        case .selecta:
            guard leader.isOpen else { return }
            (actions, window) = (leader.panelActions(), leader.actionsWindow)
        case .launcha:
            guard launcha.isOpen, launcha.chrome.shortcutEditor == nil else { return }
            (actions, window) = (launcha.panelActions(), launcha.actionsWindow)
        case .clipbawd:
            guard clipbawdPanel.isOpen else { return }
            (actions, window) = (clipbawdPanel.panelActions(), clipbawdPanel.actionsWindow)
        case .schedule:
            guard schedule.isOpen else { return }
            (actions, window) = (schedule.panelActions(), schedule.panel)
        case .chatta:
            let chat = chat ?? chatta
            (actions, window) = (chat.panelActions(), chat.actionsWindow)
        case .emojja:
            guard emojja.isOpen else { return }
            (actions, window) = (emojja.panelActions(), emojja.actionsWindow)
        case .lingva:
            guard lingva.isOpen else { return }
            (actions, window) = (lingva.panelActions(), lingva.actionsWindow)
        case .windowSwitch:
            guard windowSwitch.isOpen else { return }
            (actions, window) = (windowSwitch.panelActions(), windowSwitch.actionsWindow)
        }
        statusMenu.popUpActions(kind, actions: actions, in: window) { [weak self] in
            self?.openSettingsFromLauncher(page: kind.settingsPage)
        }
    }
}
