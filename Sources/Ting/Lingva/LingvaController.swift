// The Lingva window: a non-activating panel like Emojja's, so the app in front keeps its place and
// ↩ pastes the chosen row into it; ⌘↩ copies the row. The panel follows its content's height with the top edge fixed.
import AppKit
import BobukSystem
import BobukUI
import Combine
import SwiftUI
import TingCore

@MainActor
final class LingvaController {
    let store: LingvaStore
    let model: LingvaModel
    private var panel: BobukPanel?
    private var hosting: NSHostingView<LingvaView>?
    private let presentsWindow: Bool
    private let keyboard: MicroAppKeyboardSending
    private let pasteboard: NSPasteboard
    private var changes: AnyCancellable?
    private var focusToken = 0
    private var showHeader = true
    /// The text a close kept. The model keeps its translation, so a reopened panel asks for nothing again;
    /// when nothing is kept the closed model is empty.
    private var keptSearch = SearchRetention<String>()
    /// A clock that also runs while the Mac sleeps; a fake one in tests.
    var now: () -> ContinuousClock.Instant = { ContinuousClock.now }
    /// The app that was in front at open: ↩ pastes into it (⌘↩ only copies).
    private(set) var target: MicroAppTarget?
    private(set) var isOpen = false

    /// ⌘, in the panel and Open Settings when a key is missing.
    var onOpenSettings: (() -> Void)?
    /// The gear or ⌘K: the actions menu over the panel.
    var onShowActions: (() -> Void)?
    var onToast: ((String) -> Void)?
    /// A paste failed; the text is on the clipboard and the error says why.
    var onPasteError: ((Error) -> Void)?

    /// `configFolder`: config.json's folder, the learn list's default place. Without a window (tests) the
    /// API keys stay in memory, never in the Keychain. `makeEngine`: tests give their own translator.
    init(presentsWindow: Bool = true, configFolder: URL, keyboard: MicroAppKeyboardSending? = nil,
         pasteboard: NSPasteboard = .general,
         makeEngine: @escaping (LingvaSettings, [LingvaLanguage]) -> any LingvaEngine = { $0.translationEngine(languages: $1) }) {
        self.presentsWindow = presentsWindow
        self.pasteboard = pasteboard
        self.keyboard = keyboard ?? MicroAppKeyboard(pasteboard: pasteboard)
        store = LingvaStore(keys: presentsWindow ? LingvaKeychain() : LingvaMemoryKeys(), configFolder: configFolder)
        model = LingvaModel(settings: store, makeEngine: makeEngine)
    }

    /// The window the actions menu opens over.
    var actionsWindow: NSWindow? { panel }

    func configure(_ config: Config) {
        showHeader = config.showPanelHeader
        store.apply(config.lingva)
        keptSearch.duration = .seconds(config.keepSearchFor)
        if !config.lingva.enabled { recover() }
        // Off drops the text of a hidden panel at once, not at the next open.
        if !isOpen, !keptSearch.holdsSearch { model.forget() }
    }

    func toggle() { isOpen ? close(keepSearch: true) : open() }

    /// `text`: fill the field, which translates it. It wins over the text kept by the last close.
    func open(text: String? = nil) {
        if !isOpen {
            let kept = keptSearch.take(at: now())
            if kept == nil || !(text ?? "").isEmpty && text != kept { model.forget() }
            target = MicroAppTarget.frontmost()
            // The key is read before the panel shows: a Keychain prompt takes focus, which would close the
            // panel, and the first translation would read it anyway. Then it stays cached.
            _ = store.apiKey
            isOpen = true
            if presentsWindow { show() }
            // A key saved in Settings, or another engine: what failed before (no key, a refused key) is tried again.
            let failed = model.rows.contains { if case .failed = $0.state { true } else { false } }
            if model.problem != nil || failed { model.translateNow() }
        }
        if let text, !text.isEmpty { model.text = text }
    }

    private func show() {
        LingvaKeyboardLayouts.reload()
        let panel = BobukPanel.onActiveSpace(self.panel, name: "lingva") ?? makePanel()
        focusToken += 1
        render()
        hosting?.layoutSubtreeIfNeeded()
        if let visible = Screens.underPointer?.visibleFrame {
            let width = min(LingvaView.width, visible.width - 40)
            let height = min(hosting?.fittingSize.height ?? 160, visible.height - 40)
            let top = PanelPlacement.top(in: visible, anchor: .upper())
            panel.setFrame(NSRect(x: visible.midX - width / 2, y: top - height, width: width, height: height), display: false)
        }
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        refit()
    }

    /// Hides Lingva and forgets the text with its translation. A focus loss, Lingva's hotkey, the leader and
    /// a switch to another Ting panel pass `keepSearch: true`: the text stays for `Config.keepSearchFor`.
    func close(keepSearch: Bool = false) {
        guard isOpen else { return }
        // First: hiding resigns key, and that focus loss must find Lingva already closed.
        isOpen = false
        if keepSearch { keptSearch.keep(model.text, closedAt: now()) } else { keptSearch.discard() }
        panel?.orderOut(nil)
        if !keptSearch.holdsSearch { model.forget() }
    }

    /// Drops the text kept by an earlier close.
    func forgetSearch() {
        keptSearch.discard()
        if !isOpen { model.forget() }
    }

    /// After sleep or an unlock: closes, and forgets also what a focus loss before it kept.
    func recover() {
        close()
        forgetSearch()
    }

    /// While a menu tracks over the panel, losing key status keeps it open.
    func suspendKeys() { panel?.suspendDismissal() }

    /// The menu is gone: take keys again, or close if another window took focus meanwhile.
    func resumeKeys() { panel?.resumeDismissal() }

    // MARK: Actions

    private var actionState: PanelActions.LingvaState {
        let suggestion = model.layoutFix != nil ? "layout fix" : model.correction != nil ? "correction" : nil
        return PanelActions.LingvaState(hasText: model.selectedText != nil,
                                        suggestion: suggestion, learnEnabled: store.settings.learnEnabled,
                                        canLearn: model.learnEntry != nil, canLookUp: model.lookUpText != nil,
                                        detailsShown: model.detailsOn)
    }

    /// The actions of the panel and its selected row; each runs what its key does.
    func panelActions() -> [PanelMenuAction] {
        PanelMenuAction.list(PanelActions.lingva(actionState)) { [weak self] id in self?.perform(id) }
    }

    private func perform(_ id: PanelActionID) {
        switch id {
        case .copy: deliver(paste: false)
        case .paste: deliver(paste: true)
        case .takeSuggestion: model.takeCorrection()
        case .translateAsTyped: model.translateNow(asTyped: true)
        case .learn: learn()
        case .lookUp: openInDictionary()
        case .toggleDetails: model.detailFlipped.toggle()
        case .scrollDetailsUp: scrollDetail(-1)
        case .scrollDetailsDown: scrollDetail(1)
        case .close: close()
        default: break
        }
    }

    // MARK: Panel

    /// Builds the panel without showing it; tests drive its keys.
    func makePanel() -> BobukPanel {
        let panel = BobukPanel(contentRect: NSRect(x: 0, y: 0, width: LingvaView.width, height: 160), kind: .launcher)
        panel.bindTheme(.ting)
        // Focus loss, Esc and ⌘W close the open panel (not while a menu tracks over it).
        panel.onDismiss = { [weak self] reason in self?.close(keepSearch: reason == .resignedKey) }
        panel.onCommandKey = { [weak self] event, command in self?.commandKey(event, command) ?? false }
        let hosting = NSHostingView(rootView: view())
        panel.contentView = hosting
        self.panel = panel
        self.hosting = hosting
        // Any model or settings change: new content, then the panel follows its height.
        changes = model.objectWillChange.merge(with: store.objectWillChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.render()
                self?.refit()
            }
        return panel
    }

    private func view() -> LingvaView {
        let actions = panelActions()
        return LingvaView(model: model, store: store, focusToken: focusToken, showHeader: showHeader,
                          actions: LingvaViewActions(primary: { [weak self] in self?.returnKey(command: false) },
                                                     close: { [weak self] in self?.close() },
                                                     openSettings: { [weak self] in self?.onOpenSettings?() },
                                                     showActions: { [weak self] in self?.onShowActions?() },
                                                     scrollDetail: { [weak self] in self?.scrollDetail($0) },
                                                     footer: actions.footerCommands))
    }

    private func render() { hosting?.rootView = view() }

    private func refit() {
        guard let panel, let hosting, panel.isVisible else { return }
        hosting.layoutSubtreeIfNeeded()
        let height = hosting.fittingSize.height
        var frame = panel.frame
        let top = frame.maxY
        frame.size.height = height
        frame.origin.y = top - height
        guard frame != panel.frame else { return }
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
    }

    /// ⌘↑ / ⌘↓: the detail pane, the only scroll view of the panel, moves by most of a page.
    private func scrollDetail(_ step: Int) {
        guard let hosting, let scroll = Self.scrollViews(in: hosting).first(where: Self.overflows),
              let document = scroll.documentView else { return }
        let clip = scroll.contentView
        let page = clip.bounds.height * 0.85 * CGFloat(step)
        let limit = max(0, document.frame.height - clip.bounds.height)
        var origin = clip.bounds.origin
        origin.y = min(limit, max(0, origin.y + (document.isFlipped ? page : -page)))
        clip.scroll(to: origin)
        scroll.reflectScrolledClipView(clip)
    }

    private static func overflows(_ scroll: NSScrollView) -> Bool {
        (scroll.documentView?.frame.height ?? 0) > scroll.contentView.bounds.height + 1
    }

    private static func scrollViews(in view: NSView) -> [NSScrollView] {
        view.subviews.flatMap { subview in (subview as? NSScrollView).map { [$0] } ?? scrollViews(in: subview) }
    }

    // MARK: Keys

    private func commandKey(_ event: NSEvent, _ command: EditCommand) -> Bool {
        let latin = KeyEquivalent.latin(of: event)
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if command == .commandReturn {
            returnKey(command: true)
            return true
        }
        if SettingsOpener.isShortcut(latin: latin, flags: event.modifierFlags) {
            if !event.isARepeat { onOpenSettings?() }
            return true
        }
        guard flags == [.command] else { return false }
        switch latin {
        case "k": if !event.isARepeat { onShowActions?() }
        case "l": learn()
        case "d": model.detailFlipped.toggle()
        case "o": openInDictionary()
        default: return false
        }
        return true
    }

    /// ↩ pastes the selected row, ⌘↩ copies it, as in the other panels; while the rows are not ready, translate now.
    private func returnKey(command: Bool) {
        guard model.selectedText != nil, !model.rows.contains(where: { $0.state == .loading }) else {
            model.translateNow()
            return
        }
        deliver(paste: !command)
    }

    private func deliver(paste: Bool) {
        guard let text = model.selectedText else { return }
        let target = self.target
        close()
        guard paste else {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            onToast?("Copied")
            return
        }
        Task { [keyboard, pasteboard, weak self] in
            do {
                try await keyboard.send(.paste(text, keepOnClipboard: false), to: target)
            } catch {
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
                self?.onPasteError?(error)
            }
        }
    }

    private func learn() {
        guard store.settings.learnEnabled, let entry = model.learnEntry else { return }
        store.toggleLearned(entry)
    }

    private func openInDictionary() {
        guard let word = model.lookUpText, !word.isEmpty,
              let url = URL(string: "dict://" + (word.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? word))
        else { return }
        close()
        NSWorkspace.shared.open(url)
    }
}
