import Foundation
import TingWidga

/// Decides which `panelData` lines the resident writes for Ting's panels: only marked blocks,
/// only changes, at most one line per block per `interval` (the latest record wins), and a
/// size marker instead of a record above `WidgetPanelData.byteLimit`.
struct WidgetPanelFeed {
    enum Decision: Equatable {
        case send(WidgetPanelData)
        /// Held until the monotonic time `until`; collect it with `due(now:)`.
        case wait(until: TimeInterval)
        case skip
    }

    private struct Sent {
        let data: Data?
        let tooLarge: Bool
        let at: Date
        let time: TimeInterval
    }

    var interval: TimeInterval = 1
    private(set) var marked: Set<String> = []
    private var sent: [String: Sent] = [:]
    private var pending: [String: WidgetPanelData] = [:]

    /// Sets the marked blocks and forgets the others. Returns the newly marked ones, whose
    /// latest record the caller offers again.
    @discardableResult
    mutating func mark(_ ids: Set<String>) -> Set<String> {
        let added = ids.subtracting(marked)
        marked = ids
        sent = sent.filter { ids.contains($0.key) }
        pending = pending.filter { ids.contains($0.key) }
        return added
    }

    /// Forgets what a block sent, so its next record goes out in full (e.g. after it was disabled).
    mutating func reset(_ id: String) {
        sent.removeValue(forKey: id)
        pending.removeValue(forKey: id)
    }

    /// `now` is a monotonic clock in seconds; `at` the wall time of the record. `freshness` is the
    /// interval of a scheduled source: an unchanged record refreshes the age at most that often.
    mutating func offer(id: String, data: Data, at: Date, freshness: TimeInterval? = nil, now: TimeInterval) -> Decision {
        guard marked.contains(id) else { return .skip }
        let tooLarge = data.count > WidgetPanelData.byteLimit
        let payload = tooLarge ? nil : data
        var item = WidgetPanelData(id: id, data: payload, tooLarge: tooLarge, at: at)
        if let last = sent[id], last.data == payload, last.tooLarge == tooLarge {
            pending.removeValue(forKey: id)
            guard let freshness, at.timeIntervalSince(last.at) >= freshness else { return .skip }
            item = WidgetPanelData(id: id, data: nil, at: at)
        }
        if let last = sent[id], now - last.time < interval {
            pending[id] = item
            return .wait(until: last.time + interval)
        }
        record(item, now: now)
        return .send(item)
    }

    /// Held lines whose time has come.
    mutating func due(now: TimeInterval) -> [WidgetPanelData] {
        var ready: [WidgetPanelData] = []
        for (id, item) in pending.sorted(by: { $0.key < $1.key }) where now - (sent[id]?.time ?? -.infinity) >= interval {
            pending.removeValue(forKey: id)
            record(item, now: now)
            ready.append(item)
        }
        return ready
    }

    /// The earliest time a held line becomes due.
    var nextDue: TimeInterval? {
        pending.keys.compactMap { sent[$0].map { $0.time + interval } }.min()
    }

    private mutating func record(_ item: WidgetPanelData, now: TimeInterval) {
        let data = item.isRefresh ? sent[item.id]?.data : item.data
        sent[item.id] = Sent(data: data, tooLarge: item.tooLarge, at: item.at, time: now)
    }
}

/// Runs a `WidgetPanelFeed` on the main thread and flushes held lines when they are due.
@MainActor final class WidgetPanelWriter {
    private var feed = WidgetPanelFeed()
    private var flush: DispatchWorkItem?
    private let write: ([WidgetPanelData]) -> Void
    private let clock: () -> TimeInterval

    init(clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         write: @escaping ([WidgetPanelData]) -> Void) {
        self.clock = clock
        self.write = write
    }

    var marked: Set<String> { feed.marked }

    /// Returns the newly marked blocks.
    @discardableResult
    func mark(_ ids: Set<String>) -> Set<String> { feed.mark(ids) }

    func reset(_ id: String) { feed.reset(id) }

    func offer(id: String, data: Data, at: Date, source: WidgetDefinition.Source) {
        // Only a scheduled micro-app shows its age by time; see `WidgetPanels.isOverdue`.
        let freshness = source.isStream || source.system != nil ? nil : source.interval
        switch feed.offer(id: id, data: data, at: at, freshness: freshness, now: clock()) {
        case .send(let item): write([item])
        case .wait: schedule()
        case .skip: break
        }
    }

    private func schedule() {
        guard flush == nil, let due = feed.nextDue else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.flush = nil
                let ready = self.feed.due(now: self.clock())
                if !ready.isEmpty { self.write(ready) }
                self.schedule()
            }
        }
        flush = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, due - clock()), execute: work)
    }
}
