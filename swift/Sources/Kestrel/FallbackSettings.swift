import KestrelCore
import SwiftUI

/// Settings › Auto-switch models: when one free model hits its limit, Kestrel moves to the next provider with a key.
struct FallbackSettingsSection: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        Section("Model by task") {
            Toggle("Pick a model by task", isOn: $state.routeByTask)
            Text("Questions and single actions use a fast model; multi-step tasks use the main model above. A choice is used only when that provider has a saved key.")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(TaskKind.allCases, id: \.self) { kind in
                TaskRouteRow(kind: kind, route: routeBinding(kind))
            }
            .disabled(!state.routeByTask)
        }
        Section("Auto-switch models") {
            Toggle("Switch to another model when a limit is reached", isOn: $state.autoSwitch)
            Text("When \(state.provider.serviceName) runs out of free requests, Kestrel tries the providers below, top to bottom, that have a saved key. Each uses the model you picked for it.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !state.activeProviderLabel.isEmpty {
                LabeledContent("Answering now", value: state.activeProviderLabel)
                    .font(.caption)
            }
            // keysVersion makes the rows re-read the Keychain after a key is saved or removed.
            let _ = state.keysVersion
            ForEach(Array(state.fallbackOrder.enumerated()), id: \.element) { index, provider in
                FallbackRow(provider: provider, index: index, count: state.fallbackOrder.count,
                            isPrimary: provider == state.provider,
                            useLocal: state.useLocalFallback,
                            move: { delta in move(index, by: delta) })
            }
            .disabled(!state.autoSwitch)
            Toggle("Also fall back to my local server (Ollama, LM Studio)", isOn: $state.useLocalFallback)
                .disabled(!state.autoSwitch)
            Button("Reset order") { state.fallbackOrder = LLMProvider.defaultFallbackOrder }
                .disabled(!state.autoSwitch || state.fallbackOrder == LLMProvider.defaultFallbackOrder)
        }
    }

    private func routeBinding(_ kind: TaskKind) -> Binding<TaskRoute> {
        Binding(get: { state.taskRoutes[kind] ?? TaskRoute.defaultRoute(for: kind) },
                set: { state.taskRoutes[kind] = $0 })
    }

    private func move(_ index: Int, by delta: Int) {
        var order = state.fallbackOrder
        let target = index + delta
        guard order.indices.contains(index), order.indices.contains(target) else { return }
        order.swapAt(index, target)
        state.fallbackOrder = order
    }
}

private struct FallbackRow: View {
    let provider: LLMProvider
    let index: Int
    let count: Int
    let isPrimary: Bool
    let useLocal: Bool
    let move: (Int) -> Void

    private var ready: Bool {
        provider == .openaiCompatible ? useLocal : Keychain.read(for: provider) != nil
    }

    var body: some View {
        HStack(spacing: 8) {
            Text("\(index + 1).")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 24, alignment: .trailing)
            Image(systemName: ready ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(ready ? Color.green : Color.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(provider.serviceName)
                if isPrimary {
                    Text("Chosen above · always tried first").font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if !ready {
                if let page = provider.keyPage, let url = URL(string: page) {
                    Link("Add key", destination: url)
                        .font(.caption)
                        .help("Opens \(page). Then pick \(provider.serviceName) above and paste the key.")
                } else if provider == .openaiCompatible {
                    Text("Off").font(.caption).foregroundStyle(.secondary)
                }
            }
            Button { move(-1) } label: { Image(systemName: "chevron.up") }
                .buttonStyle(.borderless)
                .disabled(index == 0)
                .help("Try earlier")
            Button { move(1) } label: { Image(systemName: "chevron.down") }
                .buttonStyle(.borderless)
                .disabled(index == count - 1)
                .help("Try later")
        }
    }
}

private struct TaskRouteRow: View {
    let kind: TaskKind
    @Binding var route: TaskRoute

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker(kind.title, selection: $route.provider) {
                Text("Main model").tag(LLMProvider?.none)
                ForEach(LLMProvider.allCases, id: \.self) { p in
                    Text(p.serviceName).tag(LLMProvider?.some(p))
                }
            }
            if let p = route.provider {
                TextField("Model (empty: \(p.serviceName)'s saved model)", text: $route.model)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
            }
        }
    }
}
