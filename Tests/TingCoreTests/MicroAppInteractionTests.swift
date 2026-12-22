import XCTest
import TingCore

final class MicroAppInteractionTests: XCTestCase {
    func testLinesPreserveValuesAndDuplicateIdentity() throws {
        let choices = try MicroAppInteraction.choices(from: " /tmp/a b \r\n\nYes\nYes\n")
        XCTAssertEqual(choices.map(\.value), [" /tmp/a b ", "Yes", "Yes"])
        XCTAssertEqual(choices.map(\.id), [0, 1, 2])
    }

    func testJSONAndInvalidLists() throws {
        let choices = try MicroAppInteraction.choices(from: #"[{"title":"Report","subtitle":"PDF","value":"/tmp/report.pdf"},"Other"]"#)
        XCTAssertEqual(choices.first?.subtitle, "PDF")
        XCTAssertEqual(choices.first?.value, "/tmp/report.pdf")
        for input in ["", " \n", "[]", "[broken", "{}", "[4]", #"[{"title":"x"}]"#, #"[{"title":"x","value":3}]"#] {
            XCTAssertThrowsError(try MicroAppInteraction.choices(from: input), input)
        }
        let request = MicroAppInteraction.choose(prompt: "Pick", choices: choices)
        XCTAssertEqual(try request.validate("/tmp/report.pdf"), "/tmp/report.pdf")
        XCTAssertThrowsError(try request.validate("Report"))
    }

    func testRequiredAndOptionalText() throws {
        let required = MicroAppInteraction.ask(prompt: "Text", defaultValue: "", placeholder: "", multiline: true, required: true)
        XCTAssertThrowsError(try required.validate(" \n"))
        XCTAssertEqual(try required.validate(" a\nb "), " a\nb ")
        let optional = MicroAppInteraction.ask(prompt: "Text", defaultValue: "", placeholder: "", multiline: false, required: false)
        XCTAssertEqual(try optional.validate(""), "")
    }

    func testCheckerValidatesNewStepsAndTemplates() throws {
        let source = """
        format: ting.microapp/2
        description: Interactive example.
        input: none
        steps:
          - ask: Topic
            id: topic
            placeholder: A topic
            multiline: true
            required: false
          - ask: More about ${steps.topic}
            default: ${input}
          - choose: Pick one
          - choose: Pick a snippet
            details: true
        """
        let app = try MicroAppChecker.check(source, fileName: "test.yaml").get()
        XCTAssertEqual(app.steps.map(\.kind), [.ask, .ask, .choose, .choose])
        guard case .ask(let ask) = app.steps[0].action else { return XCTFail("not ask") }
        XCTAssertTrue(ask.multiline)
        XCTAssertFalse(ask.required)
        guard case .choose(_, let plain, false) = app.steps[2].action, case .choose(_, let details, false) = app.steps[3].action else {
            return XCTFail("not choose")
        }
        XCTAssertFalse(plain)
        XCTAssertTrue(details)
        for invalid in [source.replacingOccurrences(of: "multiline: true", with: "multiline: yes"),
                        source.replacingOccurrences(of: "details: true", with: "details: yes"),
                        source.replacingOccurrences(of: "choose: Pick one", with: "choose: Pick one\n    default: x"),
                        source.replacingOccurrences(of: "required: false", with: "required: false\n    stream: true")] {
            guard case .failure = MicroAppChecker.check(invalid, fileName: "test.yaml") else {
                return XCTFail("accepted invalid step")
            }
        }
    }

    func testChooseAcceptsAnEmptyPromptButAskDoesNot() throws {
        let source = """
        format: ting.microapp/2
        description: A list without a heading.
        input: none
        steps:
          - choose: ""
        """
        let app = try MicroAppChecker.check(source, fileName: "test.yaml").get()
        guard case .choose(let prompt, _, _) = app.steps[0].action else { return XCTFail("not choose") }
        XCTAssertEqual(prompt, try MicroAppTemplate.parse("").get())
        guard case .failure = MicroAppChecker.check(source.replacingOccurrences(of: "choose", with: "ask"), fileName: "test.yaml") else {
            return XCTFail("accepted an empty ask prompt")
        }
    }

    func testChoicesReadIconTrailingAndDetail() throws {
        let choices = try MicroAppInteraction.choices(from: """
        [{"title": "Mail", "value": "1", "icon": "app:com.apple.mail", "trailing": "412 MB", "detail": "**Mail**"},
         {"title": "node", "value": "2", "icon": "gearshape"}, {"title": "old", "value": "3"},
         {"title": "bad", "value": "4", "icon": "https://example.com/a.png"}, {"title": "bad", "value": "5", "icon": 7},
         {"title": "none", "value": "6", "icon": null}, {"title": "none", "value": "7", "icon": ""}]
        """)
        let icons: [IconSource?] = [.app(bundleID: "com.apple.mail"), .symbol("gearshape"), nil, .placeholder, .placeholder, nil, nil]
        XCTAssertEqual(choices.map(\.icon), icons)
        XCTAssertEqual(choices[0].trailing, "412 MB")
        XCTAssertEqual(choices[0].detail, "**Mail**")
        XCTAssertNil(choices[1].trailing)
        for key in ["trailing", "detail"] {
            XCTAssertThrowsError(try MicroAppInteraction.choices(from: #"[{"title": "x", "value": "v", "\#(key)": 1}]"#), key)
        }
    }

    func testMultipleAnswersAreAnArrayOfKnownValues() throws {
        let choices = try MicroAppInteraction.choices(from: #"[{"title": "a", "value": "/x\ny"}, "b", "c"]"#)
        let request = MicroAppInteraction.choose(prompt: "", choices: choices, multiple: true)
        let answer = MicroAppInteraction.answer(of: [choices[0], choices[2]])
        XCTAssertEqual(answer, #"["/x\ny","c"]"#)
        XCTAssertEqual(try request.validate(answer), answer)
        XCTAssertEqual(try request.validate(#"["b"]"#), #"["b"]"#)
        for bad in ["b", "[]", "", #"["b","other"]"#, "[1]"] { XCTAssertThrowsError(try request.validate(bad), bad) }
    }

    func testCheckerReadsMultiple() throws {
        func check(_ value: String) -> Result<MicroApp, MicroAppFailure> {
            MicroAppChecker.check("format: ting.microapp/2\ndescription: d\ninput: none\nsteps:\n  - choose: Pick\n    multiple: \(value)\n",
                                  fileName: "test.yaml")
        }
        guard case .choose(_, false, true) = try check("true").get().steps[0].action else { return XCTFail("not multiple") }
        guard case .failure = check("many") else { return XCTFail("accepted a wrong value") }
    }

    func testChoicesReadAnOptionalCopyText() throws {
        let choices = try MicroAppInteraction.choices(from: #"[{"title": "Docs", "value": "v", "copy": "https://example.com"}, {"title": "Plain", "value": "p"}]"#)
        XCTAssertEqual(choices.map(\.copy), ["https://example.com", nil])
        XCTAssertThrowsError(try MicroAppInteraction.choices(from: #"[{"title": "Docs", "value": "v", "copy": 1}]"#))
    }

    func testFilterChoicesRanksTitleMatchesAboveSubtitleMatches() {
        let choices = [
            MicroAppInteraction.Choice(id: 0, title: "missy:remote",
                                       subtitle: "Ghostty · Put base on a machine over SSH, or update it",
                                       value: "remote"),
            MicroAppInteraction.Choice(id: 1, title: "missy:update",
                                       subtitle: "Fast-forward base and each installed layer",
                                       value: "update"),
            MicroAppInteraction.Choice(id: 2, title: "alpha:other",
                                       subtitle: "Match up tasks",
                                       value: "other"),
        ]

        // Word-start match in title beats word-start match in subtitle, even when subtitle appeared first.
        XCTAssertEqual(MicroAppInteraction.filterChoices(choices, matching: "upd").map(\.value), ["update", "remote"])

        // Fuzzy title match ("m u" -> "missy:update") beats subtitle word-start ("Match up").
        XCTAssertEqual(MicroAppInteraction.filterChoices(choices, matching: "m u").map(\.value).first, "update")

        // Subtitle-only matches still work when no title matches.
        XCTAssertEqual(MicroAppInteraction.filterChoices(choices, matching: "Ghostty").map(\.value), ["remote"])

        // Empty or punctuation-only query preserves original order.
        XCTAssertEqual(MicroAppInteraction.filterChoices(choices, matching: "").map(\.value), ["remote", "update", "other"])
        XCTAssertEqual(MicroAppInteraction.filterChoices(choices, matching: "   ").map(\.value), ["remote", "update", "other"])
    }

    func testFilterChoicesSubtitleMatchBeatsTypoOnlyTitleMatch() {
        let choices = [
            MicroAppInteraction.Choice(id: 0, title: "bosh", subtitle: "Quick view", value: "bosh"),
            MicroAppInteraction.Choice(id: 1, title: "shell", subtitle: "Run bash script", value: "shell"),
        ]
        // "bash" is a real word in subtitle ("shell") vs a 1-typo match in title ("bosh").
        XCTAssertEqual(MicroAppInteraction.filterChoices(choices, matching: "bash").map(\.value), ["shell", "bosh"])
    }

    func testFilterChoicesSupportsThreeLetterTypoFallback() {
        let choices = [
            MicroAppInteraction.Choice(id: 0, title: "deploy", subtitle: "Ship release", value: "deploy"),
            MicroAppInteraction.Choice(id: 1, title: "status", subtitle: "Check health", value: "status"),
        ]
        XCTAssertEqual(MicroAppInteraction.filterChoices(choices, matching: "dpx").map(\.value), ["deploy"])
    }
}
