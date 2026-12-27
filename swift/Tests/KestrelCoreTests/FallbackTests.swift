import Foundation
import XCTest
@testable import KestrelCore

/// A planner that yields `texts`, then throws `error` if set. Counts its calls.
private final class FakePlanner: PlannerModel, @unchecked Sendable {
    let texts: [String]
    let error: Error?
    private let lock = NSLock()
    private var _calls = 0
    var calls: Int { lock.lock(); defer { lock.unlock() }; return _calls }

    init(_ texts: [String] = [], error: Error? = nil) {
        self.texts = texts
        self.error = error
    }

    func stream(system: String, turns: [ChatTurn]) -> AsyncThrowingStream<String, Error> {
        lock.lock(); _calls += 1; lock.unlock()
        let texts = texts, error = error
        return AsyncThrowingStream { c in
            for t in texts { c.yield(t) }
            if let error { c.finish(throwing: error) } else { c.finish() }
        }
    }
}

private final class SwitchLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _items: [String] = []
    var items: [String] { lock.lock(); defer { lock.unlock() }; return _items }
    func add(_ s: String) { lock.lock(); _items.append(s); lock.unlock() }
}

final class FallbackTests: XCTestCase {
    private let rateLimited = ProviderError.http("Groq", 429, "Rate limit reached")

    private func collect(_ p: PlannerModel) async throws -> String {
        var out = ""
        for try await t in p.stream(system: "s", turns: [ChatTurn(role: .user, text: "hi")]) { out += t }
        return out
    }

    func testSwitchesOn429BeforeText() async throws {
        let a = FakePlanner(error: GeminiError.http(429, "RESOURCE_EXHAUSTED"))
        let b = FakePlanner(["hello"])
        let log = SwitchLog()
        let p = FallbackPlanner(entries: [FallbackEntry(label: "A", planner: a), FallbackEntry(label: "B", planner: b)],
                                onSwitch: { from, to, _ in log.add("\(from)->\(to)") })
        let text = try await collect(p)
        XCTAssertEqual(text, "hello")
        XCTAssertEqual(log.items, ["A->B"])
        XCTAssertEqual(p.currentLabel, "B")
    }

    func testNoSwitchAfterTextYielded() async {
        let a = FakePlanner(["partial"], error: rateLimited)
        let b = FakePlanner(["other"])
        let p = FallbackPlanner(entries: [FallbackEntry(label: "A", planner: a), FallbackEntry(label: "B", planner: b)])
        do {
            _ = try await collect(p)
            XCTFail("expected the error to pass through")
        } catch {
            XCTAssertEqual(error as? ProviderError, rateLimited)
        }
        XCTAssertEqual(b.calls, 0)
        XCTAssertEqual(p.currentIndex, 0)
    }

    func testStickyAfterSwitch() async throws {
        let a = FakePlanner(error: rateLimited)
        let b = FakePlanner(["ok"])
        let p = FallbackPlanner(entries: [FallbackEntry(label: "A", planner: a), FallbackEntry(label: "B", planner: b)])
        _ = try await collect(p)
        _ = try await collect(p)
        XCTAssertEqual(a.calls, 1)
        XCTAssertEqual(b.calls, 2)
    }

    func testRejectedKeyOnPrimarySwitchesToNext() async throws {
        let a = FakePlanner(error: ProviderError.http("OpenRouter", 401, "User not found."))
        let b = FakePlanner(["ok"])
        let p = FallbackPlanner(entries: [FallbackEntry(label: "A", planner: a), FallbackEntry(label: "B", planner: b)])
        let text = try await collect(p)
        XCTAssertEqual(text, "ok")
        XCTAssertEqual(b.calls, 1)
        XCTAssertEqual(FallbackPlanner.shortReason(ProviderError.http("OpenRouter", 401, "User not found.")), "key rejected")
    }

    func testRetiredModelOnPrimarySwitchesToNext() async throws {
        let a = FakePlanner(error: GeminiError.http(404, "This model models/gemini-2.5-flash-lite is no longer available to new users."))
        let b = FakePlanner(["ok"])
        let p = FallbackPlanner(entries: [FallbackEntry(label: "A", planner: a), FallbackEntry(label: "B", planner: b)])
        let text = try await collect(p)
        XCTAssertEqual(text, "ok")
    }

    func testSingleEntryPassesItsOwnError() async {
        let a = FakePlanner(error: ProviderError.http("OpenAI", 401, "Invalid API key"))
        let p = FallbackPlanner(entries: [FallbackEntry(label: "A", planner: a)])
        do {
            _ = try await collect(p)
            XCTFail("expected the error to pass through")
        } catch {
            XCTAssertEqual(error as? ProviderError, .http("OpenAI", 401, "Invalid API key"))
        }
    }

    func testAgentDoesNotRetryClientErrors() {
        XCTAssertFalse(ModelErrors.isRetryable(ProviderError.http("OpenRouter", 401, "User not found.")))
        XCTAssertFalse(ModelErrors.isRetryable(GeminiError.http(404, "no longer available")))
        XCTAssertFalse(ModelErrors.isRetryable(FallbackError.exhausted(tried: ["a"], last: "x")))
        XCTAssertTrue(ModelErrors.isRetryable(ProviderError.http("Groq", 503, "overloaded")))
        XCTAssertTrue(ModelErrors.isRetryable(URLError(.networkConnectionLost)))
    }

    func testGeminiReplacementModelIsRead() {
        let msg = "This model models/gemini-2.5-flash-lite is no longer available to new users. Please update your code to use models/gemini-3.5-flash-lite for the latest features."
        XCTAssertEqual(GeminiAPI.replacementModel(from: msg), "gemini-3.5-flash-lite")
        XCTAssertNil(GeminiAPI.replacementModel(from: "Requested entity was not found."))
    }

    func testUnavailableBackupIsSkipped() async throws {
        let a = FakePlanner(error: rateLimited)
        let b = FakePlanner(error: ProviderError.http("Mistral", 404, "model not found"))
        let c = FakePlanner(["ok"])
        let p = FallbackPlanner(entries: [FallbackEntry(label: "A", planner: a), FallbackEntry(label: "B", planner: b),
                                          FallbackEntry(label: "C", planner: c)])
        let text = try await collect(p)
        XCTAssertEqual(text, "ok")
        XCTAssertEqual(p.currentLabel, "C")
    }

    func testExhaustedListsWhatWasTried() async {
        let a = FakePlanner(error: rateLimited)
        let b = FakePlanner(error: GeminiError.http(429, "quota"))
        let p = FallbackPlanner(entries: [FallbackEntry(label: "A", planner: a), FallbackEntry(label: "B", planner: b)])
        do {
            _ = try await collect(p)
            XCTFail("expected exhaustion")
        } catch let FallbackError.exhausted(tried, last) {
            XCTAssertEqual(tried, ["A: limit reached", "B: limit reached"])
            XCTAssertTrue(last.contains("429"))
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    func testIsLimitError() {
        XCTAssertTrue(FallbackPlanner.isLimitError(ProviderError.http("Groq", 429, "slow down")))
        XCTAssertTrue(FallbackPlanner.isLimitError(GeminiError.http(429, "x")))
        XCTAssertTrue(FallbackPlanner.isLimitError(ProviderError.http("OpenRouter", 402, "Insufficient credits")))
        XCTAssertTrue(FallbackPlanner.isLimitError(ProviderError.http("X", 403, "Monthly quota reached")))
        XCTAssertTrue(FallbackPlanner.isLimitError(ProviderError.api("The model server", "Rate limit exceeded")))
        XCTAssertTrue(FallbackPlanner.isLimitError(GeminiError.api("RESOURCE_EXHAUSTED")))
        XCTAssertFalse(FallbackPlanner.isLimitError(ProviderError.http("X", 403, "Forbidden")))
        XCTAssertFalse(FallbackPlanner.isLimitError(ProviderError.http("X", 401, "Invalid API key")))
        XCTAssertFalse(FallbackPlanner.isLimitError(ProviderError.badBaseURL))
        XCTAssertFalse(FallbackPlanner.isLimitError(URLError(.timedOut)))
    }
}

final class FallbackOrderTests: XCTestCase {
    func testDefaultOrderCoversEveryProvider() {
        XCTAssertEqual(Set(LLMProvider.defaultFallbackOrder), Set(LLMProvider.allCases))
        XCTAssertEqual(LLMProvider.fallbackOrder(fromRaw: nil), LLMProvider.defaultFallbackOrder)
    }

    func testSavedOrderIsRepaired() {
        let order = LLMProvider.fallbackOrder(fromRaw: ["groq", "bogus", "groq", "gemini"])
        XCTAssertEqual(Array(order.prefix(2)), [.groq, .gemini])
        XCTAssertEqual(order.count, LLMProvider.allCases.count)
    }
}

final class TextOnlyModelTests: XCTestCase {
    func testAcceptsImages() {
        XCTAssertFalse(LLMProvider.acceptsImages(model: "openai/gpt-oss-120b"))
        XCTAssertFalse(LLMProvider.acceptsImages(model: "openai/gpt-oss-20b"))
        XCTAssertFalse(LLMProvider.acceptsImages(model: "deepseek-r1-distill-llama-70b"))
        XCTAssertFalse(LLMProvider.acceptsImages(model: "llama-3.3-70b-versatile"))
        XCTAssertFalse(LLMProvider.acceptsImages(model: "moonshotai/Kimi-K2-Instruct"))
        XCTAssertTrue(LLMProvider.acceptsImages(model: "meta-llama/llama-4-scout-17b-16e-instruct"))
        XCTAssertTrue(LLMProvider.acceptsImages(model: "gemini-2.5-flash"))
        XCTAssertTrue(LLMProvider.groq.suggestedModels.contains("openai/gpt-oss-120b"))
        XCTAssertEqual(LLMProvider.groq.defaultModel, "openai/gpt-oss-120b")
        XCTAssertEqual(LLMProvider.replacingRetired("meta-llama/llama-4-scout-17b-16e-instruct"), "openai/gpt-oss-120b")
        XCTAssertEqual(LLMProvider.replacingRetired("gemini-2.5-flash"), GeminiAPI.defaultModel)
    }

    func testTextOnlyRequestDropsImages() throws {
        let turns = [ChatTurn(role: .user, text: "hi", jpeg: Data([0xFF, 0xD8])), ChatTurn(role: .model, text: "ok")]
        let data = try OpenAIChatAPI.requestBody(model: "openai/gpt-oss-120b", system: "s", turns: turns, images: false)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let messages = try XCTUnwrap(obj["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 3)
        XCTAssertEqual(messages[1]["content"] as? String, "hi")
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("image_url"))
        let withImages = try OpenAIChatAPI.requestBody(model: "x", system: "s", turns: turns)
        XCTAssertTrue(String(decoding: withImages, as: UTF8.self).contains("image_url"))
    }

    func testTurnWithoutImageIsPlainStringEvenForVisionModels() throws {
        let turns = [ChatTurn(role: .user, text: "a"), ChatTurn(role: .user, text: "b", jpeg: Data())]
        let data = try OpenAIChatAPI.requestBody(model: "meta-llama/llama-4-scout-17b-16e-instruct", system: "s", turns: turns)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let messages = try XCTUnwrap(obj["messages"] as? [[String: Any]])
        XCTAssertEqual(messages[1]["content"] as? String, "a")
        XCTAssertEqual(messages[2]["content"] as? String, "b")
    }

    func testChatRouteDefaultsToGptOss() {
        XCTAssertEqual(TaskRoute.defaultRoute(for: .chat), TaskRoute(provider: .groq, model: "openai/gpt-oss-120b"))
        XCTAssertNil(TaskRoute.defaultRoute(for: .complex).provider)
    }
}

final class FallbackImageErrorTests: XCTestCase {
    func testImageRejectionOnBackupIsUnavailable() {
        XCTAssertTrue(FallbackPlanner.isUnavailableError(ProviderError.http("Groq", 400, "messages[1].content must be a string")))
        XCTAssertTrue(FallbackPlanner.isUnavailableError(ProviderError.api("The model server", "model does not support images")))
        XCTAssertTrue(FallbackPlanner.isUnavailableError(ProviderError.http("NVIDIA", 503, "content safety screening is temporarily unavailable")))
        XCTAssertTrue(FallbackPlanner.isUnavailableError(ProviderError.http("NVIDIA", 410, "Gone")))
        XCTAssertFalse(FallbackPlanner.isLimitError(ProviderError.http("Groq", 400, "messages[1].content must be a string")))
    }

    func testRetiredNvidiaModelsMoveToNemotron() {
        XCTAssertEqual(LLMProvider.nvidia.defaultModel, "nvidia/nemotron-3.5-lightning-30b-a3b")
        XCTAssertTrue(LLMProvider.nvidia.suggestedModels.contains("thinkingmachines/inkling-2-mini"))
        XCTAssertFalse(LLMProvider.nvidia.acceptsImages)
        XCTAssertEqual(LLMProvider.replacingRetired("meta/llama-4-maverick-17b-128e-instruct"), "nvidia/nemotron-3.5-lightning-30b-a3b")
        XCTAssertEqual(LLMProvider.replacingRetired("gemini-2.5-flash-lite"), "gemini-3.5-flash-lite")
        XCTAssertEqual(LLMProvider.replacingRetired("openai/gpt-oss-120b"), "openai/gpt-oss-120b")
    }

    func testReasoningModelsAskForLowEffort() throws {
        let turns = [ChatTurn(role: .user, text: "hi")]
        let inkling = try OpenAIChatAPI.requestBody(model: "thinkingmachines/inkling-2-mini", system: "s", turns: turns)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: inkling) as? [String: Any])
        XCTAssertEqual(obj["reasoning_effort"] as? String, "low")
        let plain = try OpenAIChatAPI.requestBody(model: "mistral-small-latest", system: "s", turns: turns)
        let obj2 = try XCTUnwrap(JSONSerialization.jsonObject(with: plain) as? [String: Any])
        XCTAssertNil(obj2["reasoning_effort"])
    }

    func testPartialReplyText() {
        XCTAssertEqual(PartialReply.text(fromPartialLine: #"say "Hello wor"#), "Hello wor")
        XCTAssertEqual(PartialReply.text(fromPartialLine: #"done "It is 12\n and \"twelve\""#), "It is 12\n and \"twelve\"")
        XCTAssertEqual(PartialReply.text(fromPartialLine: "ask \u{201C}Which one"), "Which one")
        XCTAssertEqual(PartialReply.text(fromPartialLine: #"say "done" trailing"#), "done")
        XCTAssertNil(PartialReply.text(fromPartialLine: "click 5 5"))
        XCTAssertNil(PartialReply.text(fromPartialLine: "sa"))
        XCTAssertNil(PartialReply.text(fromPartialLine: "saying \"x"))
    }
}
