import Foundation

/// The LLM services Kestrel can use as its planner.
/// Every case but Gemini and Anthropic speaks the OpenAI Chat Completions API.
public enum LLMProvider: String, CaseIterable, Sendable {
    case gemini, anthropic, openai
    // Hosted services with a free tier, each with its own key.
    case groq, openrouter, githubModels, sambanova, mistral, cloudflare, nvidia, huggingface, cohere
    // Any other server, local or hosted: the user enters the base URL.
    case openaiCompatible

    /// The service's own name, used in error messages.
    public var serviceName: String {
        switch self {
        case .gemini: return "Google Gemini"
        case .anthropic: return "Anthropic Claude"
        case .openai: return "OpenAI"
        case .groq: return "Groq"
        case .openrouter: return "OpenRouter"
        case .githubModels: return "GitHub Models"
        case .sambanova: return "SambaNova"
        case .mistral: return "Mistral"
        case .cloudflare: return "Cloudflare Workers AI"
        case .nvidia: return "NVIDIA"
        case .huggingface: return "Hugging Face"
        case .cohere: return "Cohere"
        case .openaiCompatible: return "The model server"
        }
    }

    public var displayName: String {
        switch self {
        case .openaiCompatible: return "OpenAI-compatible (Ollama, LM Studio, other)"
        case .gemini, .groq, .openrouter, .githubModels, .sambanova, .mistral, .cloudflare, .nvidia, .huggingface, .cohere:
            return "\(serviceName) (free tier)"
        case .anthropic, .openai: return serviceName
        }
    }

    public var defaultModel: String { suggestedModels[0] }

    /// Models known to accept images, best first. Services rename models often; the model field takes any id.
    public var suggestedModels: [String] {
        switch self {
        case .gemini: return [GeminiAPI.defaultModel, "gemini-3.5-flash-lite", "gemini-2.5-flash"]
        case .anthropic: return ["claude-sonnet-5-6", "claude-haiku-5-5", "claude-opus-5-6"]
        case .openai: return ["gpt-5.1", "gpt-4.1-mini"]
        // Groq removed the Llama 4 models (404 as of 2026-12-24); these answer and are text-only.
        case .groq: return ["openai/gpt-oss-120b", "qwen/qwen3.8-27b", "openai/gpt-oss-20b"]
        // Free models that take images, as OpenRouter listed them on 2026-12-24.
        case .openrouter: return ["google/gemma-4-31b-it:free", "nvidia/nemotron-3.5-super-vl:free", "google/gemma-4-26b-a4b-it:free"]
        case .githubModels: return ["openai/gpt-4.1-mini", "openai/gpt-4.1", "openai/gpt-4o"]
        case .sambanova: return ["Llama-4-Maverick-17B-128E-Instruct"]
        case .mistral: return ["mistral-small-latest", "pixtral-12b-2409", "pixtral-large-latest"]
        case .cloudflare: return ["@cf/meta/llama-4-scout-17b-16e-instruct", "@cf/meta/llama-3.2-11b-vision-instruct"]
        // NVIDIA retired the Llama 4 models on 2026-07-27. Measured 2026-12-24 on the free tier: Nemotron 3.5
        // Lightning and Nano Omni answer in 2-6 s; Inkling 2 takes 30-55 s and often returns 503.
        case .nvidia: return ["nvidia/nemotron-3.5-lightning-30b-a3b", "nvidia/nemotron-3-nano-omni-30b-a3b-reasoning",
                              "nvidia/nemotron-3.5-super-vl-120b-a12b",
                              "thinkingmachines/inkling-2-mini", "thinkingmachines/inkling-2-small"]
        case .huggingface: return ["Qwen/Qwen2.5-VL-7B-Instruct", "Qwen/Qwen2.5-VL-72B-Instruct"]
        case .cohere: return ["c4ai-aya-vision-32b", "c4ai-aya-vision-8b"]
        case .openaiCompatible: return ["qwen2.5vl:3b", "gemma3:4b", "llama3.2-vision"]
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .gemini: return GeminiAPI.base
        case .anthropic: return "https://api.anthropic.com/v1"
        case .openai: return "https://api.openai.com/v1"
        case .groq: return "https://api.groq.com/openai/v1"
        case .openrouter: return "https://openrouter.ai/api/v1"
        case .githubModels: return "https://models.github.ai/inference"
        case .sambanova: return "https://api.sambanova.ai/v1"
        case .mistral: return "https://api.mistral.ai/v1"
        case .cloudflare: return "https://api.cloudflare.com/client/v4/accounts/\(Self.accountPlaceholder)/ai/v1"
        case .nvidia: return "https://integrate.api.nvidia.com/v1"
        case .huggingface: return "https://router.huggingface.co/v1"
        case .cohere: return "https://api.cohere.ai/compatibility/v1"
        case .openaiCompatible: return "http://localhost:11434/v1"  // Ollama
        }
    }

    /// Stands in for the user's Cloudflare account id until they replace it.
    public static let accountPlaceholder = "ACCOUNT_ID"

    /// Where to get a key, shown as a link next to the key field.
    public var keyPage: String? {
        switch self {
        case .gemini: return "https://aistudio.google.com/apikey"
        case .anthropic: return "https://console.anthropic.com/settings/keys"
        case .openai: return "https://platform.openai.com/api-keys"
        case .groq: return "https://console.groq.com/keys"
        case .openrouter: return "https://openrouter.ai/settings/keys"
        case .githubModels: return "https://github.com/settings/personal-access-tokens"
        case .sambanova: return "https://cloud.sambanova.ai/apis"
        case .mistral: return "https://console.mistral.ai/api-keys"
        case .cloudflare: return "https://dash.cloudflare.com/profile/api-tokens"
        case .nvidia: return "https://build.nvidia.com"
        case .huggingface: return "https://huggingface.co/settings/tokens"
        case .cohere: return "https://dashboard.cohere.com/api-keys"
        case .openaiCompatible: return nil
        }
    }

    /// The order auto-switch tries providers in, after the one chosen in Settings: free tiers first, paid last.
    public static let defaultFallbackOrder: [LLMProvider] = [
        .gemini, .groq, .openrouter, .githubModels, .sambanova, .mistral, .nvidia,
        .huggingface, .cohere, .cloudflare, .openai, .anthropic, .openaiCompatible,
    ]

    /// A saved order read back: unknown names dropped, duplicates removed, missing providers appended.
    public static func fallbackOrder(fromRaw raw: [String]?) -> [LLMProvider] {
        var out: [LLMProvider] = []
        for r in raw ?? [] {
            if let p = LLMProvider(rawValue: r), !out.contains(p) { out.append(p) }
        }
        for p in defaultFallbackOrder where !out.contains(p) { out.append(p) }
        return out
    }

    /// Model ids a service has switched off, and what to use instead. Saved settings are moved over on load.
    public static let retiredModels: [String: String] = [
        "meta/llama-4-maverick-17b-128e-instruct": "nvidia/nemotron-3.5-lightning-30b-a3b",
        "meta/llama-4-scout-17b-16e-instruct": "nvidia/nemotron-3.5-lightning-30b-a3b",
        "gemini-2.5-flash-lite": "gemini-3.5-flash-lite",
        "gemini-2.5-flash": GeminiAPI.defaultModel,
        "meta-llama/llama-4-scout-17b-16e-instruct": "openai/gpt-oss-120b",
        "meta-llama/llama-4-maverick-17b-128e-instruct": "openai/gpt-oss-120b",
        "meta-llama/llama-4-maverick:free": "google/gemma-4-31b-it:free",
        "google/gemma-3-27b-it:free": "google/gemma-4-31b-it:free",
        "qwen/qwen2.5-vl-72b-instruct:free": "google/gemma-4-31b-it:free",
    ]

    /// `model`, or its replacement if the service has retired it.
    public static func replacingRetired(_ model: String) -> String {
        retiredModels[model.trimmingCharacters(in: .whitespacesAndNewlines)] ?? model
    }

    /// Reasoning models that think before answering; asked for low effort so the first words come sooner.
    public static let reasoningModelMarkers = ["inkling", "gpt-oss"]

    public static func isReasoningModel(_ model: String) -> Bool {
        let id = model.lowercased()
        return reasoningModelMarkers.contains { id.contains($0) }
    }

    /// Fragments of model ids known to take text only; screenshots are left out of their requests.
    public static let textOnlyModelMarkers = ["gpt-oss", "deepseek-r1", "qwen3-32b", "qwen3.8", "llama-3.3-70b", "kimi-k2",
                                              "llama-3.1-8b", "compound"]

    /// False for models known to reject image input. Unknown models are assumed to accept images.
    public static func acceptsImages(model: String) -> Bool {
        let id = model.lowercased()
        return !textOnlyModelMarkers.contains { id.contains($0) }
    }

    /// False where the service currently refuses image input whatever the model: NVIDIA's free tier
    /// answers every image request with 503 "content safety screening is temporarily unavailable".
    public var acceptsImages: Bool { self != .nvidia }

    /// Local servers usually need none; a key is still sent if one is saved.
    public var needsKey: Bool { self != .openaiCompatible }

    /// True for every provider reached through the OpenAI Chat Completions API.
    public var usesChatCompletions: Bool { self != .gemini && self != .anthropic }

    /// The user edits the base URL: any server address, or a URL with their account id in it.
    public var editableBaseURL: Bool { self == .openaiCompatible || self == .cloudflare }
}

public enum ProviderError: Error, LocalizedError, Equatable {
    case badBaseURL
    case accountIDMissing
    case http(String, Int, String)
    case api(String, String)

    public var errorDescription: String? {
        switch self {
        case .badBaseURL: return "The base URL in Settings isn't a valid http(s) address."
        case .accountIDMissing: return "Put your account id in place of \(LLMProvider.accountPlaceholder) in the base URL in Settings."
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
        if b.contains(LLMProvider.accountPlaceholder) { throw ProviderError.accountIDMissing }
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
            if let jpeg = t.jpeg, !jpeg.isEmpty {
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
    /// With `images` false (text-only models) screenshots are dropped and every message is a plain string.
    public static func requestBody(model: String, system: String, turns: [ChatTurn], images: Bool = true) throws -> Data {
        var messages: [[String: Any]] = [["role": "system", "content": system]]
        for t in turns {
            let role = t.role == .model ? "assistant" : "user"
            // A message without an image is a plain string: text-only models (Groq's gpt-oss, Llama 3.3)
            // reject the content-array form with "messages[n].content must be a string".
            guard images, t.role == .user, let jpeg = t.jpeg, !jpeg.isEmpty else {
                messages.append(["role": role, "content": t.text] as [String: Any])
                continue
            }
            let image: [String: String] = ["url": "data:image/jpeg;base64,\(jpeg.base64EncodedString())"]
            let content: [[String: Any]] = [["type": "text", "text": t.text],
                                            ["type": "image_url", "image_url": image] as [String: Any]]
            messages.append(["role": role, "content": content] as [String: Any])
        }
        var body: [String: Any] = ["model": model, "stream": true, "messages": messages]
        if LLMProvider.isReasoningModel(model) { body["reasoning_effort"] = "low" }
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

    /// Model ids from `GET /models`: `{"data": [{"id": ...}]}`, or a bare array as GitHub Models answers.
    public static func modelIDs(fromListResponse data: Data) -> [String] {
        guard let any = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let items = (any as? [String: Any])?["data"] as? [[String: Any]] ?? (any as? [[String: Any]]) ?? []
        return Array(Set(items.compactMap { $0["id"] as? String })).sorted()
    }
}
