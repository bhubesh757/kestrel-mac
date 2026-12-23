import XCTest
@testable import KestrelCore

final class VoiceActivityTests: XCTestCase {
    /// Feeds `level` every 0.02s for `seconds`, returning events with times.
    private func feed(_ d: inout VoiceActivityDetector, level: Float, from t0: TimeInterval,
                      seconds: TimeInterval) -> (events: [VoiceActivityEvent], end: TimeInterval) {
        var events: [VoiceActivityEvent] = []
        var t = t0
        let end = t0 + seconds
        while t < end {
            if let e = d.process(level: level, at: t) { events.append(e) }
            t += 0.02
        }
        return (events, t)
    }

    func testSilenceProducesNoEvents() {
        var d = VoiceActivityDetector()
        XCTAssertTrue(feed(&d, level: 0.002, from: 0, seconds: 5).events.isEmpty)
    }

    func testSpeechThenSilenceEndsUtterance() {
        var d = VoiceActivityDetector()
        var r = feed(&d, level: 0.002, from: 0, seconds: 1)
        XCTAssertTrue(r.events.isEmpty)
        r = feed(&d, level: 0.1, from: r.end, seconds: 1.0)
        XCTAssertEqual(r.events, [.speechStarted])
        r = feed(&d, level: 0.002, from: r.end, seconds: 2.0)
        XCTAssertEqual(r.events.count, 1)
        if case .utteranceEnded(let duration)? = r.events.first {
            XCTAssertEqual(duration, 1.0, accuracy: 0.1)
        } else {
            XCTFail("expected utteranceEnded, got \(r.events)")
        }
    }

    func testShortBlipIsIgnored() {
        var d = VoiceActivityDetector()
        var r = feed(&d, level: 0.1, from: 0, seconds: 0.1)
        XCTAssertTrue(r.events.isEmpty)
        r = feed(&d, level: 0.002, from: r.end, seconds: 3)
        XCTAssertTrue(r.events.isEmpty)
    }

    func testShortPauseDoesNotEndUtterance() {
        var d = VoiceActivityDetector()
        var r = feed(&d, level: 0.1, from: 0, seconds: 1)
        XCTAssertEqual(r.events, [.speechStarted])
        r = feed(&d, level: 0.002, from: r.end, seconds: 0.6)
        XCTAssertTrue(r.events.isEmpty)
        r = feed(&d, level: 0.1, from: r.end, seconds: 0.5)
        XCTAssertTrue(r.events.isEmpty)
        r = feed(&d, level: 0.002, from: r.end, seconds: 2)
        XCTAssertEqual(r.events.count, 1)
    }

    func testTooLongUtteranceIsCut() {
        var d = VoiceActivityDetector(maxUtteranceSeconds: 5)
        let r = feed(&d, level: 0.1, from: 0, seconds: 8)
        XCTAssertEqual(r.events, [.speechStarted, .tooLong])
    }

    func testNoiseFloorAdaptsAndLoudRoomDoesNotTrigger() {
        var d = VoiceActivityDetector()
        // A steady hum at 0.02 first triggers (above 0.01), but a hum learned as floor must not.
        var d2 = VoiceActivityDetector(initialNoiseFloor: 0.02)
        let r = feed(&d2, level: 0.03, from: 0, seconds: 3)
        XCTAssertTrue(r.events.isEmpty)
        XCTAssertGreaterThan(d2.noiseFloor, 0.02)
        _ = feed(&d, level: 0.0, from: 0, seconds: 5)
        XCTAssertLessThan(d.noiseFloor, 0.003)
    }

    func testCanDetectSecondUtteranceAfterFirst() {
        var d = VoiceActivityDetector()
        var all: [VoiceActivityEvent] = []
        var t: TimeInterval = 0
        for _ in 0..<2 {
            var r = feed(&d, level: 0.1, from: t, seconds: 1); all += r.events; t = r.end
            r = feed(&d, level: 0.002, from: t, seconds: 2); all += r.events; t = r.end
        }
        XCTAssertEqual(all.count, 4)
        XCTAssertEqual(all[0], .speechStarted)
        XCTAssertEqual(all[2], .speechStarted)
    }

    func testIsStop() {
        for s in ["stop", "Stop.", "  CANCEL! ", "never mind", "Never mind.", "Kestrel, stop", "hey Kestrel stop", "stop it", "wait"] {
            XCTAssertTrue(VoiceCommandWords.isStop(s), s)
        }
        for s in ["", "stop the music app", "open Safari", "don't stop", "kestrel open notes", "stopwatch"] {
            XCTAssertFalse(VoiceCommandWords.isStop(s), s)
        }
    }

    func testStripWakeWord() {
        XCTAssertEqual(VoiceCommandWords.stripWakeWord("Kestrel, open Safari", wakeWord: "Kestrel"), "open Safari")
        XCTAssertEqual(VoiceCommandWords.stripWakeWord("hey kestrel open notes", wakeWord: "Kestrel"), "open notes")
        XCTAssertEqual(VoiceCommandWords.stripWakeWord("Kestrel", wakeWord: "Kestrel"), "")
        XCTAssertNil(VoiceCommandWords.stripWakeWord("open Safari", wakeWord: "Kestrel"))
        XCTAssertNil(VoiceCommandWords.stripWakeWord("Kestrels are birds", wakeWord: "Kestrel"))
        XCTAssertNil(VoiceCommandWords.stripWakeWord("hello", wakeWord: ""))
    }

    func testIsCloseEndsConversation() {
        for phrase in ["close", "Close.", "Kestrel, close", "close Kestrel", "Hey Kestrel close",
                       "goodbye", "Bye!", "that's all", "Thats all", "thank you, that's all",
                       "stop listening", "I'm done", "exit", "go to sleep"] {
            XCTAssertTrue(VoiceCommandWords.isClose(phrase), phrase)
        }
    }

    func testIsCloseLeavesTasksAlone() {
        for phrase in ["close Chrome", "close the tab", "close this window", "open Instagram in Chrome",
                       "stop", "say goodbye to Sam on WhatsApp", "exit full screen", ""] {
            XCTAssertFalse(VoiceCommandWords.isClose(phrase), phrase)
        }
    }

    func testStopIsNotClose() {
        XCTAssertTrue(VoiceCommandWords.isStop("stop"))
        XCTAssertFalse(VoiceCommandWords.isClose("stop"))
        XCTAssertFalse(VoiceCommandWords.isStop("close"))
    }
}
