import Foundation
import Testing
@testable import TingCore

@Suite struct ConsoleTextTests {
    @Test func colourCodesBecomeColouredRuns() {
        let runs = ConsoleText.parse("ok \u{1B}[31merror\u{1B}[0m and \u{1B}[1;92mbold green\u{1B}[39m bold\u{1B}[m.")
        #expect(runs == [
            ConsoleRun("ok "),
            ConsoleRun("error", ConsoleStyle(foreground: .basic(1))),
            ConsoleRun(" and "),
            ConsoleRun("bold green", ConsoleStyle(foreground: .basic(10), bold: true)),
            ConsoleRun(" bold", ConsoleStyle(bold: true)),
            ConsoleRun("."),
        ])
    }

    @Test func extendedColours() {
        let runs = ConsoleText.parse("\u{1B}[38;5;208ma\u{1B}[38;5;4mb\u{1B}[48;2;10;20;300mc\u{1B}[38:2:1:2:3md")
        #expect(runs.map(\.text) == ["a", "b", "c", "d"])
        #expect(runs[0].style.foreground == .palette(208))
        #expect(runs[1].style.foreground == .basic(4))
        #expect(runs[2].style.background == .rgb(10, 20, 255))
        #expect(runs[3].style.foreground == .rgb(1, 2, 3))
    }

    @Test func stylesAndResets() {
        let runs = ConsoleText.parse("\u{1B}[2;3;4;7;9mx\u{1B}[22;23;24;27;29my")
        #expect(runs == [
            ConsoleRun("x", ConsoleStyle(dim: true, italic: true, underline: true, inverse: true, strikethrough: true)),
            ConsoleRun("y"),
        ])
    }

    @Test(arguments: [
        ("\u{9D}0;title\u{9C}hello", "hello"),
        ("\u{9D}0;title\u{07}hello", "hello"),
        ("\u{9D}8;;https://x\u{1B}\\link\u{9D}8;;\u{9C}", "link"),
        ("\u{90}q payload\u{9C}a\u{98}sos\u{9C}b\u{9E}pm\u{9C}c\u{9F}apc\u{9C}d", "abcd"),
        ("\u{1B}]0;title\u{9C}x\u{1B}Pdcs\u{9C}y", "xy"),
        ("before\u{9D}never closed", "before"),
    ])
    func c1ControlStringsAreDroppedWithTheirPayload(text: String, plain: String) {
        #expect(ConsoleText.plain(text) == plain)
        #expect(MicroAppPanelContent(title: "t", text: text, style: .console, isError: false).plainText == plain)
        #expect(MicroAppPanelContent(title: "t", text: text, style: .markdown, isError: true).plainText == text)
    }

    @Test func c1ControlStringKeepsTheStyleAroundIt() {
        #expect(ConsoleText.parse("\u{1B}[31mred\u{9D}0;t\u{9C} still\u{9B}0mplain") == [
            ConsoleRun("red still", ConsoleStyle(foreground: .basic(1))),
            ConsoleRun("plain"),
        ])
    }

    @Test func unknownEscapeCodesAreDropped() {
        let text = "\u{1B}[2J\u{1B}[H\u{1B}]0;title\u{07}\u{1B}]8;;https://x\u{1B}\\link\u{1B}]8;;\u{1B}\\ "
            + "\u{1B}(B\u{1B}7\u{1B}[?25lprogress\r50%\u{08}\n\tend\u{1B}[K\u{1B}"
        #expect(ConsoleText.plain(text) == "50%\n\tend")
        #expect(ConsoleText.parse(text).allSatisfy { $0.style == .plain })
    }

    @Test(arguments: [
        ("10%\r55%\r100%\n", "100%\n"),
        ("head\nlong old line\rnew\ntail", "head\nnew\ntail"),
        ("a\r\nb\r\n", "a\nb\n"),
        ("old\rnew\r\n", "new\n"),
        // Still running: the line stays until text follows.
        ("first\n50%\r", "first\n50%"),
        ("progress\r\tdone", "\tdone"),
    ])
    func carriageReturnStartsTheLineOver(text: String, plain: String) {
        #expect(ConsoleText.plain(text) == plain)
    }

    @Test(arguments: [
        ("frame 1\nrow\n\u{1B}[H\u{1B}[2Jframe 2\nrow\n", "frame 2\nrow\n"),
        ("old\u{1B}[3Jnew", "new"),
        ("a\u{1B}[2J\u{1B}[2Jb\rc", "c"),
        // Erase below (`ESC[J`) and erase line (`ESC[K`) are still dropped.
        ("keep\u{1B}[J\u{1B}[0J\u{1B}[1J\u{1B}[K", "keep"),
    ])
    func clearScreenStartsTheOutputOver(text: String, plain: String) {
        #expect(ConsoleText.plain(text) == plain)
    }

    @Test func clearScreenKeepsTheStyle() {
        #expect(ConsoleText.parse("\u{1B}[36mold\u{1B}[2Jnew\u{1B}[0m!") == [
            ConsoleRun("new", ConsoleStyle(foreground: .basic(6))),
            ConsoleRun("!"),
        ])
    }

    @Test func carriageReturnClearsStyledRunsOfTheLineAndKeepsTheStyle() {
        let runs = ConsoleText.parse("top\n\u{1B}[2mDownload\u{1B}[0m 10 \u{1B}[31mMbps\r\u{1B}[1mResult\u{1B}[0m\n")
        #expect(runs == [
            ConsoleRun("top\n"),
            ConsoleRun("Result", ConsoleStyle(foreground: .basic(1), bold: true)),
            ConsoleRun("\n"),
        ])
    }

    @Test func plainTextKeepsEverythingElse() {
        #expect(ConsoleText.plain("Привет, мир 👋\nline 2") == "Привет, мир 👋\nline 2")
        #expect(ConsoleText.parse("") == [])
    }

    @Test func panelPlainTextDropsCodesOnlyForConsole() {
        let raw = "\u{1B}[32mgreen\u{1B}[0m"
        #expect(MicroAppPanelContent(title: "t", text: raw, style: .console, isError: false).plainText == "green")
        #expect(MicroAppPanelContent(title: "t", text: "**b**", style: .markdown, isError: false).plainText == "**b**")
    }

    @Test func consoleClipboardTargetGetsPlainText() {
        let app = MicroApp(id: "c", name: "C", description: "C.", input: .none, command: "x",
                           output: .init(targets: [.clipboard, .panel], style: .console))
        let output = MicroAppRunOutput(stdout: "\u{1B}[31mred\u{1B}[0m")
        let plan = MicroAppResultPlan.make(app: app, result: .success(output))
        #expect(plan.clipboard == "red")
        guard case .panel(let content) = plan.show else { Issue.record("no panel"); return }
        #expect(content.text == "\u{1B}[31mred\u{1B}[0m")
        #expect(content.plainText == "red")
    }

    @Test func markdownErrorIsConsoleText() {
        let app = MicroApp(id: "m", name: "M", description: "M.", input: .none, command: "x",
                           output: .init(targets: [.panel]))
        #expect(app.output.style == .markdown)
        let plan = MicroAppResultPlan.make(app: app, result: .failure(exitCode: 1, MicroAppRunOutput(stderr: "\u{1B}[31m**bad**\u{1B}[0m")))
        guard case .panel(let content) = plan.show else { Issue.record("no panel"); return }
        #expect(content.style == .console)
        #expect(content.isError)
        #expect(content.plainText == "**bad**")
    }
}
