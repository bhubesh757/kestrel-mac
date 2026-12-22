import Foundation
import KestrelCore

/// Streams planner replies from OpenAI, or any server with the same Chat Completions API.
struct OpenAIClient: PlannerModel {
    let provider: LLMProvider
    let model: String
    let apiKey: String
    let baseURL: String

    func stream(system: String, turns: [ChatTurn]) -> AsyncThrowingStream<String, Error> {
        ProviderStream.run(who: provider == .openai ? "OpenAI" : "The model server", apiKey: apiKey, request: {
            var req = URLRequest(url: try ProviderSupport.endpoint(base: baseURL, path: "chat/completions", provider: provider))
            req.httpMethod = "POST"
            // A local model can take minutes to load before its first token.
            req.timeoutInterval = provider == .openaiCompatible ? 300 : 90
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if !apiKey.isEmpty { req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
            req.httpBody = try OpenAIChatAPI.requestBody(model: model, system: system, turns: turns)
            return req
        }, parse: { try OpenAIChatAPI.texts(fromSSELine: $0) })
    }
}
