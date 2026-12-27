import Charts
import KestrelCore
import SwiftUI

/// Settings › Usage: requests, estimated tokens, limit hits and latency per provider, a 7-day chart,
/// key checks and a reset.
struct UsageView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var usage: UsageStore
    @State private var period = Period.today
    @State private var confirmReset = false

    init(usage: UsageStore) {
        _usage = ObservedObject(wrappedValue: usage)
    }

    enum Period: String, CaseIterable, Identifiable {
        case today = "Today", week = "7 days"
        var id: String { rawValue }
    }

    var body: some View {
        Form {
            Section {
                UsageTotalsRow(summary: UsageAggregator.total(summaries), title: period == .today ? "Today" : "Last 7 days")
                Picker("Period", selection: $period) {
                    ForEach(Period.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            Section("Requests per provider, last 7 days") {
                let data = usage.dailyCounts
                if data.isEmpty {
                    Text("No requests yet.").font(.caption).foregroundStyle(.secondary)
                } else {
                    Chart(data) { item in
                        BarMark(x: .value("Day", item.day, unit: .day),
                                y: .value("Requests", item.count))
                            .foregroundStyle(by: .value("Provider", item.provider))
                    }
                    .chartXAxis {
                        AxisMarks(values: .stride(by: .day)) { _ in
                            AxisGridLine()
                            AxisValueLabel(format: .dateTime.weekday(.abbreviated))
                        }
                    }
                    .frame(height: 150)
                }
            }

            Section {
                // Re-read keys when one is saved or removed; refresh cooldowns every few seconds.
                let _ = state.keysVersion
                TimelineView(.periodic(from: .now, by: 5)) { _ in
                    VStack(spacing: 0) {
                        let list = rows
                        ForEach(list, id: \.provider) { row in
                            UsageProviderRow(provider: row.provider, summary: row.summary,
                                             check: usage.keyChecks[row.provider])
                            if row.provider != list.last?.provider { Divider() }
                        }
                    }
                }
            } header: {
                HStack {
                    Text("Providers")
                    Spacer()
                    if usage.testingKeys { ProgressView().controlSize(.small) }
                    Button("Test all keys") { Task { await usage.testAllKeys() } }
                        .disabled(usage.testingKeys)
                }
            } footer: {
                Text("Tokens are estimates (about 4 characters per token). A provider that hits a limit cools down for a minute; auto-switch starts from the next one meanwhile.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Button("Reset usage…", role: .destructive) { confirmReset = true }
                    .confirmationDialog("Delete all usage records?", isPresented: $confirmReset) {
                        Button("Reset usage", role: .destructive) { usage.reset() }
                    }
            }
        }
        .formStyle(.grouped)
    }

    private var summaries: [UsageSummary] {
        period == .today ? usage.today : usage.lastSevenDays
    }

    private struct Row {
        let provider: LLMProvider
        let summary: UsageSummary?
    }

    /// Providers with a key or with usage in the period, then the rest; the local server only when used.
    private var rows: [Row] {
        let byName = Dictionary(summaries.map { ($0.provider, $0) }, uniquingKeysWith: { a, _ in a })
        let all = LLMProvider.allCases.filter { $0.needsKey || byName[$0.serviceName] != nil }
        let active = all.filter { Keychain.read(for: $0) != nil || byName[$0.serviceName] != nil }
        let rest = all.filter { !active.contains($0) }
        return (active + rest).map { Row(provider: $0, summary: byName[$0.serviceName]) }
    }
}

/// The compact card at the top of Settings › AI Models.
struct UsageCompactCard: View {
    @ObservedObject var usage: UsageStore

    var body: some View {
        let today = usage.today
        let total = UsageAggregator.total(today)
        VStack(alignment: .leading, spacing: 8) {
            UsageTotalsRow(summary: total, title: "Today")
            if !today.isEmpty {
                TimelineView(.periodic(from: .now, by: 5)) { _ in
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(today.prefix(4))) { s in
                            HStack(spacing: 8) {
                                Text(s.provider).font(.callout)
                                if UsageStore.isCoolingDown(provider: s.provider) {
                                    Chip(text: "cooling down", systemImage: "hourglass", tint: .orange)
                                }
                                Spacer()
                                Text("\(s.requests) req · ~\(UsageMath.compact(s.inputTokens + s.outputTokens)) tok")
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                if s.limitHits > 0 {
                                    Chip(text: "\(s.limitHits) limit", systemImage: "exclamationmark.triangle.fill", tint: .orange)
                                }
                            }
                        }
                    }
                }
            }
            Text("Details in the Usage tab.").font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

/// Requests, estimated tokens, limit hits and errors in one line of figures.
struct UsageTotalsRow: View {
    let summary: UsageSummary
    let title: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 18) {
            Text(title).font(.headline)
            Spacer()
            figure("\(summary.requests)", "requests")
            figure("~" + UsageMath.compact(summary.inputTokens), "tokens in")
            figure("~" + UsageMath.compact(summary.outputTokens), "tokens out")
            figure("\(summary.limitHits)", "limit hits", tint: summary.limitHits > 0 ? .orange : .primary)
            figure("\(summary.errors)", "errors", tint: summary.errors > 0 ? .red : .primary)
        }
    }

    private func figure(_ value: String, _ caption: String, tint: Color = .primary) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(value).font(.system(.body, design: .rounded).weight(.semibold).monospacedDigit()).foregroundStyle(tint)
            Text(caption).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// One provider: key status, usage figures and the result of the last key check.
struct UsageProviderRow: View {
    let provider: LLMProvider
    let summary: UsageSummary?
    let check: KeyCheck?

    var body: some View {
        let hasKey = !provider.needsKey || Keychain.read(for: provider) != nil
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(provider.serviceName).font(.callout.weight(.medium))
                    if UsageStore.isCoolingDown(provider: provider.serviceName) {
                        Chip(text: "cooling down", systemImage: "hourglass", tint: .orange)
                    }
                }
                HStack(spacing: 6) {
                    if hasKey {
                        Label("Key saved", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        Label("No key", systemImage: "key")
                            .foregroundStyle(.secondary)
                        if let page = provider.keyPage, let url = URL(string: page) {
                            Link("Add key", destination: url)
                        }
                    }
                    checkLabel
                }
                .font(.caption)
            }
            Spacer()
            if let s = summary {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(s.requests) req · ~\(UsageMath.compact(s.inputTokens + s.outputTokens)) tok")
                        .font(.caption.monospacedDigit())
                    HStack(spacing: 6) {
                        if let l = s.medianLatency {
                            Text(String(format: "%.1fs", l))
                        }
                        if s.limitHits > 0 {
                            Text("\(s.limitHits) limit\(s.limitHits == 1 ? "" : "s")").foregroundStyle(.orange)
                        }
                        if s.errors > 0 {
                            Text("\(s.errors) error\(s.errors == 1 ? "" : "s")").foregroundStyle(.red)
                        }
                        if let last = s.lastLimit {
                            Text("last limit \(last, style: .relative) ago")
                        }
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            } else {
                Text("unused").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder private var checkLabel: some View {
        switch check {
        case .checking:
            Text("checking…").foregroundStyle(.secondary)
        case .ok(let models):
            Label("works (\(models) models)", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
        case .failed(let reason):
            Label(reason, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
        case nil:
            EmptyView()
        }
    }
}
