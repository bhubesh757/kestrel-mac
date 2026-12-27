import Foundation

// MARK: Events

/// How one call to a model ended.
public enum UsageOutcome: String, Codable, Sendable, CaseIterable {
    case ok
    /// A quota, rate limit or credit balance ran out.
    case limit
    /// The model couldn't serve at all (bad key, retired model, can't connect).
    case unavailable
    case error
    /// The user stopped the task before any text arrived.
    case cancelled
}

/// One call to a model, as recorded for the Usage dashboard.
public struct UsageEvent: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    /// The fallback label, e.g. "Groq · openai/gpt-oss-120b".
    public var label: String
    /// The service name, e.g. "Groq".
    public var provider: String
    public var model: String
    public var start: Date
    /// Seconds from the request to the first text, nil when no text arrived.
    public var firstTokenLatency: Double?
    /// Seconds from the request to the end of the reply or the error.
    public var duration: Double
    /// Characters sent: system prompt plus the text of every turn.
    public var inputChars: Int
    /// Characters received.
    public var outputChars: Int
    /// True when a screenshot went with the request.
    public var image: Bool
    public var outcome: UsageOutcome
    /// A few words on what went wrong ("limit reached", "key rejected"), empty on success.
    public var reason: String

    public init(id: UUID = UUID(), label: String, provider: String, model: String, start: Date,
                firstTokenLatency: Double?, duration: Double, inputChars: Int, outputChars: Int,
                image: Bool, outcome: UsageOutcome, reason: String = "") {
        self.id = id
        self.label = label
        self.provider = provider
        self.model = model
        self.start = start
        self.firstTokenLatency = firstTokenLatency
        self.duration = duration
        self.inputChars = inputChars
        self.outputChars = outputChars
        self.image = image
        self.outcome = outcome
        self.reason = reason
    }

    /// Rough token counts (about four characters per token).
    public var inputTokens: Int { UsageMath.tokens(fromChars: inputChars) }
    public var outputTokens: Int { UsageMath.tokens(fromChars: outputChars) }
}

// MARK: Estimates and classification

public enum UsageMath {
    /// About four characters per token, rounded up; zero for no text.
    public static func tokens(fromChars chars: Int) -> Int {
        chars <= 0 ? 0 : (chars + 3) / 4
    }

    /// Characters in the system prompt and every turn's text.
    public static func inputChars(system: String, turns: [ChatTurn]) -> Int {
        turns.reduce(system.count) { $0 + $1.text.count }
    }

    /// Sorts an error into an outcome and a short reason, the way the fallback chain does.
    public static func classify(_ error: Error) -> (outcome: UsageOutcome, reason: String) {
        if error is CancellationError { return (.cancelled, "stopped") }
        if FallbackPlanner.isLimitError(error) { return (.limit, "limit reached") }
        if FallbackPlanner.isUnavailableError(error) { return (.unavailable, FallbackPlanner.shortReason(error)) }
        return (.error, FallbackPlanner.shortReason(error))
    }

    /// "950", "1.2k", "3.4M": compact counts for the dashboard.
    public static func compact(_ n: Int) -> String {
        if n < 1000 { return "\(n)" }
        if n < 1_000_000 { return String(format: "%.1fk", Double(n) / 1000) }
        return String(format: "%.1fM", Double(n) / 1_000_000)
    }
}

// MARK: Metering

/// Wraps a planner and reports one `UsageEvent` per call. The text stream and errors pass through unchanged.
public struct MeteredPlanner: PlannerModel {
    public let wrapped: any PlannerModel
    public let label: String
    public let provider: String
    public let model: String
    private let report: @Sendable (UsageEvent) -> Void
    private let clock: @Sendable () -> Date

    public init(wrapping wrapped: any PlannerModel, label: String, provider: String, model: String,
                clock: @escaping @Sendable () -> Date = { Date() },
                report: @escaping @Sendable (UsageEvent) -> Void) {
        self.wrapped = wrapped
        self.label = label
        self.provider = provider
        self.model = model
        self.clock = clock
        self.report = report
    }

    public func stream(system: String, turns: [ChatTurn]) -> AsyncThrowingStream<String, Error> {
        let inputChars = UsageMath.inputChars(system: system, turns: turns)
        let image = turns.contains { ($0.jpeg?.isEmpty ?? true) == false }
        let wrapped = self.wrapped
        let label = self.label, provider = self.provider, model = self.model
        let report = self.report, clock = self.clock
        return AsyncThrowingStream { continuation in
            let task = Task {
                let start = clock()
                var firstAt: Date?
                var out = 0
                func event(_ outcome: UsageOutcome, _ reason: String) -> UsageEvent {
                    let end = clock()
                    return UsageEvent(label: label, provider: provider, model: model, start: start,
                                      firstTokenLatency: firstAt.map { $0.timeIntervalSince(start) },
                                      duration: end.timeIntervalSince(start),
                                      inputChars: inputChars, outputChars: out, image: image,
                                      outcome: outcome, reason: reason)
                }
                do {
                    for try await text in wrapped.stream(system: system, turns: turns) {
                        if firstAt == nil { firstAt = clock() }
                        out += text.count
                        continuation.yield(text)
                    }
                    report(event(Task.isCancelled && out == 0 ? .cancelled : .ok, ""))
                    continuation.finish()
                } catch {
                    var (outcome, reason) = UsageMath.classify(error)
                    if Task.isCancelled { (outcome, reason) = (.cancelled, "stopped") }
                    report(event(outcome, reason))
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

// MARK: Cooldown

/// Remembers which models just hit a limit. Per-minute limits reset quickly, so a model "cools down"
/// for `interval` seconds and the fallback chain may start from another one meanwhile. Thread-safe.
public final class CooldownTracker: @unchecked Sendable {
    public let interval: TimeInterval
    private let lock = NSLock()
    private var until: [String: Date] = [:]

    public init(interval: TimeInterval = 60) {
        self.interval = interval
    }

    public func noteLimit(_ label: String, at date: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        until[label] = date.addingTimeInterval(interval)
    }

    public func isCoolingDown(_ label: String, now: Date = Date()) -> Bool {
        remaining(label, now: now) > 0
    }

    /// Seconds left in the cooldown, 0 when none.
    public func remaining(_ label: String, now: Date = Date()) -> TimeInterval {
        lock.lock(); defer { lock.unlock() }
        guard let end = until[label] else { return 0 }
        if end <= now {
            until[label] = nil
            return 0
        }
        return end.timeIntervalSince(now)
    }

    /// The labels still cooling down.
    public func activeLabels(now: Date = Date()) -> [String] {
        lock.lock(); defer { lock.unlock() }
        return until.filter { $0.value > now }.map(\.key).sorted()
    }

    public func reset() {
        lock.lock(); until = [:]; lock.unlock()
    }
}

// MARK: Aggregation

/// Totals for one provider over a period.
public struct UsageSummary: Sendable, Equatable, Identifiable {
    public var provider: String
    public var requests = 0
    public var inputTokens = 0
    public var outputTokens = 0
    public var limitHits = 0
    public var errors = 0
    /// Median seconds to the first text of successful calls.
    public var medianLatency: Double?
    public var lastLimit: Date?

    public var id: String { provider }

    public init(provider: String) {
        self.provider = provider
    }
}

/// Requests to one provider on one day, for the chart.
public struct UsageDayCount: Sendable, Equatable, Identifiable {
    public var day: Date
    public var provider: String
    public var count: Int
    public var id: String { "\(provider)|\(day.timeIntervalSince1970)" }

    public init(day: Date, provider: String, count: Int) {
        self.day = day
        self.provider = provider
        self.count = count
    }
}

public enum UsageAggregator {
    /// How long events are kept.
    public static let keepDays = 30

    /// Drops events older than `days` days.
    public static func prune(_ events: [UsageEvent], now: Date = Date(), days: Int = keepDays) -> [UsageEvent] {
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        return events.filter { $0.start >= cutoff }
    }

    public static func startOfToday(now: Date = Date(), calendar: Calendar = .current) -> Date {
        calendar.startOfDay(for: now)
    }

    /// Midnight `days - 1` days ago, so "7 days" covers today and the six days before.
    public static func start(ofLast days: Int, now: Date = Date(), calendar: Calendar = .current) -> Date {
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: -(max(days, 1) - 1), to: today) ?? today
    }

    /// Per-provider totals for events since `since`, most-used first.
    public static func summaries(_ events: [UsageEvent], since: Date) -> [UsageSummary] {
        var byProvider: [String: UsageSummary] = [:]
        var latencies: [String: [Double]] = [:]
        for e in events where e.start >= since {
            var s = byProvider[e.provider] ?? UsageSummary(provider: e.provider)
            s.requests += 1
            s.inputTokens += e.inputTokens
            s.outputTokens += e.outputTokens
            switch e.outcome {
            case .limit:
                s.limitHits += 1
                if s.lastLimit.map({ e.start > $0 }) ?? true { s.lastLimit = e.start }
            case .error, .unavailable:
                s.errors += 1
            case .ok:
                latencies[e.provider, default: []].append(e.firstTokenLatency ?? e.duration)
            case .cancelled:
                break
            }
            byProvider[e.provider] = s
        }
        for (p, values) in latencies { byProvider[p]?.medianLatency = median(values) }
        return byProvider.values.sorted {
            $0.requests != $1.requests ? $0.requests > $1.requests : $0.provider < $1.provider
        }
    }

    /// Totals across every provider.
    public static func total(_ summaries: [UsageSummary]) -> UsageSummary {
        var t = UsageSummary(provider: "All")
        for s in summaries {
            t.requests += s.requests
            t.inputTokens += s.inputTokens
            t.outputTokens += s.outputTokens
            t.limitHits += s.limitHits
            t.errors += s.errors
            if let l = s.lastLimit, t.lastLimit.map({ l > $0 }) ?? true { t.lastLimit = l }
        }
        return t
    }

    public static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let s = values.sorted()
        let mid = s.count / 2
        return s.count % 2 == 1 ? s[mid] : (s[mid - 1] + s[mid]) / 2
    }

    /// Requests per provider per day for the last `days` days (days without requests are left out).
    public static func dailyCounts(_ events: [UsageEvent], days: Int = 7, now: Date = Date(),
                                   calendar: Calendar = .current) -> [UsageDayCount] {
        let since = start(ofLast: days, now: now, calendar: calendar)
        var counts: [String: UsageDayCount] = [:]
        for e in events where e.start >= since {
            let day = calendar.startOfDay(for: e.start)
            let key = "\(e.provider)|\(day.timeIntervalSince1970)"
            counts[key, default: UsageDayCount(day: day, provider: e.provider, count: 0)].count += 1
        }
        return counts.values.sorted { $0.day != $1.day ? $0.day < $1.day : $0.provider < $1.provider }
    }
}
