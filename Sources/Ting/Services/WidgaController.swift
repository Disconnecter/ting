import Foundation
import Observation
import TingCore
import TingWidga

/// The settings model owns desired state. The resident owns the active subscriptions.
@MainActor final class WidgaController {
    private(set) lazy var resident = makeResident()
    private let model: AppModel
    private let helper: URL?
    private var applied: WidgaSettings?
    private var editing = false
    private var hidden = Set<String>()
    private var revision: Int?
    private var approvals: MicroAppApprovals?
    private var retry: Task<Void, Never>?
    private var failures: [ContinuousClock.Instant] = []
    private var waitingForStop = false
    /// What the panel cache was last fitted to: the catalog revision and the switches.
    private var panelScope: (revision: Int, disabled: Set<String>)?
    private var panelTask: Task<Void, Never>?

    init(model: AppModel, helper: URL? = nil) {
        self.model = model
        self.helper = helper
        observe()
    }

    private func observe() {
        withObservationTracking {
            sync()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    private func makeResident() -> WidgetResident {
        let resident = WidgetResident()
        resident.badgeIDs = { [weak model] in
            guard let model, model.config.widga.enabled, let catalog = model.widgaCatalog else { return [] }
            let active = WidgetLayout.Selection(catalog.layout?.widgets ?? [], disabled: Set(model.config.widga.disabled))
            return Set(catalog.entries.compactMap { entry in
                guard entry.isPlaced, let widget = entry.definition,
                      active.blocks.contains(widget.id) else { return nil }
                return widget.source.bundleID
            })
        }
        model.retryWidget = { [weak resident] id in resident?.send(.retry(id: id)) }
        resident.onStatus = { [weak model] states in model?.widgaStates = states }
        resident.onPanelData = { [weak model] item, snapshot in
            guard let model else { return }
            let old = model.widgaPanelData[item.id]
            if let next = WidgetPanelEntry.merge(old, item, snapshot: snapshot), next != old {
                model.widgaPanelData[item.id] = next
            }
        }
        resident.onExit = { [weak self] intentional in
            guard let self else { return }
            self.model.widgaStates = [:]
            // Keep the panel data: dimmed until a new resident sends fresh records.
            self.model.widgaPanelData = self.model.widgaPanelData.mapValues {
                var entry = $0
                entry.previousRun = true
                return entry
            }
            if intentional {
                if self.waitingForStop { self.sync() }
            } else {
                self.recover()
            }
        }
        return resident
    }

    func shutdown() {
        waitingForStop = false
        retry?.cancel()
        if applied != nil { resident.stop() }
    }

    private func recover() {
        guard model.config.widga.enabled else { return }
        let now = ContinuousClock.now
        failures.removeAll { $0.duration(to: now) > .seconds(60) }
        guard failures.count < 3 else {
            model.widgaStopped = true
            NSLog("Widga stopped after repeated failures. Reload Widga to retry.")
            return
        }
        let delay = 1 << failures.count
        failures.append(now)
        retry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.retry = nil
            self?.sync(retrying: true)
        }
    }

    /// After a reload or a switch: bind panel records with the current definitions and drop the
    /// blocks no panel shows any more. Deferred, so the observed `sync` never reads the cache.
    private func fitPanelData(_ catalog: WidgetCatalog) {
        let scope = (revision: model.widgaRevision, disabled: Set(model.config.widga.disabled))
        guard panelScope?.revision != scope.revision || panelScope?.disabled != scope.disabled else { return }
        let catalogChanged = panelScope?.revision != scope.revision
        panelScope = scope
        let definitions = Dictionary(catalog.entries.compactMap { entry in
            entry.isPlaced ? entry.definition.map { ($0.id, $0) } : nil
        }, uniquingKeysWith: { first, _ in first })
        resident.panelDefinitions.set(definitions)
        let marked = catalog.layout?.panelBlocks(disabled: scope.disabled) ?? []
        panelTask?.cancel()
        panelTask = Task { [weak model] in
            guard let model, !Task.isCancelled else { return }
            let kept = model.widgaPanelData.filter { marked.contains($0.key) }
            if kept.count != model.widgaPanelData.count { model.widgaPanelData = kept }
            guard catalogChanged, !kept.isEmpty else { return }
            let rebound = await Task.detached(priority: .utility) {
                WidgetPanelEntry.rebind(kept, definitions: definitions)
            }.value
            guard !Task.isCancelled else { return }
            // A record that arrived meanwhile is newer than the rebound copy.
            for (id, entry) in rebound where model.widgaPanelData[id]?.at == entry.at && model.widgaPanelData[id] != entry {
                model.widgaPanelData[id] = entry
            }
        }
    }

    private func restartWithCurrentSettings() {
        waitingForStop = true
        applied = nil
        resident.stop()
    }

    private func sync(retrying: Bool = false) {
        let settings = model.config.widga
        waitingForStop = false
        guard model.hasActiveWidgaBlocks, let catalog = model.widgaCatalog else {
            guard applied != nil else { return }
            shutdown()
            retry = nil
            failures = []
            applied = nil
            revision = nil
            model.setWidgaEditing(false)
            model.widgaStates = [:]
            model.widgaStopped = false
            panelTask?.cancel()
            panelScope = nil
            model.widgaPanelData = [:]
            return
        }
        fitPanelData(catalog)
        let nextRevision = model.widgaRevision
        let nextApprovals = model.microApprovals
        let nextEditing = model.widgaEditing
        let nextHidden = model.hiddenWidgetIDs
        if resident.isStopping { waitingForStop = true; return }
        if resident.isRunning {
            let reload = revision != nextRevision
            guard hidden == nextHidden || resident.send(.hidden(ids: nextHidden)),
                  applied == settings || resident.send(.disabled(ids: Set(settings.disabled), suppressedFailures: Set(settings.suppressedFailures))),
                  editing == nextEditing || resident.send(.editing(enabled: nextEditing)),
                  reload ? resident.send(.reload(maxTimeout: model.config.microApps.maxTimeout, retryBuilds: model.retryWidgaBuilds))
                         : (approvals == nextApprovals || resident.send(.refreshApprovals)) else {
                restartWithCurrentSettings()
                return
            }
            hidden = nextHidden
            applied = settings
            editing = nextEditing
            if reload {
                model.widgaStates = [:]
                model.retryWidgaBuilds = false
                revision = nextRevision
            }
            approvals = nextApprovals
            return
        }
        guard retry == nil else { return }
        if !retrying && revision == nextRevision && applied == settings { return }
        if revision != nextRevision { failures = [] }
        revision = nextRevision
        approvals = nextApprovals
        applied = settings
        model.widgaStopped = false
        do {
            guard let helper = helper ?? WidgetResident.executable else { throw CocoaError(.fileNoSuchFile) }
            try resident.start(helper: helper, widgets: catalog.folder, micro: model.microStore.folderURL,
                               maxTimeout: model.config.microApps.maxTimeout, disabled: Set(settings.disabled),
                               suppressedFailures: Set(settings.suppressedFailures), hidden: nextHidden,
                               approvals: model.microApprovalsURL)
            hidden = nextHidden
            model.retryWidgaBuilds = false
            editing = nextEditing
            if editing && !resident.send(.editing(enabled: true)) { restartWithCurrentSettings() }
        } catch {
            NSLog("Could not start Widga: %@", error.localizedDescription)
            recover()
        }
    }
}
