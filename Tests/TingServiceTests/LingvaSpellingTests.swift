import XCTest
import TingCore
@testable import Ting

@MainActor
final class LingvaSpellingTests: XCTestCase {
    private let polish = LingvaLanguage("pl")

    /// The recognizer reads "preciesldy" as Polish; only the English checker can fix it.
    func testATypoTheGuessCannotFixGoesToTheLanguageThatCan() throws {
        try XCTSkipIf(LingvaSpelling.code(for: polish) == nil || LingvaSpelling.code(for: .en) == nil, "no checkers")
        let (source, correction) = LingvaSpelling.correct("preciesldy", guess: polish, among: [.en, polish])
        XCTAssertEqual(source, .en)
        XCTAssertEqual(correction.text, "precisely")
    }

    func testAWordTheGuessKnowsStays() throws {
        try XCTSkipIf(LingvaSpelling.code(for: polish) == nil, "no Polish checker")
        let (source, correction) = LingvaSpelling.correct("dziękuję", guess: polish, among: [.en, polish])
        XCTAssertEqual(source, polish)
        XCTAssertFalse(correction.isChanged)
    }
}
