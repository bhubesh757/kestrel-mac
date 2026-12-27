import Foundation
import KestrelCore

/// Streams planner replies from OpenAI, or any server with the same Chat Completions API.
struct OpenAIClient: PlannerModel {
    let provider: LLMProvider
    let model: String
    let apiKey: String
    let baseURL: String

    func stream(system: String, turns: [ChatTurn]) -> AsyncThrowingStream<String, Error> {
        ProviderStream.run(who: provider.serviceName, apiKey: apiKey, request: {
            var req = URLRequest(url: try ProviderSupport.endpoint(base: baseURL, path: "chat/completions", provider: provider))
            req.httpMethod = "POST"
            // A local model can take minutes to load before its first token.
            req.timeoutInterval = provider == .openaiCompatible ? 300 : 90
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if !apiKey.isEmpty { req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
            req.httpBody = try OpenAIChatAPI.requestBody(model: model, system: system, turns: turns,
                                                      images: provider.acceptsImages && LLMProvider.acceptsImages(model: model))
            return req
        }, parse: { try OpenAIChatAPI.texts(fromSSELine: $0) })
    }

    /// Lists the server's models; also a quick key check. Not every listed model accepts images.
    static func listModels(provider: LLMProvider, apiKey: String, baseURL: String) async throws -> [String] {
        var req = URLRequest(url: try ProviderSupport.endpoint(base: baseURL, path: "models", provider: provider))
        req.timeoutInterval = 20
        if !apiKey.isEmpty { req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let msg = GeminiAPI.errorMessage(from: data) ?? String(decoding: data.prefix(300), as: UTF8.self)
            throw ProviderError.http(provider.serviceName, status, ProviderSupport.redact(msg, key: apiKey))
        }
        return OpenAIChatAPI.modelIDs(fromListResponse: data)
    }
}
