import XCTest
@testable import KestrelCore

final class TextActionTests: XCTestCase {
    func testEveryActionHasAPrompt() {
        for action in TextAction.allCases {
            let system = TextActionPrompts.system(for: action)
            XCTAssertTrue(system.contains("<text>"), action.rawValue)
            XCTAssertTrue(system.contains("result only"), action.rawValue)
            XCTAssertFalse(action.title.isEmpty)
            XCTAssertFalse(action.systemImage.isEmpty)
        }
        XCTAssertEqual(TextAction.allCases.count, 7)
        XCTAssertTrue(TextActionPrompts.system(for: .translateTamil).contains("Tamil"))
        XCTAssertTrue(TextActionPrompts.system(for: .translateEnglish).contains("English"))
    }

    func testUserMessageWrapsAndTrims() {
        let msg = TextActionPrompts.userMessage(.summarize, text: "  hello world \n")
        XCTAssertEqual(msg, "Summarize:\n<text>\nhello world\n</text>")
    }

    func testClip() {
        XCTAssertEqual(TextActionPrompts.clip("abc", limit: 5), "abc")
        XCTAssertEqual(TextActionPrompts.clip("abcdefgh", limit: 3), "abc\n[…cut]")
        let long = String(repeating: "x", count: TextActionPrompts.maxCharacters + 50)
        XCTAssertTrue(TextActionPrompts.userMessage(.explain, text: long).contains("[…cut]"))
    }

    func testRewritesText() {
        XCTAssertTrue(TextAction.fixGrammar.rewritesText)
        XCTAssertTrue(TextAction.translateTamil.rewritesText)
        XCTAssertFalse(TextAction.summarize.rewritesText)
        XCTAssertFalse(TextAction.replyDraft.rewritesText)
    }

    func testCleanResult() {
        XCTAssertEqual(TextActionPrompts.cleanResult("  \"Hello there.\"  "), "Hello there.")
        XCTAssertEqual(TextActionPrompts.cleanResult("“Hi”"), "Hi")
        XCTAssertEqual(TextActionPrompts.cleanResult("```text\nfixed line\n```"), "fixed line")
        XCTAssertEqual(TextActionPrompts.cleanResult("```\na b\n```"), "a b")
        // Inner quotes: leave as is.
        XCTAssertEqual(TextActionPrompts.cleanResult("\"a\" and \"b\""), "\"a\" and \"b\"")
        XCTAssertEqual(TextActionPrompts.cleanResult("plain"), "plain")
    }

    func testFollowUp() {
        let f = TextActionPrompts.followUp(.explain, text: "E=mc2", result: "Energy equals mass.")
        XCTAssertTrue(f.contains("E=mc2"))
        XCTAssertTrue(f.contains("Energy equals mass."))
        XCTAssertTrue(f.hasSuffix("Follow-up: "))
    }

    func testDedupeKeepsFirst() {
        XCTAssertEqual(CommandSuggestions.dedupe(["Open Mail", " open mail ", "", "Play music", "OPEN MAIL"]),
                       ["Open Mail", "Play music"])
    }

    func testFilterEmptyQueryReturnsRecent() {
        let items = ["a", "b", "c", "d", "e", "f"]
        XCTAssertEqual(CommandSuggestions.filter(items, query: ""), ["a", "b", "c", "d", "e"])
        XCTAssertEqual(CommandSuggestions.filter(items, query: "  ", limit: 2), ["a", "b"])
    }

    func testFilterMatchesWordsAndPrefersPrefix() {
        let items = ["Send email to Ravi", "Open Safari", "open notes app", "Résumé review", "safari open tabs"]
        XCTAssertEqual(CommandSuggestions.filter(items, query: "open"), ["Open Safari", "open notes app", "safari open tabs"])
        XCTAssertEqual(CommandSuggestions.filter(items, query: "safari open"), ["safari open tabs", "Open Safari"])
        XCTAssertEqual(CommandSuggestions.filter(items, query: "resume"), ["Résumé review"])
        XCTAssertEqual(CommandSuggestions.filter(items, query: "zzz"), [])
    }

    func testFilterDropsExactMatch() {
        XCTAssertEqual(CommandSuggestions.filter(["Open Safari", "Open Safari now"], query: "open safari"), ["Open Safari now"])
    }
}
