import KestrelCore
import SwiftUI

// MARK: - Sidebar section

/// "Routines" at the top of the chat sidebar: click to run, right-click to edit.
struct RoutinesSection: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        Section {
            if state.routines.isEmpty {
                Button { state.editingRoutine = Routine(name: "", prompt: "") } label: {
                    Label("Save a task to run again", systemImage: "plus.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            ForEach(state.routines) { routine in
                RoutineSidebarRow(routine: routine)
            }
        } header: {
            HStack {
                Text("Routines")
                Spacer()
                Button { state.editingRoutine = Routine(name: "", prompt: state.lastTaskText ?? "") } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .help("New routine")
                .accessibilityLabel("New routine")
            }
        }
    }
}

private struct RoutineSidebarRow: View {
    @EnvironmentObject var state: AppState
    let routine: Routine
    @State private var hovering = false

    var body: some View {
        Button { state.runRoutine(routine) } label: {
            HStack(spacing: 8) {
                Image(systemName: routine.icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(KTheme.accent))
                VStack(alignment: .leading, spacing: 1) {
                    Text(routine.displayName).lineLimit(1)
                    Text(RoutineText.next(routine))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if hovering {
                    Image(systemName: "play.fill")
                        .font(.caption)
                        .foregroundStyle(KTheme.accent)
                }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(state.isRunning)
        .onHover { hovering = $0 }
        .help("Run “\(routine.displayName)” now")
        .contextMenu {
            Button("Run Now") { state.runRoutine(routine) }.disabled(state.isRunning)
            Button("Edit…") { state.editingRoutine = routine }
            Button("Duplicate") { state.duplicateRoutine(routine) }
            Divider()
            Button("Delete", role: .destructive) { state.deleteRoutine(routine) }
        }
    }
}

enum RoutineText {
    /// "Daily 09:00 · in 3 hours", "Not scheduled", "Daily 09:00 · off".
    static func next(_ routine: Routine, now: Date = Date()) -> String {
        guard let schedule = routine.schedule else {
            return routine.runCount > 0 ? "Ran \(routine.runCount)×" : "Not scheduled"
        }
        let label = schedule.summary()
        guard routine.enabled else { return "\(label) · off" }
        guard let next = routine.nextRun(after: now) else { return label }
        let rel = RelativeDateTimeFormatter()
        rel.unitsStyle = .short
        return "\(label) · \(rel.localizedString(for: next, relativeTo: now))"
    }
}

// MARK: - Editor

extension View {
    /// Shows the routine editor when `state.editingRoutine` is set. Attach once, to the main window.
    func routineEditorSheet(_ state: AppState) -> some View {
        modifier(RoutineEditorSheet(state: state))
    }
}

private struct RoutineEditorSheet: ViewModifier {
    @ObservedObject var state: AppState

    func body(content: Content) -> some View {
        content.sheet(item: $state.editingRoutine) { routine in
            RoutineEditor(original: routine).environmentObject(state)
        }
    }
}

private enum ScheduleKind: String, CaseIterable, Identifiable {
    case off = "None", daily = "Daily", weekdays = "Weekdays", weekly = "Weekly", every = "Every N minutes"
    var id: String { rawValue }
}

struct RoutineEditor: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    let original: Routine

    @State private var name = ""
    @State private var prompt = ""
    @State private var icon = "sparkles"
    @State private var mode: AgentMode = .act
    @State private var kind: ScheduleKind = .off
    @State private var time = Date()
    @State private var weekday = 2
    @State private var minutes = 30
    @State private var enabled = true
    @State private var loaded = false

    static let icons = ["sparkles", "sun.max.fill", "moon.fill", "music.note", "envelope.fill", "calendar",
                        "bell.fill", "bolt.fill", "globe", "doc.text.fill", "folder.fill", "cart.fill",
                        "message.fill", "briefcase.fill", "gamecontroller.fill", "cup.and.saucer.fill"]

    private var isNew: Bool { !state.routines.contains { $0.id == original.id } }
    private var canSave: Bool { !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(KTheme.accent))
                Text(isNew ? "New Routine" : "Edit Routine").font(.title3.weight(.semibold))
                Spacer()
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    field("Name") {
                        TextField("Morning brief", text: $name).textFieldStyle(.roundedBorder)
                    }
                    field("Icon") { iconGrid }
                    field("Task") {
                        VStack(alignment: .leading, spacing: 6) {
                            TextEditor(text: $prompt)
                                .font(.body)
                                .scrollContentBackground(.hidden)
                                .padding(6)
                                .frame(minHeight: 90)
                                .glassCard(radius: KTheme.radiusSmall, material: .thinMaterial, shadow: false)
                            HStack {
                                Text("Several lines run together as one task.")
                                    .font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Button("Save from current chat's last task") {
                                    if let last = state.lastTaskText { prompt = last }
                                }
                                .buttonStyle(PillButtonStyle(tint: KTheme.pink))
                                .disabled(state.lastTaskText == nil)
                            }
                        }
                    }
                    field("Mode") {
                        Picker("Mode", selection: $mode) {
                            Text("Act").tag(AgentMode.act)
                            Text("Guide").tag(AgentMode.guide)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: 220)
                    }
                    field("Schedule") { scheduleEditor }
                }
                .padding(.vertical, 2)
            }

            HStack {
                if !isNew {
                    Button("Delete", role: .destructive) {
                        state.deleteRoutine(original)
                        dismiss()
                    }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .buttonStyle(PillButtonStyle(tint: KTheme.pink, prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
        }
        .padding(20)
        .frame(width: 480, height: 600)
        .background(AmbientBackground())
        .onAppear(perform: load)
    }

    private func field<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private var iconGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 6), count: 8), alignment: .leading, spacing: 6) {
            ForEach(Self.icons, id: \.self) { symbol in
                Button { icon = symbol } label: {
                    Image(systemName: symbol)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(icon == symbol ? Color.white : Color.primary)
                        .frame(width: 34, height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(icon == symbol ? AnyShapeStyle(KTheme.accent) : AnyShapeStyle(Color.primary.opacity(0.06)))
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(symbol)
            }
        }
    }

    private var scheduleEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Repeat", selection: $kind) {
                ForEach(ScheduleKind.allCases) { Text($0.rawValue).tag($0) }
            }
            .frame(maxWidth: 260)
            switch kind {
            case .off:
                Text("Runs only when you click it.").font(.caption).foregroundStyle(.secondary)
            case .daily, .weekdays:
                DatePicker("At", selection: $time, displayedComponents: .hourAndMinute).frame(maxWidth: 200)
            case .weekly:
                HStack {
                    Picker("On", selection: $weekday) {
                        ForEach(1...7, id: \.self) { d in Text(Calendar.current.weekdaySymbols[d - 1]).tag(d) }
                    }
                    .frame(maxWidth: 180)
                    DatePicker("at", selection: $time, displayedComponents: .hourAndMinute).frame(maxWidth: 160)
                }
            case .every:
                Stepper(value: $minutes, in: RoutineSchedule.minimumInterval...1440, step: 15) {
                    Text(RoutineSchedule.everyMinutes(minutes).summary())
                }
                .frame(maxWidth: 220, alignment: .leading)
            }
            if kind != .off {
                Toggle("Run on schedule", isOn: $enabled)
                Text("Runs when Kestrel is open and free. Runs missed while the Mac was asleep are skipped.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        let r = original
        name = r.name
        prompt = r.prompt
        icon = r.icon
        mode = AgentMode(rawValue: r.mode) ?? state.mode
        enabled = r.schedule == nil ? true : r.enabled
        let cal = Calendar.current
        func setTime(_ h: Int, _ m: Int) {
            time = cal.date(bySettingHour: h, minute: m, second: 0, of: Date()) ?? Date()
        }
        setTime(9, 0)
        switch r.schedule {
        case nil: kind = .off
        case let .daily(h, m)?: kind = .daily; setTime(h, m)
        case let .weekdays(h, m)?: kind = .weekdays; setTime(h, m)
        case let .weekly(wd, h, m)?: kind = .weekly; weekday = wd; setTime(h, m)
        case let .everyMinutes(n)?: kind = .every; minutes = max(n, RoutineSchedule.minimumInterval)
        }
    }

    private func save() {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: time)
        let h = comps.hour ?? 9, m = comps.minute ?? 0
        var r = original
        r.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if r.name.isEmpty { r.name = String(prompt.split(separator: "\n").first?.prefix(40) ?? "Routine") }
        r.prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        r.icon = icon
        r.mode = mode.rawValue
        switch kind {
        case .off: r.schedule = nil
        case .daily: r.schedule = .daily(hour: h, minute: m)
        case .weekdays: r.schedule = .weekdays(hour: h, minute: m)
        case .weekly: r.schedule = .weekly(weekday: weekday, hour: h, minute: m)
        case .every: r.schedule = .everyMinutes(max(minutes, RoutineSchedule.minimumInterval))
        }
        r.enabled = kind != .off && enabled
        state.saveRoutine(r)
        dismiss()
    }
}

// MARK: - Menu bar

/// Up to five routines in the menu bar popover, one click to run.
struct MenuBarRoutines: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        if !state.routines.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text("Routines")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                ForEach(state.routines.prefix(5)) { routine in
                    Button { state.runRoutine(routine) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: routine.icon)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 18, height: 18)
                                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(KTheme.accent))
                            Text(routine.displayName).lineLimit(1)
                            Spacer()
                            if routine.enabled, let s = routine.schedule {
                                Text(s.summary()).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(RoutineMenuRowStyle())
                    .disabled(state.isRunning)
                }
            }
        }
    }
}

private struct RoutineMenuRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }

    private struct Row: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.callout)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hovering && isEnabled ? Color.primary.opacity(0.08) : Color.clear)
                )
                .opacity(isEnabled ? 1 : 0.4)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}
