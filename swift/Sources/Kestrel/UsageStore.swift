import Foundation
import KestrelCore

/// Result of checking one provider's saved key against its list-models endpoint.
enum KeyCheck: Equatable {
    case checking
    case ok(models: Int)
    case failed(String)
}

/// Every model call from the last 30 days, kept in
/// ~/Library/Application Support/<bundle id>/usage.json, plus the per-minute cooldowns.
@MainActor
final class UsageStore: ObservableObject {
    static let shared = UsageStore()

    /// Models that hit a limit in the last minute. Read from any thread (the fallback chain runs off the main actor).
    nonisolated static let cooldowns = CooldownTracker(interval: 60)

    /// Where `MeteredPlanner` reports. Notes a limit right away so the next call can skip that model,
    /// then records the event on the main actor.
    nonisolated static let sink: @Sendable (UsageEvent) -> Void = { event in
        if event.outcome == .limit {
            UsageStore.cooldowns.noteLimit(event.label, at: event.start.addingTimeInterval(event.duration))
        }
        Task { @MainActor in UsageStore.shared.record(event) }
    }

    /// True while the model with this fallback label is cooling down after a limit.
    nonisolated static func isCoolingDown(_ label: String) -> Bool {
        cooldowns.isCoolingDown(label)
    }

    /// True while any model of this service (e.g. "Groq") is cooling down.
    nonisolated static func isCoolingDown(provider serviceName: String) -> Bool {
        cooldowns.activeLabels().contains { $0.hasPrefix("\(serviceName) · ") }
    }

    @Published private(set) var events: [UsageEvent] = []
    @Published private(set) var keyChecks: [LLMProvider: KeyCheck] = [:]
    @Published private(set) var testingKeys = false

    private var saveTask: Task<Void, Never>?
    private static let maxEvents = 20_000

    static var fileURL: URL {
        ChatStore.directory.deletingLastPathComponent().appendingPathComponent("usage.json")
    }

    private init() {
        load()
    }

    // MARK: Recording

    func record(_ event: UsageEvent) {
        events.append(event)
        if events.count > Self.maxEvents { events.removeFirst(events.count - Self.maxEvents) }
        scheduleSave()
    }

    func reset() {
        events = []
        Self.cooldowns.reset()
        saveTask?.cancel()
        try? FileManager.default.removeItem(at: Self.fileURL)
    }

    // MARK: Summaries

    var today: [UsageSummary] {
        UsageAggregator.summaries(events, since: UsageAggregator.startOfToday())
    }

    var lastSevenDays: [UsageSummary] {
        UsageAggregator.summaries(events, since: UsageAggregator.start(ofLast: 7))
    }

    var dailyCounts: [UsageDayCount] {
        UsageAggregator.dailyCounts(events, days: 7)
    }

    // MARK: Key checks

    /// Calls each saved key's list-models endpoint at once (Claude has none that's free to call, so it is skipped).
    func testAllKeys() async {
        guard !testingKeys else { return }
        var jobs: [(provider: LLMProvider, key: String, baseURL: String)] = []
        for p in LLMProvider.allCases where p.needsKey && p != .anthropic {
            guard let k = Keychain.read(for: p), !k.isEmpty else { continue }
            jobs.append((p, k, AppState.storedBaseURL(p, UserDefaults.standard)))
        }
        keyChecks = [:]
        guard !jobs.isEmpty else { return }
        testingKeys = true
        for job in jobs { keyChecks[job.provider] = .checking }
        let results = await withTaskGroup(of: (LLMProvider, KeyCheck).self,
                                          returning: [(LLMProvider, KeyCheck)].self) { group in
            for job in jobs {
                let p = job.provider, k = job.key, u = job.baseURL
                group.addTask { await UsageStore.check(p, key: k, baseURL: u) }
            }
            var out: [(LLMProvider, KeyCheck)] = []
            for await result in group { out.append(result) }
            return out
        }
        for (p, result) in results { keyChecks[p] = result }
        testingKeys = false
    }

    nonisolated private static func check(_ p: LLMProvider, key: String, baseURL: String) async -> (LLMProvider, KeyCheck) {
        do {
            let ids: [String]
            if p == .gemini {
                ids = try await GeminiClient.listModels(apiKey: key)
            } else {
                ids = try await OpenAIClient.listModels(provider: p, apiKey: key,
                                                        baseURL: p.editableBaseURL ? baseURL : p.defaultBaseURL)
            }
            return (p, .ok(models: ids.count))
        } catch {
            return (p, .failed(UsageMath.classify(error).reason))
        }
    }

    // MARK: Disk

    private func load() {
        guard let data = try? Data(contentsOf: Self.fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let saved = try? decoder.decode([UsageEvent].self, from: data) else { return }
        events = UsageAggregator.prune(saved)
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        events = UsageAggregator.prune(events)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(events) else { return }
        let url = Self.fileURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
