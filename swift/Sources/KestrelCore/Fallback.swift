import Foundation

/// One planner in a fallback chain, with the name shown to the user.
public struct FallbackEntry: Sendable {
    public let label: String
    public let planner: any PlannerModel

    public init(label: String, planner: any PlannerModel) {
        self.label = label
        self.planner = planner
    }
}

public enum FallbackError: Error, LocalizedError, Equatable {
    /// Every planner failed. `tried` holds "label: reason" for each, `last` the final error's text.
    case exhausted(tried: [String], last: String)

    public var errorDescription: String? {
        switch self {
        case .exhausted(let tried, let last):
            return "Every model hit a limit or failed. Tried: \(tried.joined(separator: "; ")). Last error: \(last)"
        }
    }
}

/// A planner that moves to the next model when one runs out of free quota.
///
/// A switch happens only before any text of the reply arrived; once text was streamed the error is
/// passed on, so a reply never mixes two models. The switch is sticky: later calls start from the
/// planner that last worked. After the last entry it wraps around to the ones before the current
/// entry, since per-minute limits reset; when all of them failed it throws `FallbackError.exhausted`.
public final class FallbackPlanner: PlannerModel, @unchecked Sendable {
    public let entries: [FallbackEntry]
    /// Called with (from label, to label, reason) on each switch, from a background task.
    private let onSwitch: (@Sendable (String, String, String) -> Void)?
    /// When set, a call doesn't start on an entry whose label this returns true for (for example a model
    /// cooling down after a per-minute limit); it starts from the next one instead. Skipped entries are still
    /// tried last, so nothing is lost when every entry is cooling down.
    private let shouldSkip: (@Sendable (String) -> Bool)?
    private let lock = NSLock()
    private var current = 0

    public init(entries: [FallbackEntry], onSwitch: (@Sendable (String, String, String) -> Void)? = nil,
                shouldSkip: (@Sendable (String) -> Bool)? = nil) {
        precondition(!entries.isEmpty, "FallbackPlanner needs at least one planner")
        self.entries = entries
        self.onSwitch = onSwitch
        self.shouldSkip = shouldSkip
    }

    /// The index a call starts from: the current entry, or the first after it that `shouldSkip` lets through.
    private func startIndex() -> Int {
        let from = currentIndex
        guard let skip = shouldSkip, entries.count > 1 else { return from }
        for offset in 0..<entries.count {
            let index = (from + offset) % entries.count
            if !skip(entries[index].label) {
                if index != from {
                    setCurrent(index)
                    onSwitch?(entries[from].label, entries[index].label, "cooling down after a limit")
                }
                return index
            }
        }
        return from
    }

    /// The index of the planner the next call starts from.
    public var currentIndex: Int {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    /// The label of the planner the next call starts from.
    public var currentLabel: String { entries[currentIndex].label }

    private func setCurrent(_ i: Int) {
        lock.lock(); current = i; lock.unlock()
    }

    public func stream(system: String, turns: [ChatTurn]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let start = self.startIndex()
                let count = self.entries.count
                var tried: [String] = []
                var lastError: Error?
                for offset in 0..<count {
                    let index = (start + offset) % count
                    let entry = self.entries[index]
                    var yielded = false
                    do {
                        for try await text in entry.planner.stream(system: system, turns: turns) {
                            yielded = true
                            continuation.yield(text)
                        }
                        continuation.finish()
                        return
                    } catch {
                        lastError = error
                        if yielded || Task.isCancelled || error is CancellationError {
                            continuation.finish(throwing: error)
                            return
                        }
                        let limit = Self.isLimitError(error)
                        // Any model that can't serve (limit, retired model, rejected key) hands over to the next one.
                        guard count > 1, limit || Self.isUnavailableError(error) else {
                            continuation.finish(throwing: error)
                            return
                        }
                        let reason = limit ? "limit reached" : Self.shortReason(error)
                        tried.append("\(entry.label): \(reason)")
                        if offset + 1 < count {
                            let next = (index + 1) % count
                            self.setCurrent(next)
                            self.onSwitch?(entry.label, self.entries[next].label, reason)
                        }
                    }
                }
                let last = lastError.map { $0.localizedDescription } ?? "unknown error"
                if tried.count <= 1, let lastError {
                    continuation.finish(throwing: lastError)
                } else {
                    continuation.finish(throwing: FallbackError.exhausted(tried: tried, last: last))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Classifying errors

    /// HTTP status and message, when the error carries them.
    static func details(_ error: Error) -> (code: Int?, message: String) {
        if let e = error as? ProviderError {
            switch e {
            case .http(_, let code, let msg): return (code, msg)
            case .api(_, let msg): return (nil, msg)
            default: return (nil, e.localizedDescription)
            }
        }
        if let e = error as? GeminiError {
            switch e {
            case .http(let code, let msg): return (code, msg)
            case .api(let msg): return (nil, msg)
            default: return (nil, e.localizedDescription)
            }
        }
        let text = error.localizedDescription
        // "... answered HTTP 429: ..." from any other wrapper.
        if let r = text.range(of: #"HTTP (\d{3})"#, options: .regularExpression) {
            let code = Int(text[r].dropFirst(5))
            return (code, text)
        }
        return (nil, text)
    }

    /// True when the service refused because a quota, rate limit or credit balance ran out.
    public static func isLimitError(_ error: Error) -> Bool {
        let (code, message) = details(error)
        let text = (message + " " + error.localizedDescription).lowercased()
        if code == 429 { return true }
        if code == 402 || code == 403 {
            if ["quota", "credit", "limit", "billing"].contains(where: { text.contains($0) }) { return true }
        }
        let phrases = ["quota", "rate limit", "rate-limit", "ratelimit", "resource_exhausted",
                       "exceeded", "too many requests", "http 429", "insufficient credits", "out of credits"]
        return phrases.contains { text.contains($0) }
    }

    /// A few words on why a planner couldn't serve, for the switch note.
    static func shortReason(_ error: Error) -> String {
        let (code, message) = details(error)
        let text = message.lowercased()
        if code == 401 || code == 403 || text.contains("api key") || text.contains("user not found") { return "key rejected" }
        if code == 404 || text.contains("no longer available") || text.contains("not found") { return "model unavailable" }
        if error is URLError { return "can't connect" }
        return code.map { "error \($0)" } ?? "unavailable"
    }

    /// True when a planner can't serve at all (bad key, retired or unknown model, bad URL, server down).
    /// The chain then moves on; the switch note says why, so the user can fix the key or model.
    public static func isUnavailableError(_ error: Error) -> Bool {
        if let e = error as? ProviderError, e == .badBaseURL || e == .accountIDMissing { return true }
        if let e = error as? GeminiError, e == .badModelName { return true }
        if error is URLError { return true }
        let (code, message) = details(error)
        // 410: a retired model. 502/503: the service is down or overloaded (NVIDIA's free tier
        // answers 503 "content safety screening is temporarily unavailable" often), so try the next one.
        if let code, [400, 401, 403, 404, 410, 502, 503].contains(code) { return true }
        let text = message.lowercased()
        return ["model not found", "does not exist", "not supported", "does not support", "must be a string", "image",
                "no longer available", "user not found", "invalid api key", "unauthorized"]
            .contains { text.contains($0) }
    }
}
