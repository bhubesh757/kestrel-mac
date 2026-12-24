import Foundation
import KestrelCore

/// Streams planner replies from the Gemini REST API (server-sent events).
struct GeminiClient: PlannerModel {
    let model: String
    let apiKey: String

    func stream(system: String, turns: [ChatTurn]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var model = self.model
                    var swapped = false
                    retired: while true {
                    var req = URLRequest(url: try GeminiAPI.streamURL(model: model))
                    req.httpMethod = "POST"
                    req.timeoutInterval = 90
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
                    req.httpBody = try GeminiAPI.requestBody(system: system, turns: turns)

                    let (bytes, response) = try await URLSession.shared.bytes(for: req)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard status == 200 else {
                        var body = Data()
                        for try await b in bytes {
                            body.append(b)
                            if body.count > 64_000 { break }
                        }
                        let msg = GeminiAPI.errorMessage(from: body) ?? String(decoding: body.prefix(300), as: UTF8.self)
                        // Google retires models and names the successor: use it instead of failing.
                        if status == 404, !swapped, let next = GeminiAPI.replacementModel(from: msg), next != model {
                            model = next
                            swapped = true
                            continue retired
                        }
                        throw GeminiError.http(status, GeminiAPI.redact(msg, key: apiKey))
                    }
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        for text in try GeminiAPI.texts(fromSSELine: line) {
                            continuation.yield(text)
                        }
                    }
                    break retired
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Lists Gemini models this key can use; also a quick key check.
    static func listModels(apiKey: String) async throws -> [String] {
        var req = URLRequest(url: GeminiAPI.modelsURL)
        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        req.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let msg = GeminiAPI.errorMessage(from: data) ?? "no details"
            throw GeminiError.http(status, GeminiAPI.redact(msg, key: apiKey))
        }
        return GeminiAPI.modelIDs(fromListResponse: data)
    }
}
