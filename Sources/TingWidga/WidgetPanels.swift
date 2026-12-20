import Foundation

/// One widget as a row of a Ting panel: a Selecta section row or a Launcha preview.
/// Panels only read what the resident already sent. They never run a source.
public struct WidgetPanelRow: Identifiable, Equatable, Sendable {
    /// A row that cannot show data and that Return acts on.
    public enum Lock: Equatable, Sendable {
        /// A block's micro-app is not approved. Return opens its approval.
        case approval(micro: String)
        /// Dock badges need Accessibility. Return asks for it.
        case accessibility
        /// The resident failed three times in a minute. Return reloads Widga.
        case stopped
    }

    public struct Block: Identifiable, Equatable, Sendable {
        public let id: String
        public let definition: WidgetDefinition
        /// Nil until the first record, or when the record does not fit or bind.
        public let snapshot: WidgetSnapshot?
        public let tooLarge: Bool
        /// The failure to mark, unless Errors is off for the block.
        public let failure: WidgetRuntimeState?
    }

    public static let stoppedID = "widga:stopped"

    public let id: String
    public let vertical: Bool
    public let gap: Double
    public let blocks: [Block]
    public let lock: Lock?
    /// The data may be old: a failure, a scheduled source past twice its interval, or a record
    /// from a resident that has exited. The row is dimmed and shows `age`.
    public let isStale: Bool
    /// Seconds since the oldest stale record.
    public let age: TimeInterval?

    /// Only rows with a lock take the selection in Selecta.
    public var isSelectable: Bool { lock != nil }
    public var hasFailure: Bool { blocks.contains { $0.failure != nil } }
    /// No block has a record yet.
    public var isWaiting: Bool { lock == nil && blocks.allSatisfy { $0.snapshot == nil && !$0.tooLarge && $0.failure == nil } }

    public var message: String? {
        switch lock {
        case .approval(let micro): "Needs approval: \(micro)"
        case .accessibility: "Needs Accessibility access"
        case .stopped: "Widga stopped · Reload"
        case nil: nil
        }
    }
}

public enum WidgetPanels {
    /// Everything a panel reads, all from memory.
    public struct Input {
        public var layout: WidgetLayout
        public var definitions: [String: WidgetDefinition]
        public var disabled: Set<String>
        public var suppressedFailures: Set<String>
        public var states: [String: WidgetRuntimeState]
        public var cache: [String: WidgetPanelEntry]
        public var stopped: Bool
        public var now: Date

        public init(layout: WidgetLayout, definitions: [String: WidgetDefinition], disabled: Set<String> = [],
                    suppressedFailures: Set<String> = [], states: [String: WidgetRuntimeState] = [:],
                    cache: [String: WidgetPanelEntry] = [:], stopped: Bool = false, now: Date = Date()) {
            self.layout = layout
            self.definitions = definitions
            self.disabled = disabled
            self.suppressedFailures = suppressedFailures
            self.states = states
            self.cache = cache
            self.stopped = stopped
            self.now = now
        }
    }

    /// The Selecta section: enabled `selecta: true` widgets in layout order, at most four.
    public static func selectaRows(_ input: Input) -> [WidgetPanelRow] {
        let ids = input.layout.selectaIDs(disabled: input.disabled)
        guard !ids.isEmpty else { return [] }
        if input.stopped {
            return [WidgetPanelRow(id: WidgetPanelRow.stoppedID, vertical: false, gap: 0, blocks: [],
                                   lock: .stopped, isStale: false, age: nil)]
        }
        return ids.compactMap { row($0, input) }
    }

    /// Launcha previews by widget ID, for the enabled `launcha: true` widgets.
    public static func launchaPreviews(_ input: Input) -> [String: WidgetPanelRow] {
        guard !input.stopped else { return [:] }
        var previews: [String: WidgetPanelRow] = [:]
        for id in input.layout.launchaIDs(disabled: input.disabled) {
            if let row = row(id, input) { previews[id] = row }
        }
        return previews
    }

    /// Nil when the widget is unknown or every block is hidden by its style.
    static func row(_ id: String, _ input: Input) -> WidgetPanelRow? {
        guard let widget = input.layout.widgets.first(where: { $0.id == id }) else { return nil }
        var blocks: [WidgetPanelRow.Block] = []
        var lock: WidgetPanelRow.Lock?
        var staleSince: Date?
        for blockID in widget.content {
            guard let definition = input.definitions[blockID] else { continue }
            let state = input.states[blockID]
            let entry = input.cache[blockID]
            switch state {
            case .needsApproval:
                lock = lock ?? .approval(micro: definition.source.micro)
            case .accessibilityRequired where !input.suppressedFailures.contains(blockID):
                if lock == nil { lock = .accessibility }
            default: break
            }
            let failure = state.flatMap { state -> WidgetRuntimeState? in
                guard state.failureDetail != nil, state != .accessibilityRequired,
                      !input.suppressedFailures.contains(blockID) else { return nil }
                return state
            }
            let snapshot = entry?.tooLarge == true ? nil : entry?.snapshot
            if let entry, entry.snapshot != nil || entry.tooLarge,
               failure != nil || entry.previousRun || isOverdue(definition.source, at: entry.at, now: input.now) {
                staleSince = min(staleSince ?? entry.at, entry.at)
            }
            blocks.append(.init(id: blockID, definition: definition, snapshot: snapshot,
                                tooLarge: entry?.tooLarge == true, failure: failure))
        }
        if lock == nil, !blocks.isEmpty, blocks.allSatisfy({ $0.snapshot?.style.hidden == true }) { return nil }
        if lock == nil, blocks.isEmpty { return nil }
        let stale = lock == nil && staleSince != nil
        return WidgetPanelRow(id: id, vertical: widget.vertical, gap: widget.gap, blocks: blocks, lock: lock,
                              isStale: stale, age: stale ? staleSince.map { max(0, input.now.timeIntervalSince($0)) } : nil)
    }

    /// Only a scheduled micro-app goes stale by time. A quiet stream, the clock, badges and
    /// one-shot runs are normal.
    static func isOverdue(_ source: WidgetDefinition.Source, at: Date, now: Date) -> Bool {
        guard !source.isStream, source.system == nil, let interval = source.interval else { return false }
        return now.timeIntervalSince(at) > 2 * interval
    }

    /// "12 min ago", in the style of the Selecta meeting rows.
    public static func ageText(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded(.down))
        switch s {
        case ..<60: return "\(max(s, 0)) s ago"
        case ..<3600: return "\(s / 60) min ago"
        case ..<86400: return "\(s / 3600) h ago"
        default: return "\(s / 86400) d ago"
        }
    }
}
