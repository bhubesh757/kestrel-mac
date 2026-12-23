import Foundation
import KestrelCore

enum PlannerFactory {
    /// The planner for one provider and model, metered so each call shows in Settings › Usage.
    static func make(provider: LLMProvider, model: String, key: String, baseURL: String) -> any PlannerModel {
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = name.isEmpty ? provider.defaultModel : name
        return MeteredPlanner(wrapping: makeRaw(provider: provider, model: resolved, key: key, baseURL: baseURL),
                              label: label(provider: provider, model: resolved),
                              provider: provider.serviceName, model: resolved,
                              report: UsageStore.sink)
    }

    /// The bare client, without metering.
    static func makeRaw(provider: LLMProvider, model: String, key: String, baseURL: String) -> any PlannerModel {
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = name.isEmpty ? provider.defaultModel : name
        switch provider {
        case .gemini:
            return GeminiClient(model: model, apiKey: key)
        case .anthropic:
            return AnthropicClient(model: model, apiKey: key, baseURL: provider.defaultBaseURL)
        default:
            // Every other provider speaks the OpenAI Chat Completions API.
            return OpenAIClient(provider: provider, model: model, apiKey: key,
                                baseURL: provider.editableBaseURL ? baseURL : provider.defaultBaseURL)
        }
    }

    /// The name shown when Kestrel switches models, e.g. "Groq · meta-llama/llama-4-scout-17b-16e-instruct".
    static func label(provider: LLMProvider, model: String) -> String {
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(provider.serviceName) · \(name.isEmpty ? provider.defaultModel : name)"
    }

    /// Gemini's lighter model has its own free quota, so it is worth a try when the main one runs out.
    static let geminiBackupModel = "gemini-3.5-flash-lite"

    /// The auto-switch chain: `primary` first, then each provider in `order` that has a saved key
    /// (an entry with the same provider and model as one already in the chain is skipped).
    /// The local server joins only when `includeLocal` is on. Each entry uses that provider's own saved model and URL.
    static func makeChain(primary: LLMProvider, primaryModel: String, primaryKey: String, primaryBaseURL: String,
                          order: [LLMProvider], includeLocal: Bool,
                          key: (LLMProvider) -> String?,
                          model: (LLMProvider) -> String,
                          baseURL: (LLMProvider) -> String) -> [FallbackEntry] {
        var entries: [FallbackEntry] = []
        func add(_ p: LLMProvider, _ m: String, _ k: String, _ u: String) {
            // The same provider and model may come up twice (task routing puts one first); keep the first.
            guard !entries.contains(where: { $0.label == label(provider: p, model: m) }) else { return }
            entries.append(FallbackEntry(label: label(provider: p, model: m),
                                         planner: make(provider: p, model: m, key: k, baseURL: u)))
            let trimmed = m.trimmingCharacters(in: .whitespacesAndNewlines)
            if p == .gemini && trimmed != geminiBackupModel
                && !entries.contains(where: { $0.label == label(provider: p, model: geminiBackupModel) }) {
                entries.append(FallbackEntry(label: label(provider: p, model: geminiBackupModel),
                                             planner: make(provider: p, model: geminiBackupModel, key: k, baseURL: u)))
            }
        }
        add(primary, primaryModel, primaryKey, primaryBaseURL)
        for p in order {
            if p == .openaiCompatible {
                guard includeLocal else { continue }
                add(p, model(p), key(p) ?? "", baseURL(p))
                continue
            }
            guard let k = key(p), !k.isEmpty else { continue }
            add(p, model(p), k, baseURL(p))
        }
        return entries
    }
}

/// The server-sent-events loop shared by the Claude and OpenAI-style clients.
enum ProviderStream {
    static func run(who: String, apiKey: String,
                    request: @escaping @Sendable () throws -> URLRequest,
                    parse: @escaping @Sendable (String) throws -> [String]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await URLSession.shared.bytes(for: try request())
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard status == 200 else {
                        var body = Data()
                        for try await b in bytes {
                            body.append(b)
                            if body.count > 64_000 { break }
                        }
                        // All three APIs use {"error": {"message": ...}}.
                        let msg = GeminiAPI.errorMessage(from: body) ?? String(decoding: body.prefix(300), as: UTF8.self)
                        throw ProviderError.http(who, status, ProviderSupport.redact(msg, key: apiKey))
                    }
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        for text in try parse(line) {
                            continuation.yield(text)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
