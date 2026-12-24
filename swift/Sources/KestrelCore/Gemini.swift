import Foundation

/// One message in the planner conversation.
public struct ChatTurn: Sendable, Equatable {
    public enum Role: String, Sendable { case user, model }
    public var role: Role
    public var text: String
    public var jpeg: Data?

    public init(role: Role, text: String, jpeg: Data? = nil) {
        self.role = role
        self.text = text
        self.jpeg = jpeg
    }
}

public enum GeminiError: Error, LocalizedError, Equatable {
    case badModelName
    case http(Int, String)
    case api(String)
    case blocked(String)

    public var errorDescription: String? {
        switch self {
        case .badModelName: return "The Gemini model name in Settings isn't valid."
        case .http(let code, let msg): return "Gemini answered HTTP \(code): \(msg)"
        case .api(let msg): return "Gemini error: \(msg)"
        case .blocked(let why): return "Gemini blocked the request (\(why))."
        }
    }
}

/// Builds and reads Gemini REST (generativelanguage.googleapis.com v1beta) payloads. No networking here.
public enum GeminiAPI {
    public static let base = "https://generativelanguage.googleapis.com/v1beta"
    public static let defaultModel = "gemini-3-flash-preview"

    public static func isValidModel(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 100 && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-._".contains($0)) }
    }

    public static func streamURL(model: String) throws -> URL {
        guard isValidModel(model), let url = URL(string: "\(base)/models/\(model):streamGenerateContent?alt=sse") else {
            throw GeminiError.badModelName
        }
        return url
    }

    public static let modelsURL = URL(string: "\(base)/models?pageSize=200")!

    public static func requestBody(system: String, turns: [ChatTurn], temperature: Double = 0.2,
                                   maxOutputTokens: Int = 8192) throws -> Data {
        // Nested literals carry explicit types: a mixed-type literal inside `Any` is a compile error.
        var contents: [[String: Any]] = []
        for t in turns {
            var parts: [[String: Any]] = [["text": t.text]]
            if let jpeg = t.jpeg, !jpeg.isEmpty {
                let inline: [String: String] = ["mimeType": "image/jpeg", "data": jpeg.base64EncodedString()]
                parts.append(["inlineData": inline])
            }
            let content: [String: Any] = ["role": t.role.rawValue, "parts": parts]
            contents.append(content)
        }
        let systemParts: [[String: String]] = [["text": system]]
        let generationConfig: [String: Any] = ["temperature": temperature, "maxOutputTokens": maxOutputTokens]
        let body: [String: Any] = [
            "systemInstruction": ["parts": systemParts] as [String: Any],
            "contents": contents,
            "generationConfig": generationConfig,
        ]
        return try JSONSerialization.data(withJSONObject: body, options: [])
    }

    /// Text deltas carried by one SSE line (`data: {...}`). Thought parts are skipped.
    public static func texts(fromSSELine line: String) throws -> [String] {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("data:") else { return [] }
        let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard !payload.isEmpty, payload != "[DONE]", let data = payload.data(using: .utf8) else { return [] }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw GeminiError.api("unreadable stream chunk")
        }
        if let err = obj["error"] as? [String: Any] {
            throw GeminiError.api((err["message"] as? String) ?? "unknown error")
        }
        if let fb = obj["promptFeedback"] as? [String: Any], let reason = fb["blockReason"] as? String {
            throw GeminiError.blocked(reason)
        }
        var out: [String] = []
        for cand in (obj["candidates"] as? [[String: Any]]) ?? [] {
            let parts = ((cand["content"] as? [String: Any])?["parts"] as? [[String: Any]]) ?? []
            for part in parts where (part["thought"] as? Bool) != true {
                if let t = part["text"] as? String { out.append(t) }
            }
            if let reason = cand["finishReason"] as? String, ["SAFETY", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII"].contains(reason) {
                throw GeminiError.blocked(reason)
            }
        }
        return out
    }

    /// The message of an error body like `{"error": {"code": 400, "message": "..."}}`.
    /// The model Google names in a "no longer available ... use models/<id>" error, if any.
    public static func replacementModel(from message: String) -> String? {
        guard let r = message.range(of: #"use models/[A-Za-z0-9._-]+"#, options: .regularExpression) else { return nil }
        var id = String(message[r].dropFirst("use models/".count))
        while id.hasSuffix(".") { id.removeLast() }
        return isValidModel(id) ? id : nil
    }

    public static func errorMessage(from data: Data) -> String? {
        guard let any = try? JSONSerialization.jsonObject(with: data) else { return nil }
        if let obj = any as? [String: Any], let err = obj["error"] as? [String: Any] {
            return err["message"] as? String
        }
        if let arr = any as? [[String: Any]], let err = arr.first?["error"] as? [String: Any] {
            return err["message"] as? String
        }
        return nil
    }

    /// Model ids from `GET /models` that can generate content, e.g. `gemini-2.5-flash`.
    public static func modelIDs(fromListResponse data: Data) -> [String] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = obj["models"] as? [[String: Any]] else { return [] }
        return models.compactMap { m in
            guard let name = m["name"] as? String,
                  let methods = m["supportedGenerationMethods"] as? [String],
                  methods.contains("generateContent") || methods.contains("streamGenerateContent") else { return nil }
            let id = name.hasPrefix("models/") ? String(name.dropFirst(7)) : name
            return id.hasPrefix("gemini") ? id : nil
        }.sorted()
    }

    /// Removes the key from any text before it is shown or logged (freefall's redact.py idea).
    public static func redact(_ text: String, key: String) -> String {
        var s = text
        if key.count >= 8 { s = s.replacingOccurrences(of: key, with: "[redacted]") }
        if let re = try? NSRegularExpression(pattern: #"AIza[0-9A-Za-z_\-]{20,}"#) {
            s = re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "[redacted]")
        }
        return s
    }
}
