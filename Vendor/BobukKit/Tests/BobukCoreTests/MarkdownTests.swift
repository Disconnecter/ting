import BobukCore
import Foundation
import Testing

@Suite struct MarkdownTextTests {
    private func plain(_ text: String) -> [MarkdownSpan] { [MarkdownSpan(text)] }

    @Test func mixedDocumentBecomesTheRightBlocks() {
        let text = """
        # Report

        Some **bold**, *italic* and `code`.

        - one
        - two
          - nested
        1. first
        2. second

        ```json
        {"a": 1}
        ```

        | Name | Count |
        |:-----|------:|
        | Words | 12 |
        | Lines | 3 |
        """
        let blocks = MarkdownText.parse(text)
        #expect(blocks == [
            .heading(level: 1, spans: plain("Report")),
            .paragraph([MarkdownSpan("Some "), MarkdownSpan("bold", bold: true), MarkdownSpan(", "),
                        MarkdownSpan("italic", italic: true), MarkdownSpan(" and "), MarkdownSpan("code", code: true),
                        MarkdownSpan(".")]),
            .list([
                MarkdownListItem(depth: 0, marker: .bullet, spans: plain("one")),
                MarkdownListItem(depth: 0, marker: .bullet, spans: plain("two")),
                MarkdownListItem(depth: 1, marker: .bullet, spans: plain("nested")),
                MarkdownListItem(depth: 0, marker: .number(1), spans: plain("first")),
                MarkdownListItem(depth: 0, marker: .number(2), spans: plain("second")),
            ]),
            .code(language: "json", text: #"{"a": 1}"#),
            .table(MarkdownTable(alignments: [.left, .right],
                                 header: [plain("Name"), plain("Count")],
                                 rows: [[plain("Words"), plain("12")], [plain("Lines"), plain("3")]])),
        ])
    }

    @Test func countExampleTable() throws {
        let text = "| | |\n|---|---:|\n| Words | 2 |\n| Characters | 11 |\n| Lines | 1 |"
        let blocks = MarkdownText.parse(text)
        #expect(blocks.count == 1)
        guard case .table(let table) = try #require(blocks.first) else { Issue.record("not a table"); return }
        #expect(table.alignments == [.left, .right])
        #expect(!table.hasHeader)
        #expect(table.rows.count == 3)
        #expect(table.rows[1] == [plain("Characters"), plain("11")])
    }

    @Test func tableRowsArePaddedAndCut() throws {
        let blocks = MarkdownText.parse("a | b | c\n--- | :-: | ---\n1\n1 | 2 | 3 | 4\n| x \\| y | `z` |")
        guard case .table(let table) = try #require(blocks.first) else { Issue.record("not a table"); return }
        #expect(table.alignments == [.left, .center, .left])
        #expect(table.hasHeader)
        // A row without a pipe ends the table.
        #expect(table.rows.isEmpty)
        #expect(blocks.count == 2)
        guard case .paragraph(let spans) = blocks[1] else { Issue.record("not a paragraph"); return }
        #expect(spans.first?.text.hasPrefix("1\n") == true)
    }

    @Test func tableCellsAndShape() throws {
        let blocks = MarkdownText.parse("a | b\n--|--\n1 | 2 | 3\n| x \\| y | `z` |\nonly |")
        guard case .table(let table) = try #require(blocks.first) else { Issue.record("not a table"); return }
        #expect(table.rows == [
            [plain("1"), plain("2")],
            [plain("x | y"), [MarkdownSpan("z", code: true)]],
            [plain("only"), []],
        ])
    }

    @Test func headings() {
        #expect(MarkdownText.parse("## Two ##\n###### six\n####### seven\n#nospace") == [
            .heading(level: 2, spans: plain("Two")),
            .heading(level: 6, spans: plain("six")),
            .paragraph(plain("####### seven\n#nospace")),
        ])
        #expect(MarkdownText.parse("Title\n=====\nSub\n---") == [
            .heading(level: 1, spans: plain("Title")),
            .heading(level: 2, spans: plain("Sub")),
        ])
    }

    @Test func paragraphsKeepLineBreaksAndRulesQuotes() {
        #expect(MarkdownText.parse("line one\nline two\n\n***\n> quoted\n> more") == [
            .paragraph(plain("line one\nline two")),
            .rule,
            .quote(plain("quoted\nmore")),
        ])
    }

    @Test func unclosedFenceRunsToTheEnd() {
        #expect(MarkdownText.parse("~~~\n  *not bold*\n\n# no heading") == [
            .code(language: "", text: "  *not bold*\n\n# no heading"),
        ])
    }

    @Test(arguments: [
        ("**bold *italic***", [MarkdownSpan("bold ", bold: true), MarkdownSpan("italic", bold: true, italic: true)]),
        ("*italic **bold***", [MarkdownSpan("italic ", italic: true), MarkdownSpan("bold", bold: true, italic: true)]),
        ("***both** italic*", [MarkdownSpan("both", bold: true, italic: true), MarkdownSpan(" italic", italic: true)]),
        ("***both* bold**", [MarkdownSpan("both", bold: true, italic: true), MarkdownSpan(" bold", bold: true)]),
        ("__bold _italic___", [MarkdownSpan("bold ", bold: true), MarkdownSpan("italic", bold: true, italic: true)]),
        ("*a **b** c*", [MarkdownSpan("a ", italic: true), MarkdownSpan("b", bold: true, italic: true),
                         MarkdownSpan(" c", italic: true)]),
        ("***a**", [MarkdownSpan("*"), MarkdownSpan("a", bold: true)]),
        ("**a***", [MarkdownSpan("a", bold: true), MarkdownSpan("*")]),
        ("x **bold *italic*** y", [MarkdownSpan("x "), MarkdownSpan("bold ", bold: true),
                                   MarkdownSpan("italic", bold: true, italic: true), MarkdownSpan(" y")]),
    ])
    func nestedEmphasisClosingTogether(text: String, spans: [MarkdownSpan]) {
        #expect(MarkdownText.inline(text) == spans)
    }

    @Test func nestedEmphasisInBlocks() {
        #expect(MarkdownText.parse("# **Total *now***\n\n- **a *b***") == [
            .heading(level: 1, spans: [MarkdownSpan("Total ", bold: true), MarkdownSpan("now", bold: true, italic: true)]),
            .list([MarkdownListItem(marker: .bullet, spans: [MarkdownSpan("a ", bold: true),
                                                              MarkdownSpan("b", bold: true, italic: true)])]),
        ])
    }

    @Test func inlineStyles() {
        #expect(MarkdownText.inline("***both*** __b__ _i_ snake_case_name 2 * 3 * 4 \\*lit\\* `` a`b ``") == [
            MarkdownSpan("both", bold: true, italic: true),
            MarkdownSpan(" "),
            MarkdownSpan("b", bold: true),
            MarkdownSpan(" "),
            MarkdownSpan("i", italic: true),
            MarkdownSpan(" snake_case_name 2 * 3 * 4 *lit* "),
            MarkdownSpan("a`b", code: true),
        ])
        #expect(MarkdownText.inline("**bold *and italic* inside**") == [
            MarkdownSpan("bold ", bold: true),
            MarkdownSpan("and italic", bold: true, italic: true),
            MarkdownSpan(" inside", bold: true),
        ])
        #expect(MarkdownText.inline("**open and `code **` end") == [
            MarkdownSpan("**open and "),
            MarkdownSpan("code **", code: true),
            MarkdownSpan(" end"),
        ])
    }

    @Test func linksInACodeBlock() {
        let tree = "~\n├── [Down_loads/](</Users/a/Down loads>)\n│   └── [a\\]*b*.pdf](/x/a]*b*.pdf) [bad](rel)"
        #expect(MarkdownText.parse("```links\n" + tree + "\n```") == [.code(language: "links", text: tree)])
        #expect(MarkdownText.codeLinks(tree) == [
            MarkdownSpan("~\n├── ", code: true),
            MarkdownSpan("Down_loads/", code: true, link: URL(fileURLWithPath: "/Users/a/Down loads")),
            MarkdownSpan("\n│   └── ", code: true),
            MarkdownSpan("a]*b*.pdf", code: true, link: URL(fileURLWithPath: "/x/a]*b*.pdf")),
            MarkdownSpan(" [bad](rel)", code: true),
        ])
    }

    @Test func links() throws {
        let web = try #require(URL(string: "https://example.com/a_(b)?q=1"))
        #expect(MarkdownText.inline("see [the **site**](https://example.com/a_(b)?q=1) now") == [
            MarkdownSpan("see "),
            MarkdownSpan("the ", link: web),
            MarkdownSpan("site", bold: true, link: web),
            MarkdownSpan(" now"),
        ])
        #expect(MarkdownText.inline("**[x](/tmp)**") == [MarkdownSpan("x", bold: true, link: URL(fileURLWithPath: "/tmp"))])
        #expect(MarkdownText.inline("[My Docs](</Users/a/My Docs>)") ==
            [MarkdownSpan("My Docs", link: URL(fileURLWithPath: "/Users/a/My Docs"))])
        #expect(MarkdownText.inline("[home](~/Self)") ==
            [MarkdownSpan("home", link: URL(fileURLWithPath: NSHomeDirectory() + "/Self"))])
        #expect(MarkdownText.inline("[a\\]b](mailto:x@y.z)") ==
            [MarkdownSpan("a]b", link: URL(string: "mailto:x@y.z"))])
    }

    @Test func refusedLinksStayLiteral() {
        for text in ["[run](javascript:alert(1))", "[x](relative/path)", "[x](/a b)", "[](https://x.org)",
                     "[x] (https://x.org)", "[x](https://x.org", "[x](https:///nohost)", "\\[x](https://x.org)"] {
            #expect(MarkdownText.inline(text).allSatisfy { $0.link == nil }, "\(text)")
        }
        #expect(MarkdownText.inline("[x](ftp://x.org)") == [MarkdownSpan("[x](ftp://x.org)")])
    }

    @Test func linkTargets() throws {
        #expect(MarkdownText.linkURL("file:///Users/a%20b/c") == URL(fileURLWithPath: "/Users/a b/c"))
        #expect(MarkdownText.linkURL("file://host/x")?.path == "/x")
        #expect(MarkdownText.linkURL("HTTPS://x.org")?.host == "x.org")
        #expect(MarkdownText.linkURL("tel:123") == nil)
        #expect(MarkdownText.linkURL("~user/x") == nil)
    }

    @Test func linkActionsNeverOpenFiles() throws {
        let web = try #require(URL(string: "https://x.org"))
        let folder = URL(fileURLWithPath: "/Users/a/Self")
        let script = URL(fileURLWithPath: "/Users/a/Downloads/run.command")
        let isFolder: (URL) -> Bool = { $0 == folder }
        #expect(MarkdownLinkAction.of(web, isFolder: isFolder) == .open(web))
        #expect(MarkdownLinkAction.of(folder, isFolder: isFolder) == .showFolder(folder))
        #expect(MarkdownLinkAction.of(script, isFolder: isFolder) == .revealFile(script))
    }

    @Test func icons() {
        let mail = IconSource.app(bundleID: "com.apple.mail")
        #expect(MarkdownText.inline("![Mail](app:com.apple.mail) Mail ![](globe)") == [
            MarkdownSpan("Mail", icon: mail), MarkdownSpan(" Mail "), MarkdownSpan("", icon: .symbol("globe")),
        ])
        #expect(MarkdownText.inline("**![](<file:/A/Google Chrome.app>)**") ==
            [MarkdownSpan("", icon: .file(path: "/A/Google Chrome.app"))])
        // Broken data keeps its place and does not spill into the text.
        #expect(MarkdownText.inline("![x](base64:oops)") == [MarkdownSpan("x", icon: .placeholder)])
        #expect(MarkdownText.parse("# ![](globe) T\n\n- ![](globe) i\n\n| ![](globe) | b |\n|---|---|\n| ![](globe) | 1 |") == [
            .heading(level: 1, spans: [MarkdownSpan("", icon: .symbol("globe")), MarkdownSpan(" T")]),
            .list([MarkdownListItem(marker: .bullet, spans: [MarkdownSpan("", icon: .symbol("globe")), MarkdownSpan(" i")])]),
            .table(MarkdownTable(alignments: [.left, .left], header: [[MarkdownSpan("", icon: .symbol("globe"))], plain("b")],
                                 rows: [[[MarkdownSpan("", icon: .symbol("globe"))], plain("1")]])),
        ])
    }

    @Test func webPicturesAreNotIcons() throws {
        let url = try #require(URL(string: "https://example.com/a.png"))
        for options in [MarkdownOptions.output, .chat] {
            #expect(MarkdownText.inline("![a](https://example.com/a.png)", options: options) ==
                [MarkdownSpan("!"), MarkdownSpan("a", link: url)])
        }
        #expect(MarkdownText.inline("`![](globe)` \\![](globe)").allSatisfy { $0.icon == nil })
    }

    @Test func outputKeepsWhatOnlyAChatReads() {
        for text in ["~~a~~", "see https://example.com now", "&amp;", "[f](Sources/A.swift)"] {
            #expect(MarkdownText.inline(text) == plain(text))
        }
    }

    @Test func chatInline() throws {
        func chat(_ text: String) -> [MarkdownSpan] { MarkdownText.inline(text, options: .chat) }
        #expect(chat("~~old **x**~~ new") == [
            MarkdownSpan("old ", strikethrough: true), MarkdownSpan("x", bold: true, strikethrough: true), MarkdownSpan(" new"),
        ])
        #expect(chat("~/a and ~~b") == plain("~/a and ~~b"))
        #expect(chat("a &lt;b&gt; &amp; &copy;") == plain("a <b> & &copy;"))
        #expect(chat("see [f](Sources/A.swift:3).") == plain("see f."))
        let url = try #require(URL(string: "https://example.com/a_b_(c)"))
        #expect(chat("(https://example.com/a_b_(c)).") == [
            MarkdownSpan("("), MarkdownSpan("https://example.com/a_b_(c)", link: url), MarkdownSpan(")."),
        ])
        #expect(chat("<https://example.com/a_b_(c)>") == [MarkdownSpan("https://example.com/a_b_(c)", link: url)])
        #expect(chat("www.example.com") == [MarkdownSpan("www.example.com", link: URL(string: "http://www.example.com"))])
        #expect(chat("`https://example.com` xhttps://a.b") == [MarkdownSpan("https://example.com", code: true), MarkdownSpan(" xhttps://a.b")])
    }

    /// While a reply streams in, its end is unfinished markdown.
    @Test func unfinishedChatReply() {
        func chat(_ text: String) -> [MarkdownBlock] { MarkdownText.parse(text, options: .chat) }
        #expect(chat("Plan:\n-") == [.paragraph(plain("Plan:\n-"))])
        #expect(chat("Plan:\n---") == [.paragraph(plain("Plan:")), .rule])
        #expect(chat("```swift\nlet x") == [.code(language: "swift", text: "let x")])
        #expect(chat("| a | b |\n| --") == [.paragraph(plain("| a | b |\n| --"))])
        #expect(chat("| a | b |\n|---|---|\n| 1") ==
            [.table(MarkdownTable(alignments: [.left, .left], header: [plain("a"), plain("b")], rows: [[plain("1"), []]]))])
        #expect(chat("a **bo") == [.paragraph(plain("a **bo"))])
        #expect(chat("![](app:com.app") == [.paragraph(plain("![](app:com.app"))])
    }
}
