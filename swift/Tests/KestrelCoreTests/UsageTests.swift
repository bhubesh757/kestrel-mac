import Foundation
import XCTest
@testable import KestrelCore

private final class ScriptedPlanner: PlannerModel, @unchecked Sendable {
    let texts: [String]
    let error: Error?

    init(_ texts: [String] = [], error: Error? = nil) {
        self.texts = texts
        self.error = error
    }

    func stream(system: String, turns: [ChatTurn]) -> AsyncThrowingStream<String, Error> {
        let texts = texts, error = error
        return AsyncThrowingStream { c in
            for t in texts { c.yield(t) }
            if let error { c.finish(throwing: error) } else { c.finish() }
        }
    }
}

private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _items: [UsageEvent] = []
    var items: [UsageEvent] { lock.lock(); defer { lock.unlock() }; return _items }
    func add(_ e: UsageEvent) { lock.lock(); _items.append(e); lock.unlock() }
}

final class UsageTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func event(_ provider: String, at date: Date, outcome: UsageOutcome = .ok,
                       latency: Double? = 1, inChars: Int = 400, outChars: Int = 100) -> UsageEvent {
        UsageEvent(label: "\(provider) · m", provider: provider, model: "m", start: date,
                   firstTokenLatency: latency, duration: 2, inputChars: inChars, outputChars: outChars,
                   image: false, outcome: outcome)
    }

    // MARK: Token estimate

    func testTokenEstimate() {
        XCTAssertEqual(UsageMath.tokens(fromChars: 0), 0)
        XCTAssertEqual(UsageMath.tokens(fromChars: 1), 1)
        XCTAssertEqual(UsageMath.tokens(fromChars: 4), 1)
        XCTAssertEqual(UsageMath.tokens(fromChars: 5), 2)
        XCTAssertEqual(UsageMath.tokens(fromChars: 400), 100)
        let turns = [ChatTurn(role: .user, text: "hello"), ChatTurn(role: .model, text: "hi")]
        XCTAssertEqual(UsageMath.inputChars(system: "abc", turns: turns), 10)
    }

    func testCompactNumbers() {
        XCTAssertEqual(UsageMath.compact(950), "950")
        XCTAssertEqual(UsageMath.compact(1200), "1.2k")
        XCTAssertEqual(UsageMath.compact(3_400_000), "3.4M")
    }

    // MARK: Aggregation

    func testAggregatesCountsPerProvider() {
        let events = [
            event("Groq", at: now, latency: 1),
            event("Groq", at: now, latency: 3),
            event("Groq", at: now, outcome: .limit, latency: nil, outChars: 0),
            event("Gemini", at: now, outcome: .error, latency: nil, outChars: 0),
            event("Gemini", at: now, outcome: .unavailable, latency: nil, outChars: 0),
            event("Groq", at: now.addingTimeInterval(-10 * 86_400)),  // before `since`
        ]
        let sums = UsageAggregator.summaries(events, since: now.addingTimeInterval(-3600))
        XCTAssertEqual(sums.map(\.provider), ["Groq", "Gemini"])
        let groq = sums[0]
        XCTAssertEqual(groq.requests, 3)
        XCTAssertEqual(groq.limitHits, 1)
        XCTAssertEqual(groq.errors, 0)
        XCTAssertEqual(groq.inputTokens, 300)
        XCTAssertEqual(groq.outputTokens, 50)
        XCTAssertEqual(groq.medianLatency, 2)
        XCTAssertEqual(groq.lastLimit, now)
        XCTAssertEqual(sums[1].errors, 2)
        XCTAssertNil(sums[1].medianLatency)

        let total = UsageAggregator.total(sums)
        XCTAssertEqual(total.requests, 5)
        XCTAssertEqual(total.limitHits, 1)
        XCTAssertEqual(total.errors, 2)
    }

    func testMedian() {
        XCTAssertNil(UsageAggregator.median([]))
        XCTAssertEqual(UsageAggregator.median([3, 1, 2]), 2)
        XCTAssertEqual(UsageAggregator.median([4, 1, 3, 2]), 2.5)
    }

    func testDailyCountsCoverSevenDays() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let events = [
            event("Groq", at: now),
            event("Groq", at: now.addingTimeInterval(-60)),
            event("Groq", at: now.addingTimeInterval(-86_400)),
            event("Gemini", at: now.addingTimeInterval(-6 * 86_400)),
            event("Gemini", at: now.addingTimeInterval(-8 * 86_400)),  // outside the window
        ]
        let counts = UsageAggregator.dailyCounts(events, days: 7, now: now, calendar: cal)
        XCTAssertEqual(counts.reduce(0) { $0 + $1.count }, 4)
        XCTAssertEqual(counts.last?.provider, "Groq")
        XCTAssertEqual(counts.last?.count, 2)
        XCTAssertEqual(counts.first?.provider, "Gemini")
    }

    func testPrunesOlderThanThirtyDays() {
        let events = [
            event("Groq", at: now),
            event("Groq", at: now.addingTimeInterval(-29 * 86_400)),
            event("Groq", at: now.addingTimeInterval(-31 * 86_400)),
        ]
        let kept = UsageAggregator.prune(events, now: now)
        XCTAssertEqual(kept.count, 2)
        XCTAssertTrue(kept.allSatisfy { $0.start >= now.addingTimeInterval(-30 * 86_400) })
    }

    func testEventRoundTripsThroughJSON() throws {
        let e = event("Groq", at: now, outcome: .limit)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let back = try dec.decode([UsageEvent].self, from: enc.encode([e]))
        XCTAssertEqual(back, [e])
    }

    // MARK: Cooldown

    func testCooldownExpires() {
        let t = CooldownTracker(interval: 60)
        XCTAssertFalse(t.isCoolingDown("Groq · m", now: now))
        t.noteLimit("Groq · m", at: now)
        XCTAssertTrue(t.isCoolingDown("Groq · m", now: now.addingTimeInterval(30)))
        XCTAssertEqual(t.remaining("Groq · m", now: now.addingTimeInterval(45)), 15, accuracy: 0.001)
        XCTAssertEqual(t.activeLabels(now: now.addingTimeInterval(1)), ["Groq · m"])
        XCTAssertFalse(t.isCoolingDown("Groq · m", now: now.addingTimeInterval(61)))
        XCTAssertFalse(t.isCoolingDown("Gemini · m", now: now))
        t.noteLimit("Gemini · m", at: now)
        t.reset()
        XCTAssertFalse(t.isCoolingDown("Gemini · m", now: now))
    }

    // MARK: Metering

    func testMeteredPlannerReportsSuccess() async throws {
        let log = EventLog()
        let p = MeteredPlanner(wrapping: ScriptedPlanner(["hel", "lo"]), label: "Groq · m", provider: "Groq", model: "m",
                               report: { log.add($0) })
        var out = ""
        let turns = [ChatTurn(role: .user, text: "12345678", jpeg: Data([1, 2, 3]))]
        for try await t in p.stream(system: "abcd", turns: turns) { out += t }
        XCTAssertEqual(out, "hello")
        XCTAssertEqual(log.items.count, 1)
        let e = try XCTUnwrap(log.items.first)
        XCTAssertEqual(e.outcome, .ok)
        XCTAssertEqual(e.outputChars, 5)
        XCTAssertEqual(e.inputChars, 12)
        XCTAssertEqual(e.inputTokens, 3)
        XCTAssertTrue(e.image)
        XCTAssertNotNil(e.firstTokenLatency)
        XCTAssertEqual(e.label, "Groq · m")
    }

    func testMeteredPlannerReportsLimitAndPassesErrorOn() async {
        let log = EventLog()
        let p = MeteredPlanner(wrapping: ScriptedPlanner(error: ProviderError.http("Groq", 429, "Rate limit reached")),
                               label: "Groq · m", provider: "Groq", model: "m", report: { log.add($0) })
        do {
            for try await _ in p.stream(system: "s", turns: []) {}
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(FallbackPlanner.isLimitError(error))
        }
        XCTAssertEqual(log.items.map(\.outcome), [.limit])
        XCTAssertEqual(log.items.first?.reason, "limit reached")
        XCTAssertNil(log.items.first?.firstTokenLatency)
    }

    func testClassify() {
        XCTAssertEqual(UsageMath.classify(ProviderError.http("Groq", 401, "Invalid API Key")).outcome, .unavailable)
        XCTAssertEqual(UsageMath.classify(ProviderError.http("Groq", 401, "Invalid API Key")).reason, "key rejected")
        XCTAssertEqual(UsageMath.classify(ProviderError.http("Groq", 500, "boom")).outcome, .error)
        XCTAssertEqual(UsageMath.classify(CancellationError()).outcome, .cancelled)
    }

    // MARK: Fallback skip

    func testFallbackSkipsCoolingDownEntryAtStart() async throws {
        let tracker = CooldownTracker(interval: 60)
        tracker.noteLimit("A")
        let p = FallbackPlanner(entries: [FallbackEntry(label: "A", planner: ScriptedPlanner(["from A"])),
                                          FallbackEntry(label: "B", planner: ScriptedPlanner(["from B"]))],
                                shouldSkip: { tracker.isCoolingDown($0) })
        var out = ""
        for try await t in p.stream(system: "s", turns: []) { out += t }
        XCTAssertEqual(out, "from B")
        XCTAssertEqual(p.currentLabel, "B")
    }

    func testFallbackStillTriesSkippedEntryLast() async throws {
        let p = FallbackPlanner(entries: [FallbackEntry(label: "A", planner: ScriptedPlanner(["from A"])),
                                          FallbackEntry(label: "B", planner: ScriptedPlanner(error: ProviderError.http("B", 429, "rate limit")))],
                                shouldSkip: { $0 == "A" })
        var out = ""
        for try await t in p.stream(system: "s", turns: []) { out += t }
        XCTAssertEqual(out, "from A")
    }

    func testFallbackAllSkippedStartsAtCurrent() async throws {
        let p = FallbackPlanner(entries: [FallbackEntry(label: "A", planner: ScriptedPlanner(["from A"])),
                                          FallbackEntry(label: "B", planner: ScriptedPlanner(["from B"]))],
                                shouldSkip: { _ in true })
        var out = ""
        for try await t in p.stream(system: "s", turns: []) { out += t }
        XCTAssertEqual(out, "from A")
    }
}
