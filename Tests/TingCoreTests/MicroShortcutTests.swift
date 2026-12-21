import XCTest
import TingCore

final class MicroShortcutTests: XCTestCase {
    private func key(_ name: String) -> Hotkey { Hotkey(string: name)! }

    func testOldConfigAndRoundTrip() throws {
        var config = try ConfigCodec.decode(Data("{}".utf8))
        XCTAssertEqual(config.microHotkeys, [])
        config = try ConfigCodec.decode(Data(#"{"microHotkeys":[{"micro":"sort-selection","hotkey":"ctrl+option+shift+cmd+x"}]}"#.utf8))
        XCTAssertEqual(config.microHotkeys, [MicroShortcut(micro: "sort-selection", hotkey: key("ctrl+option+shift+cmd+x"))])
        XCTAssertEqual(try ConfigCodec.decode(ConfigCodec.encode(config)), config)
    }

    func testReservedDuplicateAndEmptyEntriesAreDisabled() {
        var config = Config()
        config.leader = key("cmd+f12")
        config.launcha.hotkey = key("cmd+f13")
        config.microHotkeys = [MicroShortcut(micro: "a", hotkey: key("cmd+f12")),
                               MicroShortcut(micro: "b", hotkey: key("cmd+f13")),
                               MicroShortcut(micro: "c", hotkey: key("right-option")),
                               MicroShortcut(micro: " ", hotkey: key("cmd+f14")),
                               MicroShortcut(micro: "d", hotkey: key("cmd+f15")),
                               MicroShortcut(micro: "e", hotkey: key("cmd+f15")),
                               MicroShortcut(micro: "d", hotkey: key("cmd+f16"))]
        let plan = HotkeyAssignments(config)
        XCTAssertEqual(plan.micros.map(\.micro), ["d", "d"])
        XCTAssertEqual(plan.launchers[.leader], key("cmd+f12"))
        XCTAssertEqual(plan.issues.filter { $0.kind == .microHotkey }.count, 5)
    }

    func testHotkeyOfAMicroAppWithNoFileStaysOff() {
        var config = Config()
        config.leader = key("home")
        config.microHotkeys = [MicroShortcut(micro: "gone", hotkey: key("cmd+f9")),
                               MicroShortcut(micro: "broken", hotkey: key("cmd+f10"))]
        let failure = MicroAppFailure(issues: [MicroAppIssue(file: "broken.yaml", line: 1, message: "bad")])
        let catalog = MicroAppCatalog.build([("broken.yaml", .failure(failure))])

        let plan = HotkeyAssignments(config, microApps: catalog)
        XCTAssertEqual(plan.micros.map(\.micro), ["broken"])
        XCTAssertEqual(plan.missingMicros.map(\.micro), ["gone"])
        XCTAssertEqual(plan.issues, [])

        // Before the folder loads, or when it cannot be read, every hotkey counts.
        XCTAssertEqual(HotkeyAssignments(config).micros.map(\.micro), ["gone", "broken"])
        var unreadable = MicroAppCatalog()
        unreadable.folderIssue = MicroAppIssue(file: "micro", line: 1, message: "Cannot read")
        XCTAssertEqual(HotkeyAssignments(config, microApps: unreadable).missingMicros, [])
    }

    private func catalog(working ids: [String]) -> MicroAppCatalog {
        MicroAppCatalog.build(ids.map { ($0 + ".yaml", MicroAppChecker.check("""
            format: ting.microapp/2
            description: d
            input: none
            command: x
            """, fileName: $0 + ".yaml")) })
    }

    func testAnAppGetsTheKeyOfAMissingMicroAppUntilTheFileIsBack() throws {
        let config = try ConfigCodec.decode(Data(#"""
            {"leader": "home",
             "microHotkeys": [{"micro": "sort", "hotkey": "cmd+f12"}],
             "appHotkeys": [{"id": "app:Editor", "name": "Editor", "path": "/Applications/Editor.app", "hotkey": "cmd+f12"}]}
            """#.utf8))
        let saved = config

        let missing = HotkeyAssignments(config, microApps: catalog(working: []))
        XCTAssertEqual(missing.applications, config.appHotkeys)
        XCTAssertEqual(missing.micros, [])
        XCTAssertEqual(missing.missingMicros, config.microHotkeys)
        XCTAssertEqual(missing.issues, [])

        let restored = HotkeyAssignments(config, microApps: catalog(working: ["sort"]))
        XCTAssertEqual(restored.micros, config.microHotkeys)
        XCTAssertEqual(restored.missingMicros, [])
        XCTAssertEqual(restored.applications, [])
        XCTAssertEqual(restored.issues.map(\.message), ["Editor: \(AppShortcutRules.Problem.micro)"])
        XCTAssertTrue(missing.needsMicroRefresh(to: restored))
        XCTAssertTrue(restored.needsMicroRefresh(to: missing))

        // The config keeps both entries and the editor still refuses the saved key.
        XCTAssertEqual(config, saved)
        XCTAssertEqual(try ConfigCodec.decode(ConfigCodec.encode(config)), saved)
        var edited = config
        XCTAssertThrowsError(try AppShortcutRules.assign(config.appHotkeys[0], in: &edited)) {
            XCTAssertEqual($0 as? AppShortcutRules.Problem, .micro)
        }
        XCTAssertEqual(edited, saved)
    }

    func testAMissingFileOnAReservedKeyRefreshesThePlanThoughMicrosStayTheSame() {
        var config = Config()
        config.leader = key("home")
        config.microHotkeys = [MicroShortcut(micro: "sort", hotkey: key("home"))]
        let present = HotkeyAssignments(config, microApps: catalog(working: ["sort"]))
        let missing = HotkeyAssignments(config, microApps: catalog(working: []))
        XCTAssertEqual(present.micros, [])
        XCTAssertEqual(missing.micros, [])
        XCTAssertEqual(present.issues.map(\.kind), [.microHotkey])
        XCTAssertEqual(missing.issues, [])
        XCTAssertTrue(present.needsMicroRefresh(to: missing))
        XCTAssertTrue(missing.needsMicroRefresh(to: present))
        XCTAssertFalse(present.needsMicroRefresh(to: present))
        XCTAssertFalse(missing.needsMicroRefresh(to: missing))
        XCTAssertEqual(present.launchers[.leader], key("home"))
        XCTAssertEqual(missing.launchers[.leader], key("home"))
    }

    func testMissingRowsAreOnePerIdAndRemovalKeepsOtherIds() {
        var config = Config()
        config.leader = key("home")
        let second = MicroShortcut(micro: "second", hotkey: key("cmd+f10"))
        config.microHotkeys = [MicroShortcut(micro: "first", hotkey: key("cmd+f9")), second,
                               MicroShortcut(micro: "first", hotkey: key("cmd+f11"))]
        let plan = HotkeyAssignments(config, microApps: catalog(working: []))
        XCTAssertEqual(plan.missingMicros, config.microHotkeys)
        XCTAssertEqual(HotkeyAssignments.missingMicroRows(plan.missingMicros), [config.microHotkeys[0], second])

        // Both keys of the id come back with its file.
        let restored = HotkeyAssignments(config, microApps: catalog(working: ["first"]))
        XCTAssertEqual(restored.micros.map(\.hotkey), [key("cmd+f9"), key("cmd+f11")])
        XCTAssertEqual(HotkeyAssignments.missingMicroRows(restored.missingMicros), [second])

        // ✕ on the row removes both keys of the id and nothing else.
        MicroShortcutRules.assign(nil, to: "first", in: &config)
        XCTAssertEqual(config.microHotkeys, [second])
        let removed = HotkeyAssignments(config, microApps: catalog(working: []))
        XCTAssertEqual(HotkeyAssignments.missingMicroRows(removed.missingMicros), [second])
    }

    func testMicroKeysWinOverAppsAndBlockTheEditor() {
        var config = Config()
        config.leader = key("home")
        config.microHotkeys = [MicroShortcut(micro: "sort", hotkey: key("cmd+f12"))]
        let app = AppShortcut(id: "app:Editor", name: "Editor", path: "/Applications/Editor.app", hotkey: key("cmd+f12"))
        config.appHotkeys = [app]
        let plan = HotkeyAssignments(config)
        XCTAssertEqual(plan.micros.map(\.micro), ["sort"])
        XCTAssertEqual(plan.applications, [])
        XCTAssertEqual(plan.issues.map(\.kind), [.appHotkey])
        config.appHotkeys = []
        XCTAssertThrowsError(try AppShortcutRules.assign(app, in: &config)) {
            XCTAssertEqual($0 as? AppShortcutRules.Problem, .micro)
        }
    }

    func testEditorRefusesTakenKeysAndKeepsOneHotkeyPerMicroInPlace() {
        var config = Config()
        config.leader = key("cmd+f12")
        config.appHotkeys = [AppShortcut(id: "app:Editor", name: "Editor", path: "/Applications/Editor.app", hotkey: key("cmd+f13"))]
        config.microHotkeys = [MicroShortcut(micro: "a", hotkey: key("cmd+f14")),
                               MicroShortcut(micro: "b", hotkey: key("cmd+f15")),
                               MicroShortcut(micro: "a", hotkey: key("cmd+f16"))]
        XCTAssertNotNil(MicroShortcutRules.problem(for: key("cmd+f12"), micro: "a", in: config))
        XCTAssertNotNil(MicroShortcutRules.problem(for: key("cmd+f13"), micro: "a", in: config))
        XCTAssertNotNil(MicroShortcutRules.problem(for: key("cmd+f15"), micro: "a", in: config))
        XCTAssertNotNil(MicroShortcutRules.problem(for: key("right-option"), micro: "a", in: config))
        XCTAssertNil(MicroShortcutRules.problem(for: key("cmd+f16"), micro: "a", in: config))

        MicroShortcutRules.assign(key("cmd+f17"), to: "a", in: &config)
        XCTAssertEqual(config.microHotkeys, [MicroShortcut(micro: "a", hotkey: key("cmd+f17")),
                                             MicroShortcut(micro: "b", hotkey: key("cmd+f15"))])
        MicroShortcutRules.assign(key("cmd+f18"), to: "c", in: &config)
        XCTAssertEqual(config.microHotkeys.last, MicroShortcut(micro: "c", hotkey: key("cmd+f18")))
        MicroShortcutRules.assign(nil, to: "a", in: &config)
        XCTAssertEqual(config.microHotkeys.map(\.micro), ["b", "c"])
    }
}
