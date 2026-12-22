import Foundation

/// The LLM services Kestrel can use as its planner.
public enum LLMProvider: String, CaseIterable, Sendable {
    case gemini, anthropic, openai, openaiCompatible

    public var displayName: String {
        switch self {
        case .gemini: return "Google Gemini"
        case .anthropic: return "Anthropic Claude"
        case .openai: return "OpenAI"
        case .openaiCompatible: return "OpenAI-compatible (Ollama, LM Studio, OpenRouter)"
        }
    }

    public var defaultModel: String {
        switch self {
        case .gemini: return GeminiAPI.defaultModel
        case .anthropic: return "claude-sonnet-5-6"
        case .openai: return "gpt-5.1"
        case .openaiCompatible: return "llama3.2-vision"
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .gemini: return GeminiAPI.base
        case .anthropic: return "https://api.anthropic.com/v1"
        case .openai: return "https://api.openai.com/v1"
        case .openaiCompatible: return "http://localhost:11434/v1"  // Ollama
        }
    }

    /// Local servers usually need none; a key is still sent if one is saved.
    public var needsKey: Bool { self != .openaiCompatible }
}

public enum ProviderError: Error, LocalizedError, Equatable {
    case badBaseURL
    case http(String, Int, String)
    case api(String, String)

    public var errorDescription: String? {
        switch self {
        case .badBaseURL: return "The base URL in Settings isn't a valid http(s) address."
        case .http(let who, let code, let msg): return "\(who) answered HTTP \(code): \(msg)"
        case .api(let who, let msg): return "\(who) error: \(msg)"
        }
    }
}

/// Helpers shared by the non-Gemini providers. No networking here.
public enum ProviderSupport {
    /// `base` + `/path`. An empty base means the provider's default.
    public static func endpoint(base: String, path: String, provider: LLMProvider) throws -> URL {
        var b = base.trimmingCharacters(in: .whitespacesAndNewlines)
        if b.isEmpty { b = provider.defaultBaseURL }
        while b.hasSuffix("/") { b.removeLast() }
        guard let url = URL(string: "\(b)/\(path)"), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil else {
            throw ProviderError.badBaseURL
        }
        return url
    }

    /// Removes the key, and anything shaped like one, before text is shown.
    public static func redact(_ text: String, key: String) -> String {
        var s = GeminiAPI.redact(text, key: key)
        if let re = try? NSRegularExpression(pattern: #"sk-[0-9A-Za-z_\-]{16,}"#) {
            s = re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "[redacted]")
        }
        return s
    }

    /// The JSON object of one SSE `data:` line, or nil for other lines and `[DONE]`.
    static func sseObject(_ line: String, who: String) throws -> [String: Any]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("data:") else { return nil }
        let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard !payload.isEmpty, payload != "[DONE]", let data = payload.data(using: .utf8) else { return nil }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProviderError.api(who, "unreadable stream chunk")
        }
        return obj
    }
}

/// Anthropic Messages API payloads.
public enum AnthropicAPI {
    public static let version = "2023-06-01"

    public static func requestBody(model: String, system: String, turns: [ChatTurn], maxTokens: Int = 4096) throws -> Data {
        var messages: [[String: Any]] = []
        for t in turns {
            var content: [[String: Any]] = []
            if let jpeg = t.jpeg {
                let source: [String: String] = ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]
                content.append(["type": "image", "source": source] as [String: Any])
            }
            // The API rejects empty text blocks.
            if !t.text.isEmpty { content.append(["type": "text", "text": t.text] as [String: Any]) }
            guard !content.isEmpty else { continue }
            let role = t.role == .model ? "assistant" : "user"
            messages.append(["role": role, "content": content] as [String: Any])
        }
        let body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "system": system,
            "stream": true,
            "messages": messages,
        ]
        return try JSONSerialization.data(withJSONObject: body, options: [])
    }

    /// Text deltas carried by one SSE line.
    public static func texts(fromSSELine line: String) throws -> [String] {
        guard let obj = try ProviderSupport.sseObject(line, who: "Claude") else { return [] }
        let type = obj["type"] as? String
        if type == "error" {
            let message = (obj["error"] as? [String: Any])?["message"] as? String
            throw ProviderError.api("Claude", message ?? "unknown error")
        }
        let delta = obj["delta"] as? [String: Any]
        if type == "message_delta", delta?["stop_reason"] as? String == "refusal" {
            throw ProviderError.api("Claude", "the model declined this request")
        }
        guard type == "content_block_delta", delta?["type"] as? String == "text_delta",
              let text = delta?["text"] as? String else { return [] }
        return [text]
    }
}

/// OpenAI Chat Completions payloads, also spoken by Ollama, LM Studio and OpenRouter.
public enum OpenAIChatAPI {
    public static func requestBody(model: String, system: String, turns: [ChatTurn]) throws -> Data {
        var messages: [[String: Any]] = [["role": "system", "content": system]]
        for t in turns {
            let role = t.role == .model ? "assistant" : "user"
            // Some local servers only take a plain string for earlier assistant replies.
            if t.role == .model && t.jpeg == nil {
                messages.append(["role": role, "content": t.text] as [String: Any])
                continue
            }
            var content: [[String: Any]] = [["type": "text", "text": t.text]]
            if let jpeg = t.jpeg {
                let image: [String: String] = ["url": "data:image/jpeg;base64,\(jpeg.base64EncodedString())"]
                content.append(["type": "image_url", "image_url": image] as [String: Any])
            }
            messages.append(["role": role, "content": content] as [String: Any])
        }
        let body: [String: Any] = ["model": model, "stream": true, "messages": messages]
        return try JSONSerialization.data(withJSONObject: body, options: [])
    }

    /// Text deltas carried by one SSE line.
    public static func texts(fromSSELine line: String) throws -> [String] {
        guard let obj = try ProviderSupport.sseObject(line, who: "The model server") else { return [] }
        if let err = obj["error"] {
            let message = ((err as? [String: Any])?["message"] as? String) ?? (err as? String)
            if !(err is NSNull) { throw ProviderError.api("The model server", message ?? "unknown error") }
        }
        let choice = (obj["choices"] as? [[String: Any]])?.first
        guard let text = (choice?["delta"] as? [String: Any])?["content"] as? String, !text.isEmpty else { return [] }
        return [text]
    }
}
