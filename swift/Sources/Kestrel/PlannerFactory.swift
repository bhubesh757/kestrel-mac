import Foundation
import KestrelCore

enum PlannerFactory {
    static func make(provider: LLMProvider, model: String, key: String, baseURL: String) -> any PlannerModel {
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
