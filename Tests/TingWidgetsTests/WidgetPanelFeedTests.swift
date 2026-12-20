import Foundation
import Testing
import TingCore
import TingWidga
@testable import ting_widgets

@Suite struct WidgetPanelFeedTests {
    private let at = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func lineIsOneJSONObjectWithBase64DataAndISODate() throws {
        let item = WidgetPanelData(id: "weather", data: Data("{\"t\":3}".utf8), at: at)
        let line = try item.line()
        #expect(line.last == 10)
        let body = line.dropLast()
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: [String: String]])
        #expect(json.keys.sorted() == ["panelData"])
        #expect(json["panelData"] == ["id": "weather", "data": Data("{\"t\":3}".utf8).base64EncodedString(),
                                      "at": "2027-01-15T08:00:00Z"])
        #expect(WidgetPanelData.decode(line: Data(body)) == item)
        let marker = WidgetPanelData(id: "big", data: nil, tooLarge: true, at: at)
        #expect(WidgetPanelData.decode(line: try marker.line().dropLast()) == marker)
        // Other resident lines are not panel data.
        #expect(WidgetPanelData.decode(line: Data("{\"weather\":\"visible\"}".utf8)) == nil)
        #expect(WidgetPanelData.decode(line: Data("{\"badgeRequest\":\"00000000-0000-0000-0000-000000000001\"}".utf8)) == nil)
    }

    @Test func largestRecordStaysWithinTheStatusLineLimit() throws {
        let data = Data(repeating: 0xff, count: WidgetPanelData.byteLimit)
        let line = try WidgetPanelData(id: String(repeating: "a", count: 64), data: data, at: at).line()
        #expect(line.count <= 65_536)
    }

    @Test func onlyMarkedBlocksAndOnlyChanges() {
        var feed = WidgetPanelFeed()
        #expect(feed.mark(["clock"]) == ["clock"])
        #expect(feed.offer(id: "mail", data: Data("1".utf8), at: at, now: 0) == .skip)
        #expect(feed.offer(id: "clock", data: Data("a".utf8), at: at, now: 0) == .send(.init(id: "clock", data: Data("a".utf8), at: at)))
        #expect(feed.offer(id: "clock", data: Data("a".utf8), at: at + 5, now: 5) == .skip)
        #expect(feed.offer(id: "clock", data: Data("b".utf8), at: at + 6, now: 6) == .send(.init(id: "clock", data: Data("b".utf8), at: at + 6)))
        // A widget that stops being marked forgets its blocks; marking it again sends in full.
        #expect(feed.mark(["mail"]) == ["mail"])
        #expect(feed.offer(id: "clock", data: Data("c".utf8), at: at, now: 10) == .skip)
        #expect(feed.mark(["mail", "clock"]) == ["clock"])
        #expect(feed.offer(id: "clock", data: Data("b".utf8), at: at + 11, now: 11) == .send(.init(id: "clock", data: Data("b".utf8), at: at + 11)))
        feed.reset("clock")
        #expect(feed.offer(id: "clock", data: Data("b".utf8), at: at + 20, now: 20) == .send(.init(id: "clock", data: Data("b".utf8), at: at + 20)))
    }

    @Test func atMostOncePerSecondAndTheLatestWins() {
        var feed = WidgetPanelFeed()
        feed.mark(["cpu"])
        #expect(feed.offer(id: "cpu", data: Data("1".utf8), at: at, now: 100) == .send(.init(id: "cpu", data: Data("1".utf8), at: at)))
        #expect(feed.offer(id: "cpu", data: Data("2".utf8), at: at, now: 100.2) == .wait(until: 101))
        #expect(feed.offer(id: "cpu", data: Data("3".utf8), at: at + 0.5, now: 100.5) == .wait(until: 101))
        #expect(feed.nextDue == 101)
        #expect(feed.due(now: 100.9).isEmpty)
        #expect(feed.due(now: 101) == [.init(id: "cpu", data: Data("3".utf8), at: at + 0.5)])
        #expect(feed.nextDue == nil)
        // Back to the sent value before the hold ends: nothing to send.
        #expect(feed.offer(id: "cpu", data: Data("4".utf8), at: at + 1.2, now: 101.2) == .wait(until: 102))
        #expect(feed.offer(id: "cpu", data: Data("3".utf8), at: at + 1.4, now: 101.4) == .skip)
        #expect(feed.due(now: 102).isEmpty)
    }

    @Test func recordsAboveTheCapBecomeAMarker() {
        var feed = WidgetPanelFeed()
        feed.mark(["log"])
        let big = Data(repeating: 65, count: WidgetPanelData.byteLimit + 1)
        #expect(feed.offer(id: "log", data: big, at: at, now: 0) == .send(.init(id: "log", data: nil, tooLarge: true, at: at)))
        #expect(feed.offer(id: "log", data: big + Data([66]), at: at, now: 5) == .skip)
        let fits = Data(repeating: 65, count: WidgetPanelData.byteLimit)
        #expect(feed.offer(id: "log", data: fits, at: at, now: 6) == .send(.init(id: "log", data: fits, at: at)))
    }

    @Test func unchangedScheduledRecordRefreshesItsAgeOncePerInterval() {
        var feed = WidgetPanelFeed()
        feed.mark(["jobs"])
        let data = Data("ok".utf8)
        #expect(feed.offer(id: "jobs", data: data, at: at, freshness: 60, now: 0) == .send(.init(id: "jobs", data: data, at: at)))
        #expect(feed.offer(id: "jobs", data: data, at: at + 30, freshness: 60, now: 30) == .skip)
        let refresh = WidgetPanelData(id: "jobs", data: nil, at: at + 60)
        #expect(refresh.isRefresh)
        #expect(feed.offer(id: "jobs", data: data, at: at + 60, freshness: 60, now: 60) == .send(refresh))
        #expect(feed.offer(id: "jobs", data: data, at: at + 90, freshness: 60, now: 90) == .skip)
        #expect(feed.offer(id: "jobs", data: Data("failed".utf8), at: at + 91, freshness: 60, now: 91)
                == .send(.init(id: "jobs", data: Data("failed".utf8), at: at + 91)))
    }

    @MainActor @Test func writerFlushesHeldLines() async throws {
        var now: TimeInterval = 0
        var written: [WidgetPanelData] = []
        let writer = WidgetPanelWriter(clock: { now }) { written += $0 }
        writer.mark(["clock"])
        let source = WidgetDefinition.Source(micro: "", system: "clock", interval: 1, decode: .auto)
        writer.offer(id: "clock", data: Data("1".utf8), at: at, source: source)
        now = 0.1
        writer.offer(id: "clock", data: Data("2".utf8), at: at, source: source)
        #expect(written.map(\.data) == [Data("1".utf8)])
        now = 1
        for _ in 0..<100 where written.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(written.map(\.data) == [Data("1".utf8), Data("2".utf8)])
    }
}
