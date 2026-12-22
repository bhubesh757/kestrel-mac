import Foundation
import KestrelCore

/// Streams planner replies from the Anthropic Messages API.
struct AnthropicClient: PlannerModel {
    let model: String
    let apiKey: String
    let baseURL: String

    func stream(system: String, turns: [ChatTurn]) -> AsyncThrowingStream<String, Error> {
        ProviderStream.run(who: "Claude", apiKey: apiKey, request: {
            var req = URLRequest(url: try ProviderSupport.endpoint(base: baseURL, path: "messages", provider: .anthropic))
            req.httpMethod = "POST"
            req.timeoutInterval = 90
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            req.setValue(AnthropicAPI.version, forHTTPHeaderField: "anthropic-version")
            req.httpBody = try AnthropicAPI.requestBody(model: model, system: system, turns: turns)
            return req
        }, parse: { try AnthropicAPI.texts(fromSSELine: $0) })
    }
}
