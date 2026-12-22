// App Gallery: a launcha-style panel with the curated micro-apps. ↩ installs the selected one, or runs
// it when it is already in the micro-app folder. Installing never runs or approves a micro-app: the
// first run shows its code and asks, as for any new file.
import AppKit
import SwiftUI
import TingCore
import BobukUI
import BobukSystem

/// Where the panel reads the gallery. Tests give their own, so none of them uses the network.
@MainActor
struct GalleryClient {
    var index: () async throws -> MicroAppGallery
    /// Downloads and checks one file; the number is the longest allowed `timeout`.
    var review: (MicroAppGallery.Listing, Int) async throws -> MicroAppGallerySource.Review

    static let offline = GalleryClient(index: { throw URLError(.notConnectedToInternet) },
                                       review: { _, _ in throw URLError(.notConnectedToInternet) })
}

/// What the App Gallery panel shows.
@MainActor
@Observable
final class GalleryState {
    var query = "" {
        didSet { if query != oldValue { selection = rows.isEmpty ? nil : 0 } }
    }
    /// Kept after the panel closes: the catalog of a release never changes.
    var gallery: MicroAppGallery? {
        didSet { selection = rows.isEmpty ? nil : 0 }
    }
    var selection: Int?
    var loadError: String?
    /// The micro-app that is being installed.
    var installing: String?
    /// Why the last install of a micro-app failed, by its ID.
    var installErrors: [String: String] = [:]
    var isOpen = false
    var showHeader = true

    var rows: [MicroAppGallery.Listing] { gallery?.matching(query) ?? [] }
    var selected: MicroAppGallery.Listing? {
        let rows = rows
        return selection.flatMap { rows.indices.contains($0) ? rows[$0] : nil }
    }

    func move(by delta: Int) {
        let count = rows.count
        guard count > 0 else { return }
        selection = PickerSelection.move(selection, by: delta, count: count) ?? 0
    }
}

/// Shows and hides the App Gallery panel, loads the catalog and installs.
@MainActor
final class GalleryController: NSObject {
    enum Status: Equatable {
        case available, installing, installed
        /// The micro-app needs this newer Ting.
        case needs(String)
    }

    /// The card's width at the standard text size; `textScale` widens it.
    static let cardWidth: CGFloat = 760

    let state = GalleryState()
    let tingVersion: String
    private let client: GalleryClient
    private let presentsWindow: Bool
    private var panel: WindowSwitchPanel?
    private var loading: Task<Void, Never>?
    private var installation: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var maxTimeLimit = MicroAppChecker.maxTimeLimit

    /// True when the micro-app folder has this ID or file name.
    var isLocal: (MicroAppGallery.Listing) -> Bool = { _ in false }
    /// Writes the checked file to the micro-app folder.
    var onInstall: ((MicroAppGallerySource.Review) throws -> Void)?
    /// Starts an installed micro-app; the panel is closed by then.
    var onRun: ((MicroAppGallery.Listing) -> Void)?
    var onOpenURL: ((URL) -> Void)?
    /// ⌘, in the panel.
    var onOpenSettings: (() -> Void)?

    var isOpen: Bool { state.isOpen }

    init(client: GalleryClient, tingVersion: String, presentsWindow: Bool = true) {
        self.client = client
        self.tingVersion = tingVersion
        self.presentsWindow = presentsWindow
        super.init()
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            })
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            })
    }

    func configure(_ config: Config) {
        state.showHeader = config.showPanelHeader
        maxTimeLimit = config.microApps.maxTimeout
    }

    func open() {
        guard !isOpen else { return }
        state.query = ""
        state.selection = state.rows.isEmpty ? nil : 0
        state.installErrors = [:]
        state.isOpen = true
        if presentsWindow { show() }
        if state.gallery == nil { load() }
    }

    /// Stops a download that did not finish; nothing is installed after the panel is gone.
    func close() {
        guard isOpen else { return }
        state.isOpen = false
        loading?.cancel()
        installation?.cancel()
        state.installing = nil
        panel?.orderOut(nil)
    }

    func status(_ listing: MicroAppGallery.Listing) -> Status {
        if state.installing == listing.id { return .installing }
        if isLocal(listing) { return .installed }
        return listing.supports(tingVersion: tingVersion) ? .available : .needs(listing.minimumTingVersion)
    }

    /// ↩ or a double click: installs, runs what is installed, or loads the catalog again after an error.
    /// Tests await the returned task.
    @discardableResult
    func submit() -> Task<Void, Never>? {
        guard isOpen else { return nil }
        guard state.gallery != nil else { return state.loadError == nil ? nil : load() }
        guard state.installing == nil, let listing = state.selected else { return nil }
        switch status(listing) {
        case .available:
            return install(listing)
        case .installed:
            close()
            onRun?(listing)
        case .installing, .needs:
            break
        }
        return nil
    }

    /// ⌘↩: the exact file of this release on GitHub.
    func showCode() {
        guard isOpen, let listing = state.selected,
              let folder = MicroAppGallerySource.webURL(tingVersion: tingVersion) else { return }
        close()
        onOpenURL?(folder.appendingPathComponent(listing.fileName))
    }

    @discardableResult
    private func load() -> Task<Void, Never> {
        loading?.cancel()
        state.loadError = nil
        let task = Task { [weak self, client] in
            do {
                let gallery = try await client.index()
                guard !Task.isCancelled else { return }
                self?.state.gallery = gallery
            } catch {
                guard !Task.isCancelled else { return }
                self?.state.loadError = "Could not load the gallery: \(error.localizedDescription)"
            }
        }
        loading = task
        return task
    }

    private func install(_ listing: MicroAppGallery.Listing) -> Task<Void, Never> {
        state.installing = listing.id
        state.installErrors[listing.id] = nil
        let task = Task { [weak self, client, maxTimeLimit] in
            do {
                let review = try await client.review(listing, maxTimeLimit)
                guard !Task.isCancelled, let self else { return }
                try self.onInstall?(review)
            } catch {
                guard !Task.isCancelled else { return }
                self?.state.installErrors[listing.id] = "Could not install: \(error.localizedDescription)"
            }
            self?.state.installing = nil
        }
        installation = task
        return task
    }

    private func show() {
        let panel = BobukPanel.onActiveSpace(self.panel, name: "app gallery") ?? makePanel()
        place(panel, in: Screens.underPointer?.visibleFrame)
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        // `PickerSearchField` takes no focus by itself: give it the keyboard once it is in the window.
        DispatchQueue.main.async {
            guard let field = Self.searchField(in: panel.contentView) else { return }
            panel.makeFirstResponder(field)
        }
    }

    private static func searchField(in view: NSView?) -> NSSearchField? {
        guard let view else { return nil }
        if let field = view as? NSSearchField { return field }
        return view.subviews.lazy.compactMap { searchField(in: $0) }.first
    }

    private func place(_ panel: NSPanel, in visible: NSRect?) {
        guard let visible else { return }
        let top = PanelPlacement.top(in: visible, anchor: .upper())
        let scale = PanelTextScale.ting.value
        let height = max(240, min(600 * scale, top - visible.minY - 20))
        let width = min(Self.cardWidth * scale + 60, visible.width)
        panel.setFrame(NSRect(x: visible.midX - width / 2, y: top - height, width: width, height: height), display: false)
    }

    /// Builds the panel without showing it; tests drive its keys.
    func makePanel() -> WindowSwitchPanel {
        let panel = WindowSwitchPanel()
        panel.bindTheme(.ting)
        panel.onDismiss = { [weak self] _ in self?.close() }
        panel.onMove = { [weak self] delta in self?.state.move(by: delta) }
        panel.onSubmit = { [weak self] in self?.submit() }
        panel.onCommandSubmit = { [weak self] in self?.showCode() }
        panel.onOpenSettings = { [weak self] in self?.onOpenSettings?() }
        panel.onTextZoom = { [weak self, weak panel] steps in
            PanelTextScale.ting.zoom(steps)
            if let self, let panel { self.place(panel, in: panel.screen?.visibleFrame) }
        }
        let hosting = NSHostingView(rootView: GalleryView(controller: self))
        hosting.sizingOptions = []
        panel.contentView = hosting
        self.panel = panel
        return panel
    }

    /// While a menu tracks over the panel, losing key status keeps it open.
    func suspendKeys() { panel?.suspendDismissal() }

    /// The menu is gone: take keys again, or close if another window took focus meanwhile.
    func resumeKeys() { panel?.resumeDismissal() }
}
