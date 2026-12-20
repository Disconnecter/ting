import Foundation
import Testing
import TingCore
import TingWidga

@Suite struct WidgetPanelsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private let layoutYAML = """
    format: ting.widga.layer/1
    widgets:
      - id: bar
        relativeTo: screen:top
        anchor: top
        selecta: true
        content: [clock, jobs]
      - id: side
        relativeTo: widget:bar:bottom
        anchor: top
        axis: vertical
        gap: 4
        selecta: true
        launcha: true
        desktop: false
        content: [jobs]
      - id: mail
        relativeTo: screen:bottom
        anchor: bottom
        launcha: true
        content: [badge]
      - id: plain
        relativeTo: screen:left
        anchor: left
        content: [secret]
    """

    private func block(_ id: String, source: String, rules: Bool = false) throws -> WidgetDefinition {
        try WidgetDefinition.parse("""
        format: ting.widga.block/1
        id: \(id)
        description: Test
        source:
        \(source)
        view:
          text: "{value}"
        \(rules ? "  rules:\n    - when:\n        value: ok\n      style: hidden" : "")
        """)
    }

    private func input(states: [String: WidgetRuntimeState] = [:], cache: [String: WidgetPanelEntry] = [:],
                       disabled: Set<String> = [], suppressed: Set<String> = [], stopped: Bool = false) throws -> WidgetPanels.Input {
        let definitions = [
            "clock": try block("clock", source: "  system: clock"),
            "jobs": try block("jobs", source: "  micro: job-status\n  interval: 1m", rules: true),
            "badge": try block("badge", source: "  system: badges\n  bundleID: com.apple.mail"),
            "secret": try block("secret", source: "  micro: secret\n  mode: stream"),
        ]
        return WidgetPanels.Input(layout: try WidgetLayout.parse(layoutYAML), definitions: definitions, disabled: disabled,
                                  suppressedFailures: suppressed, states: states, cache: cache, stopped: stopped, now: now)
    }

    private func entry(_ id: String, _ value: String, age: TimeInterval = 0, previousRun: Bool = false,
                       in input: WidgetPanels.Input) throws -> WidgetPanelEntry {
        let data = Data("{\"value\":\"\(value)\"}".utf8)
        return WidgetPanelEntry(data: data, snapshot: try WidgetSnapshot(widget: #require(input.definitions[id]), data: data),
                                at: now - age, previousRun: previousRun)
    }

    @Test func layoutParsesSelectaAndDesktop() throws {
        let layout = try WidgetLayout.parse(layoutYAML)
        let side = try #require(layout.widgets.first { $0.id == "side" })
        #expect(side.selecta && side.launcha && !side.desktop)
        let bar = try #require(layout.widgets.first)
        #expect(bar.selecta && !bar.launcha && bar.desktop)
        #expect(layout.selectaIDs(disabled: []) == ["bar", "side"])
        #expect(layout.selectaIDs(disabled: ["bar"]).isEmpty)
        #expect(layout.panelBlocks(disabled: []) == ["clock", "jobs", "badge"])
        #expect(layout.panelBlocks(disabled: ["bar", "mail"]).isEmpty)
        // desktop: false keeps the widget enabled (its sources run) but off the desktop.
        let selection = WidgetLayout.Selection(layout.widgets, disabled: [])
        #expect(selection.widgets.contains("side") && selection.blocks.contains("jobs"))
        #expect(!selection.visible.contains("side") && selection.visible.contains("bar"))
        #expect(layout.panelWarnings.isEmpty)
        for bad in ["selecta: yes", "desktop: 0"] {
            #expect(throws: YAMLError.self) {
                try WidgetLayout.parse(layoutYAML.replacingOccurrences(of: "selecta: true\n    content: [clock", with: bad + "\n    content: [clock"))
            }
        }
    }

    @Test func unknownWidgetKeyNamesTheKnownOnes() {
        do {
            _ = try WidgetLayout.parse(layoutYAML.replacingOccurrences(of: "selecta: true\n    content: [clock", with: "pinned: true\n    content: [clock"))
            Issue.record("Expected an unknown key error")
        } catch let error as YAMLError {
            #expect(error.message.contains("layout.widgets[0].pinned: unknown key"))
            #expect(error.message.contains("selecta, desktop"))
            #expect(error.message.contains("newer Ting"))
        } catch { Issue.record("Unexpected \(error)") }
    }

    @Test func selectaKeepsFourRowsAndWarns() throws {
        let rows = (0..<6).map { "  - id: w\($0)\n    relativeTo: screen:top\n    anchor: top\n    selecta: true\n    content: [clock]\n" }
        let layout = try WidgetLayout.parse("format: ting.widga.layer/1\nwidgets:\n" + rows.joined()
            + "  - id: lost\n    relativeTo: screen:top\n    anchor: top\n    desktop: false\n    content: [clock]\n")
        #expect(layout.selectaIDs(disabled: []) == ["w0", "w1", "w2", "w3"])
        #expect(layout.selectaIDs(disabled: ["w0"]) == ["w1", "w2", "w3", "w4"])
        #expect(layout.selectaOverflow == ["w4", "w5"])
        #expect(layout.panelWarnings.count == 2)
        #expect(layout.panelWarnings[0].contains("Not shown: w4, w5"))
        #expect(layout.panelWarnings[1].contains("lost has desktop: false"))
    }

    @Test func liveRowsAndWaiting() throws {
        var input = try input()
        var rows = WidgetPanels.selectaRows(input)
        #expect(rows.map(\.id) == ["bar", "side"])
        let quiet = rows.allSatisfy { $0.isWaiting && !$0.isSelectable && !$0.isStale }
        #expect(quiet)
        input.cache = ["clock": try entry("clock", "10:15:00", in: input), "jobs": try entry("jobs", "failed", in: input)]
        input.states = ["clock": .visible, "jobs": .visible]
        rows = WidgetPanels.selectaRows(input)
        #expect(rows[0].blocks.map { $0.snapshot?.text } == ["10:15:00", "failed"])
        #expect(rows[1].vertical && rows[1].gap == 4)
        #expect(!rows[0].isStale && rows[0].age == nil && !rows[0].hasFailure)
        // The Launcha preview of a widget is the same row.
        #expect(WidgetPanels.launchaPreviews(input)["side"] == rows[1])
        #expect(WidgetPanels.launchaPreviews(input).keys.sorted() == ["mail", "side"])
    }

    @Test func approvalAndAccessibilityLock() throws {
        var input = try input(states: ["jobs": .needsApproval, "badge": .accessibilityRequired])
        input.cache = ["jobs": try entry("jobs", "failed", in: input)]
        let rows = WidgetPanels.selectaRows(input)
        #expect(rows.map(\.lock) == [.approval(micro: "job-status"), .approval(micro: "job-status")])
        #expect(rows.filter(\.isSelectable).count == 2)
        #expect(rows[0].message == "Needs approval: job-status")
        #expect(WidgetPanels.launchaPreviews(input)["mail"]?.lock == .accessibility)
        input.suppressedFailures = ["badge"]
        #expect(WidgetPanels.launchaPreviews(input)["mail"]?.lock == nil)
    }

    @Test func failingBlockKeepsLastGoodDataDimmedWithAge() throws {
        var input = try input(states: ["clock": .visible, "jobs": .timeout])
        input.cache = ["clock": try entry("clock", "10:15:00", in: input), "jobs": try entry("jobs", "failed", age: 720, in: input)]
        let row = try #require(WidgetPanels.selectaRows(input).first)
        #expect(row.isStale && row.hasFailure && row.age == 720)
        #expect(WidgetPanels.ageText(720) == "12 min ago")
        #expect(row.blocks[1].snapshot?.text == "failed" && row.blocks[1].failure == .timeout)
        // Errors off for the block: no failure marks, as on the desktop. (Age by time still counts.)
        input.suppressedFailures = ["jobs"]
        input.cache["jobs"] = try entry("jobs", "failed", age: 30, in: input)
        let quiet = try #require(WidgetPanels.selectaRows(input).first)
        #expect(!quiet.isStale && !quiet.hasFailure)
        // A failure without data shows the failure itself.
        input.suppressedFailures = []
        input.cache = [:]
        let empty = try #require(WidgetPanels.selectaRows(input).first)
        #expect(empty.blocks[1].failure == .timeout && empty.blocks[1].snapshot == nil && !empty.isStale && !empty.isWaiting)
    }

    @Test func ageShowsOnlyWhenDataMayBeOld() throws {
        var input = try input(states: ["clock": .visible, "jobs": .visible])
        // A scheduled source (1m) is stale past two intervals; the clock never is.
        input.cache = ["clock": try entry("clock", "1", age: 3600, in: input), "jobs": try entry("jobs", "bad", age: 119, in: input)]
        #expect(WidgetPanels.selectaRows(input)[0].isStale == false)
        input.cache["jobs"] = try entry("jobs", "bad", age: 121, in: input)
        #expect(WidgetPanels.selectaRows(input)[0].age == 121)
        // After a resident restart, old data is dimmed until the first new record.
        input.cache = ["clock": try entry("clock", "1", age: 4, previousRun: true, in: input)]
        input.states = [:]
        #expect(WidgetPanels.selectaRows(input)[0].isStale)
        #expect(WidgetPanels.ageText(4) == "4 s ago" && WidgetPanels.ageText(7200) == "2 h ago")
    }

    @Test func hiddenByStyleDisabledStoppedAndOff() throws {
        var input = try input(states: ["jobs": .hiddenByStyle])
        input.cache = ["jobs": try entry("jobs", "ok", in: input)]
        // `side` shows only jobs, which its rule hides: no row. `bar` still has the clock.
        #expect(WidgetPanels.selectaRows(input).map(\.id) == ["bar"])
        input.disabled = ["bar"]
        #expect(WidgetPanels.selectaRows(input).isEmpty)
        input.disabled = []
        input.stopped = true
        #expect(WidgetPanels.selectaRows(input).map(\.lock) == [.stopped])
        #expect(WidgetPanels.launchaPreviews(input).isEmpty)
    }

    @Test func cacheKeepsLastGoodRecord() throws {
        let input = try input()
        let good = try entry("clock", "1", in: input)
        let next = WidgetPanelData(id: "clock", data: Data("{\"value\":\"2\"}".utf8), at: now + 1)
        let bound = try WidgetSnapshot(widget: #require(input.definitions["clock"]), data: #require(next.data))
        #expect(WidgetPanelEntry.merge(good, next, snapshot: bound)?.snapshot?.text == "2")
        // A record Ting cannot bind keeps the last good one.
        #expect(WidgetPanelEntry.merge(good, next, snapshot: nil) == good)
        // A refresh moves only the time and ends the previous-run dimming.
        var old = good
        old.previousRun = true
        let refreshed = WidgetPanelEntry.merge(old, .init(id: "clock", data: nil, at: now + 9), snapshot: nil)
        #expect(refreshed?.at == now + 9 && refreshed?.previousRun == false && refreshed?.snapshot == good.snapshot)
        #expect(WidgetPanelEntry.merge(nil, .init(id: "clock", data: nil, at: now), snapshot: nil) == nil)
        let marker = WidgetPanelEntry.merge(good, .init(id: "clock", data: nil, tooLarge: true, at: now), snapshot: nil)
        #expect(marker?.tooLarge == true && marker?.snapshot == nil)
        // New definitions bind the cached data again.
        let louder = try WidgetDefinition.parse("""
        format: ting.widga.block/1
        id: clock
        description: Test
        source:
          system: clock
        view:
          text: "Now {value}"
        """)
        #expect(WidgetPanelEntry.rebind(["clock": good], definitions: ["clock": louder])["clock"]?.snapshot?.text == "Now 1")
    }
}
