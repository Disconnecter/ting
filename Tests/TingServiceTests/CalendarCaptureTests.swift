@testable import TingRuntime
import Foundation
import TingCore
import XCTest

final class CalendarCaptureTests: XCTestCase {
    private func fixture() async throws -> (MicroApp, MicroAppRunner, URL) {
        guard await MicroAppRunner.hasCommandLineTools() else {
            throw XCTSkip("python3 needs the Command Line Tools")
        }
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/micro-apps/prototypes/calendar-capture.yaml")
        let yaml = try String(contentsOf: source, encoding: .utf8)
        // Pin the zone and clock. The local date should be a day behind UTC at this instant.
        let fixedTime = yaml.replacingOccurrences(of: "\"/etc/localtime\"",
                                                  with: "\"/usr/share/zoneinfo/America/New_York\"")
            .replacingOccurrences(of: "datetime.now(zone)",
                                  with: "datetime.fromisoformat(\"2026-01-16T02:34:56+00:00\").astimezone(zone)")
        let app = try MicroAppChecker.check(fixedTime, fileName: source.lastPathComponent).get()
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: temp) }
        var runner = MicroAppRunner()
        runner.environment = ["TMPDIR": temp.path]
        runner.path = { "/usr/bin:/bin" }
        runner.interact = { _ in XCTFail("unexpected review"); return "" }
        runner.open = { _, _ in XCTFail("unexpected handoff") }
        return (app, runner, temp)
    }

    private func answering(_ title: String, start: String? = nil, duration: String? = nil,
                           in runner: MicroAppRunner) -> MicroAppRunner {
        var configured = runner
        let next = runner.interact
        configured.interact = { request in
            if case .ask(let prompt, let initial, _, let multiline, let required) = request {
                let defaultStart = "2026-01-15 21:34"
                XCTAssertEqual(prompt, "Enter the title on line 1. Edit start and duration below.")
                XCTAssertEqual(initial, "\nStart: \(defaultStart)\nDuration (min): 30")
                XCTAssertTrue(multiline)
                XCTAssertTrue(required)
                if start == nil, duration == nil { return title + initial }
                return "\(title)\nStart: \(start ?? defaultStart)\nDuration (min): \(duration ?? "30")"
            }
            return try await next?(request) ?? ""
        }
        return configured
    }

    func testCalendarCaptureReviewsAndOpensPrivateDraftAfterConfirmation() async throws {
        let (app, baseRunner, temp) = try await fixture()
        XCTAssertFalse(app.remember)
        let title = #"Demo, plan; \ "# + String(repeating: "📆", count: 40)
        var runner = baseRunner
        runner.interact = { request in
            XCTAssertEqual(request, .preview(text: """
                \(title)

                Start: 2026-01-15 23:45 (EST, UTC-0500)
                End:   2026-01-16 00:15 (EST, UTC-0500)
                Duration: 30 min

                Continue opens Apple Calendar. Import there to save the event.
                """, style: .text))
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: temp.path).isEmpty)
            return ""
        }
        let opened = MicroAppStepsRunnerTests.Recorder()
        runner.open = { target, app in
            XCTAssertEqual(app, "Calendar")
            XCTAssertTrue(FileManager.default.fileExists(atPath: target))
            opened.add(target)
        }
        let result = await answering("  \(title)  ", start: "2026-01-15 23:45", in: runner).run(app)
        guard case .success = result else { return XCTFail("\(result)") }
        let targets = opened.all
        XCTAssertEqual(targets.count, 1)
        let target = URL(fileURLWithPath: try XCTUnwrap(targets.first))
        XCTAssertEqual(target.pathExtension, "ics")
        XCTAssertEqual(target.deletingLastPathComponent().deletingLastPathComponent().path, temp.path)
        for (file, mode) in [(target, 0o600), (target.deletingLastPathComponent(), 0o700)] {
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            XCTAssertEqual(attributes[.posixPermissions] as? Int, mode)
        }
        let calendar = try String(contentsOf: target, encoding: .utf8)
        XCTAssertTrue(calendar.hasPrefix("BEGIN:VCALENDAR\r\nVERSION:2.0\r\n"))
        XCTAssertTrue(calendar.hasSuffix("END:VEVENT\r\nEND:VCALENDAR\r\n"))
        XCTAssertTrue(calendar.components(separatedBy: "\r\n").allSatisfy { $0.utf8.count <= 75 })
        let event = calendar.replacingOccurrences(of: "\r\n ", with: "")
        XCTAssertTrue(event.contains("\r\nDTSTART:20260116T044500Z\r\nDTEND:20260116T051500Z\r\n"))
        XCTAssertTrue(event.contains("\r\nSUMMARY:Demo\\, plan\\; \\\\ " + String(repeating: "📆", count: 40) + "\r\n"))
        XCTAssertNotNil(event.range(of: #"UID:[a-f0-9-]{36}@io\.bobuk\.ting\r\nDTSTAMP:[0-9]{8}T[0-9]{6}Z"#,
                                    options: .regularExpression))
    }

    func testCalendarCaptureRejectsInvalidInputAndClockChanges() async throws {
        let (app, runner, temp) = try await fixture()
        let cases = [
            (" ", "2026-01-15 12:00", "30", "nonempty"),
            ("One\nTwo", "2026-01-15 12:00", "30", "Use three lines"),
            ("Demo", "2026-1-15 12:00", "30", "YYYY-MM-DD HH:MM"),
            ("Demo", "2026-02-29 12:00", "30", "valid calendar date"),
            ("Demo", "2026-01-15 12:00", "0", "whole-minute duration"),
            ("Demo", "2026-01-15 12:00", "1441", "whole-minute duration"),
            ("Demo", "2026-03-08 02:30", "30", "skipped"),
            ("Demo", "2026-11-01 01:30", "30", "occurs twice"),
        ]
        for (title, start, duration, error) in cases {
            let result = await answering(title, start: start, duration: duration, in: runner).run(app)
            guard case .stepFailed(let failure) = result else {
                XCTFail("Expected rejection for \(title), \(start), \(duration): \(result)")
                continue
            }
            XCTAssertEqual(failure.index, 2)
            XCTAssertTrue(failure.output.stderr.contains(error), failure.output.stderr)
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: temp.path).isEmpty)
    }

    func testCalendarCaptureReportsHandoffFailureAndExpiresOnlyOldDrafts() async throws {
        let (app, baseRunner, temp) = try await fixture()
        let prefix = "io.bobuk.ting.calendar-"
        let stale = temp.appendingPathComponent(prefix + "old00000")
        let recent = temp.appendingPathComponent(prefix + "new00000")
        let unrelated = temp.appendingPathComponent("other000")
        let symlink = temp.appendingPathComponent(prefix + "lnk00000")
        let fm = FileManager.default
        for dir in [stale, recent, unrelated] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try Data("draft".utf8).write(to: dir.appendingPathComponent("event.ics"))
        }
        for dir in [stale, unrelated] {
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -90_000)], ofItemAtPath: dir.path)
        }
        try fm.createSymbolicLink(at: symlink, withDestinationURL: unrelated)
        var runner = baseRunner
        runner.interact = { _ in "" }
        struct CalendarUnavailable: Error {}
        runner.open = { target, _ in
            let draft = try String(contentsOfFile: target, encoding: .utf8)
            XCTAssertTrue(draft.contains("DTSTART:20260116T023400Z\r\nDTEND:20260116T030400Z"))
            throw CalendarUnavailable()
        }
        let result = await answering("Demo", in: runner).run(app)
        guard case .stepFailed(let failure) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(failure.kind, .open)
        XCTAssertTrue(failure.output.stderr.contains("CalendarUnavailable"))
        XCTAssertFalse(fm.fileExists(atPath: stale.path))
        for dir in [recent, unrelated, symlink] {
            XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent("event.ics").path))
        }
    }

    func testCalendarCaptureCancellationDoesNotCreateDraftOrOpenCalendar() async throws {
        let (app, baseRunner, temp) = try await fixture()
        var runner = baseRunner
        runner.interact = { request in
            guard case .preview(let text, .text) = request else {
                XCTFail("expected review")
                throw CancellationError()
            }
            XCTAssertTrue(text.contains("Start: 2026-03-08 01:45 (EST, UTC-0500)"))
            XCTAssertTrue(text.contains("End:   2026-03-08 03:30 (EDT, UTC-0400)"))
            throw CancellationError()
        }
        let result = await answering("Demo", start: "2026-03-08 01:45", duration: "45", in: runner).run(app)
        guard case .cancelled = result else { return XCTFail("\(result)") }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: temp.path).isEmpty)
    }
}
