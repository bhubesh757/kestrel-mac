import Foundation

/// How much work a request needs, used to pick a faster or stronger model.
public enum TaskKind: String, CaseIterable, Sendable {
    /// A question or chat with nothing to do on screen.
    case chat
    /// One short action: open an app, go to a site, play, search.
    case simpleAction
    /// Several steps, forms, email, bookings or a long request.
    case complex

    public var title: String {
        switch self {
        case .chat: return "Questions and chat"
        case .simpleAction: return "Quick single actions"
        case .complex: return "Multi-step tasks"
        }
    }

    /// Used in the notice "Using X for a quick question".
    public var purpose: String {
        switch self {
        case .chat: return "a quick question"
        case .simpleAction: return "a quick action"
        case .complex: return "a multi-step task"
        }
    }
}

/// A small word-based guess at the kind of task. No model call; wrong guesses only cost speed,
/// because every kind can still act and the fallback chain stays behind it.
public enum TaskRouter {
    static let actionVerbs: Set<String> = [
        "open", "launch", "start", "close", "quit", "go", "navigate", "visit", "play", "pause", "search",
        "find", "click", "type", "write", "send", "reply", "email", "mail", "message", "book", "buy", "order",
        "fill", "submit", "create", "make", "add", "delete", "remove", "move", "copy", "paste", "save",
        "download", "upload", "install", "set", "turn", "switch", "change", "schedule", "post", "share",
        "rename", "scroll", "select", "sign", "log", "login", "show", "watch", "listen", "call", "text", "edit",
    ]
    static let complexWords: Set<String> = [
        "form", "forms", "email", "emails", "mail", "book", "booking", "reserve", "checkout", "purchase",
        "buy", "order", "compare", "summarize", "research", "every", "each", "all", "fill", "apply",
        "spreadsheet", "presentation", "schedule", "invoice", "report",
    ]
    static let questionStarts: Set<String> = [
        "what", "why", "how", "who", "when", "where", "which", "is", "are", "can", "could", "do", "does",
        "explain", "tell", "hi", "hello", "hey", "thanks", "thank", "good", "define", "describe",
    ]
    static let steppers = ["and then", "then ", " after that", " afterwards", " next ", "; ", " also "]

    public static func classify(_ task: String) -> TaskKind {
        let lower = task.lowercased()
        let words = lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" }).map(String.init)
        guard let first = words.first else { return .chat }
        let verbs = words.filter { actionVerbs.contains($0) }
        if words.count > 18 || steppers.contains(where: { lower.contains($0) }) { return .complex }
        if words.contains(where: { complexWords.contains($0) }) { return .complex }
        if Set(verbs).count >= 3 { return .complex }
        // "Can you open Safari" is an action; "What is DNS?" is a question.
        let politeAction = ["can", "could", "please", "pls"].contains(first) && words.count > 2
            && words.dropFirst().prefix(3).contains(where: { actionVerbs.contains($0) })
        if questionStarts.contains(first) && !politeAction { return .chat }
        if verbs.isEmpty { return lower.hasSuffix("?") || words.count <= 3 ? .chat : .simpleAction }
        return .simpleAction
    }
}

/// The model preferred for one kind of task. `provider == nil` means the main model chosen in Settings.
public struct TaskRoute: Equatable, Sendable {
    public var provider: LLMProvider?
    /// "" means that provider's own saved model.
    public var model: String

    public init(provider: LLMProvider?, model: String) {
        self.provider = provider
        self.model = model
    }

    public static func defaultRoute(for kind: TaskKind) -> TaskRoute {
        switch kind {
        // Text only, but strong and fast for questions; Kestrel still reads the screen's element list.
        case .chat: return TaskRoute(provider: .groq, model: "openai/gpt-oss-120b")
        case .simpleAction: return TaskRoute(provider: .gemini, model: "gemini-2.5-flash-lite")
        case .complex: return TaskRoute(provider: nil, model: "")
        }
    }
}
