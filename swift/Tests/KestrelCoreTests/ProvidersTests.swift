import Foundation
import XCTest
@testable import KestrelCore

final class ProvidersTests: XCTestCase {
    private let turns = [
        ChatTurn(role: .user, text: "hi", jpeg: Data([0xFF, 0xD8])),
        ChatTurn(role: .model, text: "ok"),
    ]

    private func json(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testProviderDefaults() {
        XCTAssertEqual(LLMProvider.gemini.defaultModel, GeminiAPI.defaultModel)
        XCTAssertEqual(LLMProvider.anthropic.defaultModel, "claude-sonnet-5-6")
        XCTAssertFalse(LLMProvider.openaiCompatible.needsKey)
        XCTAssertTrue(LLMProvider.openai.needsKey)
        XCTAssertEqual(LLMProvider.openaiCompatible.defaultModel, "qwen2.5vl:3b")
    }

    func testFreeTierProviders() throws {
        for p in LLMProvider.allCases {
            XCTAssertFalse(p.suggestedModels.isEmpty, p.rawValue)
            XCTAssertEqual(p.defaultModel, p.suggestedModels[0])
            XCTAssertEqual(p.usesChatCompletions, p != .gemini && p != .anthropic, p.rawValue)
            if p != .openaiCompatible {
                XCTAssertTrue(p.needsKey, p.rawValue)
                XCTAssertNotNil(p.keyPage, p.rawValue)
                XCTAssertTrue(p.defaultBaseURL.hasPrefix("https://"), p.rawValue)
            }
        }
        XCTAssertEqual(Set(LLMProvider.allCases.map(\.displayName)).count, LLMProvider.allCases.count)
        XCTAssertEqual(try ProviderSupport.endpoint(base: "", path: "chat/completions", provider: .groq).absoluteString,
                       "https://api.groq.com/openai/v1/chat/completions")
        XCTAssertEqual(try ProviderSupport.endpoint(base: "", path: "chat/completions", provider: .githubModels).absoluteString,
                       "https://models.github.ai/inference/chat/completions")
        XCTAssertTrue(LLMProvider.cloudflare.editableBaseURL)
        XCTAssertFalse(LLMProvider.groq.editableBaseURL)
        XCTAssertThrowsError(try ProviderSupport.endpoint(base: "", path: "chat/completions", provider: .cloudflare)) { e in
            XCTAssertEqual(e as? ProviderError, .accountIDMissing)
        }
        XCTAssertEqual(try ProviderSupport.endpoint(base: "https://api.cloudflare.com/client/v4/accounts/abc123/ai/v1",
                                                    path: "chat/completions", provider: .cloudflare).absoluteString,
                       "https://api.cloudflare.com/client/v4/accounts/abc123/ai/v1/chat/completions")
    }

    func testOpenAIModelList() {
        let wrapped = Data(#"{"object":"list","data":[{"id":"b"},{"id":"a"},{"id":"a"}]}"#.utf8)
        XCTAssertEqual(OpenAIChatAPI.modelIDs(fromListResponse: wrapped), ["a", "b"])
        let bare = Data(#"[{"id":"openai/gpt-4.1"}]"#.utf8)
        XCTAssertEqual(OpenAIChatAPI.modelIDs(fromListResponse: bare), ["openai/gpt-4.1"])
        XCTAssertEqual(OpenAIChatAPI.modelIDs(fromListResponse: Data("nope".utf8)), [])
    }

    func testAnthropicBody() throws {
        let body = try json(try AnthropicAPI.requestBody(model: "m", system: "sys", turns: turns))
        XCTAssertEqual(body["model"] as? String, "m")
        XCTAssertEqual(body["system"] as? String, "sys")
        XCTAssertEqual(body["max_tokens"] as? Int, 4096)
        XCTAssertEqual(body["stream"] as? Bool, true)
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.compactMap { $0["role"] as? String }, ["user", "assistant"])
        let content = try XCTUnwrap(messages[0]["content"] as? [[String: Any]])
        XCTAssertEqual(content.compactMap { $0["type"] as? String }, ["image", "text"])
        let source = try XCTUnwrap(content[0]["source"] as? [String: String])
        XCTAssertEqual(source["type"], "base64")
        XCTAssertEqual(source["media_type"], "image/jpeg")
        XCTAssertEqual(source["data"], Data([0xFF, 0xD8]).base64EncodedString())
    }

    func testOpenAIBody() throws {
        let body = try json(try OpenAIChatAPI.requestBody(model: "m", system: "sys", turns: turns))
        XCTAssertEqual(body["stream"] as? Bool, true)
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.compactMap { $0["role"] as? String }, ["system", "user", "assistant"])
        XCTAssertEqual(messages[0]["content"] as? String, "sys")
        XCTAssertEqual(messages[2]["content"] as? String, "ok")
        let content = try XCTUnwrap(messages[1]["content"] as? [[String: Any]])
        XCTAssertEqual(content.compactMap { $0["type"] as? String }, ["text", "image_url"])
        let image = try XCTUnwrap(content[1]["image_url"] as? [String: String])
        XCTAssertEqual(image["url"], "data:image/jpeg;base64," + Data([0xFF, 0xD8]).base64EncodedString())
    }

    func testAnthropicStream() throws {
        let delta = #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"click"}}"#
        XCTAssertEqual(try AnthropicAPI.texts(fromSSELine: delta), ["click"])
        XCTAssertEqual(try AnthropicAPI.texts(fromSSELine: "event: content_block_delta"), [])
        XCTAssertEqual(try AnthropicAPI.texts(fromSSELine: #"data: {"type":"message_stop"}"#), [])
        let thinking = #"data: {"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"x"}}"#
        XCTAssertEqual(try AnthropicAPI.texts(fromSSELine: thinking), [])
        let error = #"data: {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#
        XCTAssertThrowsError(try AnthropicAPI.texts(fromSSELine: error)) { e in
            XCTAssertEqual(e as? ProviderError, .api("Claude", "Overloaded"))
        }
    }

    func testOpenAIStream() throws {
        XCTAssertEqual(try OpenAIChatAPI.texts(fromSSELine: #"data: {"choices":[{"delta":{"content":"a"}}]}"#), ["a"])
        XCTAssertEqual(try OpenAIChatAPI.texts(fromSSELine: #"data: {"choices":[{"delta":{"role":"assistant"}}]}"#), [])
        XCTAssertEqual(try OpenAIChatAPI.texts(fromSSELine: #"data: {"choices":[],"usage":{}}"#), [])
        XCTAssertEqual(try OpenAIChatAPI.texts(fromSSELine: "data: [DONE]"), [])
        XCTAssertThrowsError(try OpenAIChatAPI.texts(fromSSELine: #"data: {"error":{"message":"no such model"}}"#))
    }

    func testEndpointAndRedaction() throws {
        XCTAssertEqual(try ProviderSupport.endpoint(base: "", path: "chat/completions", provider: .openaiCompatible).absoluteString,
                       "http://localhost:11434/v1/chat/completions")
        XCTAssertEqual(try ProviderSupport.endpoint(base: "https://openrouter.ai/api/v1/", path: "chat/completions", provider: .openaiCompatible).absoluteString,
                       "https://openrouter.ai/api/v1/chat/completions")
        XCTAssertThrowsError(try ProviderSupport.endpoint(base: "ftp://x", path: "a", provider: .openaiCompatible))
        XCTAssertEqual(ProviderSupport.redact("bad sk-abcdefghijklmnop1234", key: ""), "bad [redacted]")
    }
}
