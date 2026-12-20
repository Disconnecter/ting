import Foundation
import Observation
import TingCore
import TingWidga

/// Feeds Selecta and Launcha with widget rows built from Ting's memory, only while one of them
/// is open. A closed panel is not redrawn; opening one never waits for the resident.
@MainActor final class WidgaPanels {
    private weak var model: AppModel?
    private var selectaOpen = false
    private var launchaOpen = false
    private var tracking = false
    var onSelectaRows: ([WidgetPanelRow]) -> Void = { _ in }
    var onLaunchaPreviews: ([String: WidgetPanelRow]) -> Void = { _ in }

    init(model: AppModel) {
        self.model = model
    }

    func setSelectaOpen(_ open: Bool) {
        selectaOpen = open
        if open { refresh() }
    }

    func setLaunchaOpen(_ open: Bool) {
        launchaOpen = open
        if open { refresh() }
    }

    /// Rows of the current state. Reading it inside observation tracking subscribes to the cache,
    /// the states, the catalog and the settings.
    static func input(_ model: AppModel, now: Date = Date()) -> WidgetPanels.Input? {
        let settings = model.config.widga
        guard settings.enabled, let catalog = model.widgaCatalog, let layout = catalog.layout else { return nil }
        let definitions = Dictionary(catalog.entries.compactMap { entry in
            entry.isPlaced ? entry.definition.map { ($0.id, $0) } : nil
        }, uniquingKeysWith: { first, _ in first })
        return WidgetPanels.Input(layout: layout, definitions: definitions, disabled: Set(settings.disabled),
                                  suppressedFailures: Set(settings.suppressedFailures), states: model.widgaStates,
                                  cache: model.widgaPanelData, stopped: model.widgaStopped, now: now)
    }

    private func refresh() {
        guard selectaOpen || launchaOpen, let model else { return }
        let compute = { [selectaOpen, launchaOpen] () -> ([WidgetPanelRow]?, [String: WidgetPanelRow]?) in
            let input = Self.input(model)
            return (selectaOpen ? input.map(WidgetPanels.selectaRows) ?? [] : nil,
                    launchaOpen ? input.map(WidgetPanels.launchaPreviews) ?? [:] : nil)
        }
        let rows: ([WidgetPanelRow]?, [String: WidgetPanelRow]?)
        if tracking {
            rows = compute()
        } else {
            tracking = true
            rows = withObservationTracking(compute) {
                Task { @MainActor [weak self] in
                    self?.tracking = false
                    self?.refresh()
                }
            }
        }
        if let selecta = rows.0 { onSelectaRows(selecta) }
        if let launcha = rows.1 { onLaunchaPreviews(launcha) }
    }
}
