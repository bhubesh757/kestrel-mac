import XCTest
@testable import KestrelCore

/// Tests for the "keep listening until the user says close" conversation mode.
/// Transcripts are written the way a speech recognizer produces them: mixed case, punctuation,
/// curly apostrophes, and an optional "Kestrel" / "hey Kestrel" wake word.
///
/// Expectations were traced by hand through `VoiceCommandWords.normalize`, `withoutName`,
/// `stripWakeWord`, `isClose` and `isStop` in `VoiceActivity.swift`.
final class VoiceConversationTests: XCTestCase {
    private let wake = "Kestrel"

    /// Mirrors how the conversation loop uses the helpers: strip the wake word when present,
    /// then ask whether the remaining utterance ends the conversation.
    private func endsConversation(_ transcript: String) -> Bool {
        let body = VoiceCommandWords.stripWakeWord(transcript, wakeWord: wake) ?? transcript
        return VoiceCommandWords.isClose(body)
    }

    /// Sorts one utterance as the loop should: "close", "stop", or an ordinary "command".
    private func classify(_ transcript: String) -> String {
        if VoiceCommandWords.isClose(transcript) { return "close" }
        if VoiceCommandWords.isStop(transcript) { return "stop" }
        return "command"
    }

    // MARK: - Close phrases that must match

    func testCloseWordsIgnoreCapitalizationAndPunctuation() {
        let phrases: [String] = [
            "close", "Close", "CLOSE", "Close.", "close!", "close?", "  close  ", "Close,",
            "close...", "Goodbye!", "BYE.",
            "That's all.", "Stop listening.", "Go to sleep.",
        ]
        for s in phrases {
            XCTAssertTrue(VoiceCommandWords.isClose(s), "expected close for \"\(s)\"")
        }
    }

    func testCloseIgnoresExtraSpacesTabsAndNewlines() {
        let phrases: [String] = [
            "close   voice", "  close\tvoice  ", "close\nvoice", "\n\nclose\n", "close    ",
            "that  is   all", "I'm\tdone", "good   bye", "close\t\tmic",
        ]
        for s in phrases {
            XCTAssertTrue(VoiceCommandWords.isClose(s), "expected close for \"\(s)\"")
        }
        // Fixed (was finding F4, not asserted): a non-breaking space is not collapsed by normalize, so
        // "close\u{00A0}it" does not match. Left commented out because it is a source defect.
        XCTAssertTrue(VoiceCommandWords.isClose("close\u{00A0}voice"), "NBSP between words")
    }

    func testCurlyApostropheContractionsMatch() {
        let phrases: [String] = [
            "that\u{2019}s all", "That\u{2019}s all.", "Thats all", "thats all", "that's all",
            "I\u{2019}m done", "I\u{2019}m done!", "We\u{2019}re done", "we\u{2019}re done.",
            "thank you, that\u{2019}s all", "Thanks, that\u{2019}s all!", "thank you that\u{2019}s all",
            "that\u{2019}s all, Kestrel", "I am done", "were done",
        ]
        for s in phrases {
            XCTAssertTrue(VoiceCommandWords.isClose(s), "expected close for \"\(s)\"")
        }
    }

    func testKestrelPrefixAndSuffixAroundCloseMatch() {
        let phrases: [String] = [
            "Kestrel, close", "kestrel close", "Hey Kestrel close",
            "hey kestrel, goodbye", "OK Kestrel, goodbye", "Okay Kestrel, I'm done",
            "Kestrel, that\u{2019}s all", "close Kestrel",
            "that\u{2019}s all, Kestrel", "Goodbye, Kestrel!", "Bye Kestrel", "Kestrel bye",
            "Kestrel, stop listening", "close kestrel!", "Hey Kestrel, close the mic.",
            "OK Kestrel, that\u{2019}s all",
        ]
        for s in phrases {
            XCTAssertTrue(VoiceCommandWords.isClose(s), "expected close for \"\(s)\"")
            XCTAssertTrue(endsConversation(s), "expected conversation to end for \"\(s)\"")
        }
    }

    func testNameAloneIsNotClose() {
        let phrases: [String] = ["Kestrel", "Hey Kestrel", "hey kestrel!", "OK Kestrel", "Kestrel?"]
        for s in phrases {
            XCTAssertFalse(VoiceCommandWords.isClose(s), "name alone must not close: \"\(s)\"")
        }
    }

    // MARK: - Real tasks that must NOT match

    func testTaskPhrasesAreNotClose() {
        let phrases: [String] = [
            "close Chrome", "close all tabs", "end the call", "exit Safari", "open Instagram in Chrome",
            "close the tab", "close this window", "close Safari", "close all", "end call",
            "end the Zoom call", "exit full screen", "dismiss the alert", "close Chrome please",
            "say goodbye to Sam on WhatsApp", "I'm done with Chrome", "that's all the emails",
            "go to sleep mode", "close the door",
        ]
        for s in phrases {
            XCTAssertFalse(VoiceCommandWords.isClose(s), "task must not close: \"\(s)\"")
            XCTAssertFalse(endsConversation(s), "task must not end conversation: \"\(s)\"")
        }
    }

    func testTaskPhrasesWithWakeWordAreNotClose() {
        let phrases: [String] = [
            "Kestrel, close Chrome", "Hey Kestrel, close all tabs", "close Chrome, Kestrel",
            "hey kestrel end the call", "Kestrel exit Safari", "Kestrel, open Instagram in Chrome",
            "OK Kestrel close Chrome", "Kestrel, close all tabs.", "close all tabs Kestrel",
            "Kestrel, end the call",
        ]
        for s in phrases {
            XCTAssertFalse(VoiceCommandWords.isClose(s), "task must not close: \"\(s)\"")
            XCTAssertFalse(endsConversation(s), "task must not end conversation: \"\(s)\"")
        }
    }

    func testNearMissWordsAreNotClose() {
        let phrases: [String] = [
            "closet", "closing", "closed", "closing time", "the end", "send it", "ending",
            "exiting", "dismissed", "bye Chrome", "good night", "thank you", "thanks",
            "kestrel open notes", "stop", "wait", "cancel", "never mind",
        ]
        for s in phrases {
            XCTAssertFalse(VoiceCommandWords.isClose(s), "must not close: \"\(s)\"")
        }
    }

    func testEmptyAndPunctuationOnlyAreNotClose() {
        let phrases: [String] = ["", " ", "\n\t", "!!!", "...", "\u{2019}"]
        for s in phrases {
            XCTAssertFalse(VoiceCommandWords.isClose(s), "must not close: \"\(s)\"")
            XCTAssertFalse(VoiceCommandWords.isStop(s), "must not stop: \"\(s)\"")
        }
    }

    // MARK: - Stop phrases

    func testStopPhrasesMatch() {
        let phrases: [String] = [
            "Stop.", "STOP!", "  stop  ", "Hey Kestrel, stop", "Kestrel stop", "stop kestrel",
            "Stop, Kestrel.", "Never-mind", "Cancel that.", "Stop it!", "Wait.", "Halt", "Abort",
            "stop please", "stop talking", "stop now", "cancel it",
        ]
        for s in phrases {
            XCTAssertTrue(VoiceCommandWords.isStop(s), "expected stop for \"\(s)\"")
        }
        // Fixed (was finding F1, not asserted): isStop only strips "hey kestrel" / "kestrel", while
        // isClose and withoutName also accept "ok kestrel" / "okay kestrel". Expected true, actual false.
        XCTAssertTrue(VoiceCommandWords.isStop("OK Kestrel, stop"), "OK Kestrel, stop")
    }

    func testStopCommandsDoNotEndConversation() {
        let phrases: [String] = [
            "stop", "Stop.", "Kestrel, stop", "hey kestrel stop", "cancel", "never mind", "wait",
            "halt", "cancel that", "stop it",
        ]
        for s in phrases {
            XCTAssertTrue(VoiceCommandWords.isStop(s), "expected stop for \"\(s)\"")
            XCTAssertFalse(VoiceCommandWords.isClose(s), "stop must not close: \"\(s)\"")
            XCTAssertFalse(endsConversation(s), "stop must not end conversation: \"\(s)\"")
            XCTAssertEqual(classify(s), "stop", "classification of \"\(s)\"")
        }
    }

    func testCloseCommandsAreNotStop() {
        let phrases: [String] = [
            "close", "Kestrel, close", "goodbye", "that\u{2019}s all",
            "Stop listening", "Kestrel, stop listening", "I'm done",
        ]
        for s in phrases {
            XCTAssertFalse(VoiceCommandWords.isStop(s), "close must not be stop: \"\(s)\"")
            XCTAssertTrue(VoiceCommandWords.isClose(s), "expected close for \"\(s)\"")
            XCTAssertEqual(classify(s), "close", "classification of \"\(s)\"")
        }
    }

    func testStopAndCloseSetsDoNotOverlap() {
        let stopSamples: [String] = [
            "stop", "cancel", "never mind", "nevermind", "wait", "halt", "abort", "stop it",
            "stop that", "stop now", "stop please", "cancel that", "cancel it", "stop talking",
        ]
        let closeSamples: [String] = [
            "close", "close voice", "close listening", "close the mic", "close mic",
            "goodbye", "good bye", "bye", "bye bye", "that's all", "stop listening", "I'm done",
            "go to sleep", "end conversation", "close conversation",
        ]
        for s in stopSamples {
            XCTAssertFalse(VoiceCommandWords.isClose(s), "stop phrase must not close: \"\(s)\"")
        }
        for s in closeSamples {
            XCTAssertFalse(VoiceCommandWords.isStop(s), "close phrase must not stop: \"\(s)\"")
        }
    }

    func testConversationFlowSequence() {
        // A sequence of utterances in one listening session, with the expected handling for each.
        let flow: [(String, String)] = [
            ("Kestrel, what's the weather", "command"),
            ("stop", "stop"),
            ("Kestrel, open Safari", "command"),
            ("close Chrome", "command"),
            ("hey kestrel, cancel that", "stop"),
            ("Kestrel, that\u{2019}s all", "close"),
        ]
        for (utterance, expected) in flow {
            XCTAssertEqual(classify(utterance), expected, "classification of \"\(utterance)\"")
        }
        // After "close", the session should end: the loop would not read anything further.
        XCTAssertTrue(endsConversation("Kestrel, that\u{2019}s all"))
    }

    // MARK: - Wake word with close

    func testStripWakeWordLeavesCommandForClose() {
        XCTAssertEqual(VoiceCommandWords.stripWakeWord("Kestrel, close", wakeWord: wake), "close")
        XCTAssertEqual(VoiceCommandWords.stripWakeWord("Hey Kestrel, close it.", wakeWord: wake), "close it")
        XCTAssertEqual(VoiceCommandWords.stripWakeWord("hey kestrel close", wakeWord: wake), "close")
        XCTAssertEqual(VoiceCommandWords.stripWakeWord("OK Kestrel, that\u{2019}s all.", wakeWord: wake),
                       "that\u{2019}s all")
        XCTAssertEqual(VoiceCommandWords.stripWakeWord("Okay Kestrel goodbye!", wakeWord: wake), "goodbye")
        XCTAssertEqual(VoiceCommandWords.stripWakeWord("Kestrel.", wakeWord: wake), "")
        XCTAssertEqual(VoiceCommandWords.stripWakeWord("Hey Kestrel", wakeWord: wake), "")
        XCTAssertEqual(VoiceCommandWords.stripWakeWord("KESTREL CLOSE", wakeWord: wake)?.lowercased(), "close")
        // Fixed (was finding F2, not asserted): a comma after the greeting ("Hey, Kestrel") is not
        // handled, so the wake word is missed. Expected "close", actual nil. isClose("Hey, Kestrel, close")
        // is true, so the two helpers disagree.
        XCTAssertEqual(VoiceCommandWords.stripWakeWord("Hey, Kestrel close", wakeWord: wake), "close")
        // Fixed (was finding F3, not asserted): two spaces after the greeting make the wake word miss.
        // Expected "close", actual nil.
        XCTAssertEqual(VoiceCommandWords.stripWakeWord("Hey  Kestrel close", wakeWord: wake), "close")
    }

    func testStripWakeWordRejectsNonWakeInput() {
        XCTAssertNil(VoiceCommandWords.stripWakeWord("close", wakeWord: wake))
        XCTAssertNil(VoiceCommandWords.stripWakeWord("close Kestrel", wakeWord: wake))
        XCTAssertNil(VoiceCommandWords.stripWakeWord("Kestrels close", wakeWord: wake))
        XCTAssertNil(VoiceCommandWords.stripWakeWord("Kestrel2 close", wakeWord: wake))
        XCTAssertNil(VoiceCommandWords.stripWakeWord("Hey close", wakeWord: wake))
        XCTAssertNil(VoiceCommandWords.stripWakeWord("Kestrel close", wakeWord: ""))
        XCTAssertNil(VoiceCommandWords.stripWakeWord("Kestrel close", wakeWord: "   "))
    }

    func testWakeWordAndCloseCombinations() {
        let closes: [String] = [
            "Kestrel, close", "Hey Kestrel, close", "close Kestrel",
            "OK Kestrel, goodbye", "Kestrel, that\u{2019}s all", "Kestrel, I\u{2019}m done",
            "Kestrel, stop listening", "hey kestrel, close the mic.",
        ]
        for s in closes {
            XCTAssertTrue(endsConversation(s), "expected conversation to end for \"\(s)\"")
        }
        let notCloses: [String] = [
            "Kestrel, close Chrome", "Kestrel, close all tabs", "Kestrel, end the call",
            "Kestrel open Instagram in Chrome", "Kestrels close", "Kestrel2 close", "hey close",
            "close Chrome Kestrel",
        ]
        for s in notCloses {
            XCTAssertFalse(endsConversation(s), "must not end conversation: \"\(s)\"")
        }
    }

    // MARK: - Helper internals (normalize, withoutName)

    func testNormalizeCollapsesSpacesAndStripsPunctuation() {
        XCTAssertEqual(VoiceCommandWords.normalize("  Hello,   WORLD!  "), "hello world")
        XCTAssertEqual(VoiceCommandWords.normalize("that\u{2019}s all"), "that s all")
        XCTAssertEqual(VoiceCommandWords.normalize("I'm done"), "i m done")
        XCTAssertEqual(VoiceCommandWords.normalize("a\tb\nc"), "a b c")
        XCTAssertEqual(VoiceCommandWords.normalize("close-it"), "close it")
        XCTAssertEqual(VoiceCommandWords.normalize("Kestrel, 2 close"), "kestrel 2 close")
        XCTAssertEqual(VoiceCommandWords.normalize(""), "")
        XCTAssertEqual(VoiceCommandWords.normalize("!!!"), "")
    }

    func testWithoutNameRemovesNameOnly() {
        XCTAssertEqual(VoiceCommandWords.withoutName("Hey Kestrel, close."), "close")
        XCTAssertEqual(VoiceCommandWords.withoutName("close Kestrel"), "close")
        XCTAssertEqual(VoiceCommandWords.withoutName("Okay Kestrel close"), "close")
        XCTAssertEqual(VoiceCommandWords.withoutName("OK Kestrel, goodbye"), "goodbye")
        XCTAssertEqual(VoiceCommandWords.withoutName("close Chrome"), "close chrome")
        XCTAssertEqual(VoiceCommandWords.withoutName("Kestrel"), "kestrel")
    }

    // "close it", "exit", "end" and "dismiss" are too easily meant as tasks ("open Safari" … "close it").
    func testAmbiguousWordsAreTasksNotClose() {
        for s in ["close it", "Close it.", "exit", "Exit!", "end", "End.", "dismiss", "Kestrel, exit"] {
            XCTAssertFalse(VoiceCommandWords.isClose(s), "must be a task: \"\(s)\"")
        }
    }

    // While Kestrel waits for an answer, only an unmistakable phrase ends the conversation.
    func testExplicitCloseWhileAnswering() {
        for s in ["close", "Kestrel, close", "goodbye", "Bye!", "stop listening", "close Kestrel"] {
            XCTAssertTrue(VoiceCommandWords.isExplicitClose(s), s)
        }
        for s in ["I'm done", "that's all", "go to sleep", "done", "close Chrome"] {
            XCTAssertFalse(VoiceCommandWords.isExplicitClose(s), s)
        }
    }
}
