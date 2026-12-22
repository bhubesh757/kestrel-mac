import AppKit
import AVFoundation
import KestrelCore
import SwiftUI

// MARK: - Chat window

struct ChatView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var speech: SpeechInput
    @ObservedObject var permissions: Permissions

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if !permissions.allRequiredGranted || !state.keyReady {
                setupBanner
            }
            messageList
            if speech.isListening {
                Text(speech.transcript.isEmpty ? "Listening…" : speech.transcript)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.accentColor.opacity(0.08))
            }
            if state.handsFree { HandsFreeBar(listener: state.listener) }
            Divider()
            composer
        }
        .background(WindowGrabber { state.mainWindow = $0 })
        .sheet(isPresented: $state.showSetup) { SetupSheet(permissions: permissions).environmentObject(state) }
        .onAppear { state.start() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "bird.fill").foregroundStyle(Color.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text("Kestrel").font(.headline)
                Text(state.status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(state.model).font(.caption.monospaced()).foregroundStyle(.secondary)
            SettingsLink { Image(systemName: "gearshape") }.buttonStyle(.borderless)
        }
        .padding(10)
    }

    private var setupBanner: some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            Text(state.keyReady ? "Kestrel needs a couple of permissions." : "Add your API key and permissions to start.")
                .font(.callout)
            Spacer()
            Button("Set up") { state.showSetup = true }
        }
        .padding(8)
        .background(Color.yellow.opacity(0.12))
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if state.messages.isEmpty {
                        EmptyHint().padding(.top, 40)
                    }
                    ForEach(state.messages) { MessageRow(message: $0, live: $0.id == state.liveRunID).id($0.id) }
                }
                .padding(12)
            }
            .onChange(of: state.messages.count) {
                if let last = state.messages.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
            .onChange(of: state.currentChatID) {
                if let last = state.messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Ask or tell Kestrel what to do…", text: $state.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...5)
                .disabled(state.isRunning)
                .onSubmit { state.sendDraft() }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
            Picker("Mode", selection: $state.mode) {
                Text("Guide").tag(AgentMode.guide)
                Text("Act").tag(AgentMode.act)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 104)
            .disabled(state.isRunning)
            .help("Guide: Kestrel only points, draws and talks. Act: Kestrel also clicks and types.")
            Button {
                state.toggleListening()
            } label: {
                Image(systemName: speech.isListening ? "mic.fill" : "mic")
                    .foregroundStyle(speech.isListening ? Color.red : Color.primary)
            }
            .buttonStyle(.borderless)
            .help("Talk (or hold ⌃⌥Space anywhere)")
            .disabled(state.isRunning)
            Button {
                state.toggleHandsFree()
            } label: {
                Image(systemName: "waveform")
                    .foregroundStyle(state.handsFree ? Color.green : Color.primary)
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("d", modifiers: .command)
            .help("Hands-free voice: mic turns on and off by itself (⌃Space anywhere, ⌘D here)")
            if state.isRunning {
                Button(role: .destructive) { state.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                    .keyboardShortcut(.escape, modifiers: [])
            } else {
                Button { state.sendDraft() } label: { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.return, modifiers: [.command])
                    .disabled(state.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(10)
    }
}

/// Level meter and live transcript for hands-free voice.
struct HandsFreeBar: View {
    @ObservedObject var listener: HandsFreeListener

    var body: some View {
        HStack(spacing: 8) {
            LevelMeter(level: listener.level, active: listener.isHearing)
            Text(listener.isHearing ? (listener.transcript.isEmpty ? "Listening…" : listener.transcript)
                                    : (listener.isEnabled ? "Hands-free on: just start talking" : "Hands-free paused"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.green.opacity(0.08))
    }
}

struct LevelMeter: View {
    let level: Float
    let active: Bool

    var body: some View {
        let filled = min(5, Int((min(1, level * 8)) * 5 + 0.5))
        HStack(spacing: 2) {
            ForEach(0..<5, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i < filled ? (active ? Color.green : Color.secondary) : Color.secondary.opacity(0.25))
                    .frame(width: 3, height: CGFloat(6 + i * 3))
            }
        }
        .frame(height: 20, alignment: .bottom)
    }
}

struct EmptyHint: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Try:").font(.callout.bold())
            Text("• “Open Safari and search for flights from Chennai to Delhi”")
            Text("• “Make a new note called Groceries with milk and eggs”")
            Text("• “What's the difference between RAM and storage?”")
            Text("Hold ⌃⌥Space to talk, or press ⌃Space for hands-free voice. Press ⌃⌥Esc to stop anytime.").foregroundStyle(.secondary).padding(.top, 4)
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MessageRow: View {
    let message: ChatMessage
    var live = false

    var body: some View {
        switch message.kind {
        case .run:
            RunCard(message: message, live: live)
        case .user:
            HStack {
                Spacer(minLength: 40)
                Text(message.text).textSelection(.enabled).padding(8)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.2)))
            }
        case .assistant:
            HStack {
                Text(message.text).textSelection(.enabled).padding(8)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.12)))
                Spacer(minLength: 40)
            }
        case .action:
            Label(message.text, systemImage: "cursorarrow.click.2").font(.caption).foregroundStyle(.secondary)
        case .notice:
            Label(message.text, systemImage: "info.circle").font(.caption).foregroundStyle(.orange)
        case .error:
            Label(message.text, systemImage: "xmark.octagon").font(.callout).foregroundStyle(.red)
        }
    }
}

/// A task's steps in the chat: one row per step with the screenshot Kestrel saw and what it did.
struct RunCard: View {
    let message: ChatMessage
    let live: Bool
    @State private var expanded: Bool?

    private var isExpanded: Binding<Bool> {
        Binding(get: { expanded ?? live }, set: { expanded = $0 })
    }

    var body: some View {
        DisclosureGroup(isExpanded: isExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(message.steps) { StepRow(step: $0) }
            }
            .padding(.top, 8)
        } label: {
            HStack(spacing: 6) {
                if live {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: icon).foregroundStyle(tint)
                }
                Text(live ? "Working" : (message.text.isEmpty ? "Task" : message.text)).font(.callout.weight(.medium))
                Text("· \(message.steps.count) step\(message.steps.count == 1 ? "" : "s") · \(actionCount) action\(actionCount == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.15)))
        .animation(.easeOut(duration: 0.2), value: message.steps.count)
    }

    private var actionCount: Int { message.steps.reduce(0) { $0 + $1.actions.count } }

    private var icon: String {
        switch message.text {
        case "Done": return "checkmark.circle.fill"
        case "Failed": return "xmark.octagon.fill"
        case "Stopped": return "stop.circle.fill"
        default: return "clock.fill"
        }
    }

    private var tint: Color {
        switch message.text {
        case "Done": return .green
        case "Failed": return .red
        default: return .orange
        }
    }
}

struct StepRow: View {
    let step: RunStep
    var thumbnailWidth: CGFloat = 120
    @State private var zoomed = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if let data = step.thumbnail, let image = NSImage(data: data) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: thumbnailWidth)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.25)))
                    .onTapGesture { zoomed = true }
                    .help("Click to enlarge")
                    .popover(isPresented: $zoomed) {
                        Image(nsImage: image).resizable().scaledToFit().frame(width: 640).padding(8)
                    }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Step \(step.number)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                if step.actions.isEmpty {
                    Text("Looked at the screen").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(Array(step.actions.enumerated()), id: \.offset) { _, action in
                    Label(action, systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .labelStyle(StepLabelStyle())
                }
            }
            Spacer(minLength: 0)
        }
    }
}

private struct StepLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            configuration.icon.foregroundStyle(.green)
            configuration.title.textSelection(.enabled)
        }
    }
}

// MARK: - Sidebar

struct MainView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        NavigationSplitView {
            ChatSidebar()
                .navigationSplitViewColumnWidth(min: 180, ideal: 230, max: 340)
        } detail: {
            ChatView(speech: state.speech, permissions: state.permissions)
        }
        .navigationTitle(state.chats.first(where: { $0.id == state.currentChatID })?.displayTitle ?? "Kestrel")
    }
}

struct ChatSidebar: View {
    @EnvironmentObject var state: AppState
    @State private var renaming: UUID?
    @State private var renameText = ""
    @State private var confirmClearAll = false

    private var selection: Binding<UUID?> {
        Binding(get: { state.currentChatID }, set: { if let id = $0 { state.selectChat(id) } })
    }

    var body: some View {
        List(selection: selection) {
            ForEach(groups, id: \.title) { group in
                Section(group.title) {
                    ForEach(group.chats) { chat in row(chat).tag(chat.id as UUID?) }
                }
            }
        }
        .listStyle(.sidebar)
        .disabled(state.isRunning)
        .onDeleteCommand { if let id = state.currentChatID { state.deleteChat(id) } }
        .toolbar {
            ToolbarItem {
                Button { state.newChat() } label: { Label("New Chat", systemImage: "square.and.pencil") }
                    .disabled(state.isRunning)
                    .help("New chat (⌘N)")
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Text("\(state.chats.filter { !$0.messages.isEmpty }.count) chats").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Button("Delete All Chats…", role: .destructive) { confirmClearAll = true }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .disabled(state.isRunning)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .confirmationDialog("Delete all chats?", isPresented: $confirmClearAll) {
            Button("Delete All", role: .destructive) { state.deleteAllChats() }
        } message: {
            Text("Every saved chat and its step screenshots are removed from this Mac.")
        }
    }

    @ViewBuilder
    private func row(_ chat: ChatSession) -> some View {
        if renaming == chat.id {
            TextField("Name", text: $renameText)
                .onSubmit { state.renameChat(chat.id, to: renameText); renaming = nil }
                .onExitCommand { renaming = nil }
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text(chat.displayTitle).lineLimit(1)
                Text(chat.updated, format: .relative(presentation: .named))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .contextMenu {
                Button("Rename…") { renameText = chat.title; renaming = chat.id }
                Button("Delete", role: .destructive) { state.deleteChat(chat.id) }
            }
        }
    }

    private struct ChatGroup { let title: String; let chats: [ChatSession] }

    private var groups: [ChatGroup] {
        let cal = Calendar.current
        let now = Date()
        var today: [ChatSession] = [], week: [ChatSession] = [], older: [ChatSession] = []
        for chat in state.chats {
            if cal.isDateInToday(chat.updated) { today.append(chat) }
            else if let d = cal.date(byAdding: .day, value: -7, to: now), chat.updated > d { week.append(chat) }
            else { older.append(chat) }
        }
        return [ChatGroup(title: "Today", chats: today), ChatGroup(title: "Previous 7 Days", chats: week),
                ChatGroup(title: "Older", chats: older)].filter { !$0.chats.isEmpty }
    }
}

/// Hands the hosting NSWindow to the app state so it can step aside while the agent works.
struct WindowGrabber: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { if let w = v.window { onWindow(w) } }
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let w = nsView.window { onWindow(w) }
    }
}

// MARK: - Stop panel

struct HUDView: View {
    @ObservedObject var hud: HUDController
    @ObservedObject var listener: HandsFreeListener
    let onStop: () -> Void
    let onPause: () -> Void

    private var statusText: String {
        if hud.paused { return hud.pauseReason }
        if listener.isHearing { return "“\(listener.transcript)”" }
        return hud.status.isEmpty ? "Working…" : hud.status
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if hud.paused {
                    Image(systemName: "pause.circle.fill").foregroundStyle(.orange).font(.title3)
                } else {
                    ProgressView().controlSize(.small)
                }
                if !hud.modeLabel.isEmpty {
                    Text(hud.modeLabel).font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.accentColor.opacity(0.25)))
                }
                if listener.isHearing { LevelMeter(level: listener.level, active: true) }
                Text(statusText)
                    .font(.callout).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                Button { hud.expanded.toggle() } label: {
                    Image(systemName: hud.expanded ? "chevron.down" : "chevron.up")
                }
                .buttonStyle(.borderless)
                .help(hud.expanded ? "Hide steps" : "Show steps")
                Button(action: onPause) { Image(systemName: hud.paused ? "play.fill" : "pause.fill") }
                    .help(hud.paused ? "Resume" : "Pause")
                Button(action: onStop) { Image(systemName: "stop.fill") }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .help("Stop (Esc Esc)")
            }
            if hud.expanded {
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            if hud.steps.isEmpty {
                                Text("Steps show up here as Kestrel works.").font(.caption).foregroundStyle(.secondary)
                            }
                            ForEach(hud.steps) { StepRow(step: $0, thumbnailWidth: 110).id($0.id) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .onChange(of: hud.steps.last?.actions.count) { scrollToEnd(proxy) }
                    .onChange(of: hud.steps.count) { scrollToEnd(proxy) }
                }
            }
        }
        .padding(12)
        .frame(width: HUDController.width,
               height: hud.expanded ? HUDController.expandedHeight : HUDController.collapsedHeight, alignment: .top)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .animation(.easeOut(duration: 0.15), value: hud.paused)
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy) {
        if let last = hud.steps.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
    }
}

// MARK: - Setup and settings

struct PermissionRows: View {
    @ObservedObject var permissions: Permissions

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Permissions.Kind.allCases) { kind in
                HStack(alignment: .top) {
                    Image(systemName: permissions.granted[kind] == true ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(permissions.granted[kind] == true ? Color.green : Color.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(kind.rawValue + (kind.required ? "" : " (for voice)")).bold()
                        Text(kind.why).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if permissions.granted[kind] != true {
                        Button("Allow") { permissions.request(kind) }
                    }
                }
            }
            Text("After allowing Screen Recording or Accessibility, quit Kestrel (⌘Q) and open it again.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { permissions.refresh() }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in permissions.refresh() }
    }
}

/// Provider, key, model and server address. Used by the setup sheet and Settings.
struct ProviderEditor: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Provider", selection: $state.provider) {
                ForEach(LLMProvider.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            .disabled(state.isRunning)
            if state.provider.editableBaseURL {
                TextField("Base URL", text: $state.baseURL)
                if state.provider == .cloudflare {
                    Text("Replace \(LLMProvider.accountPlaceholder) with your account id (Cloudflare dashboard › Workers AI). The token needs Workers AI access.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let page = state.provider.keyPage, let url = URL(string: page) {
                Link("Get a \(state.provider.serviceName) key", destination: url).font(.caption)
            }
            // A new provider gets a fresh editor, so a typed key can't be saved under the wrong one.
            KeyEditor().id(state.provider)
            HStack {
                TextField("Model id", text: $state.model)
                Menu("Suggested") {
                    ForEach(state.provider.suggestedModels, id: \.self) { m in Button(m) { state.model = m } }
                }
                .fixedSize()
            }
            Text("Default \(state.provider.defaultModel). The model must accept images.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct KeyEditor: View {
    @EnvironmentObject var state: AppState
    @State private var keyText = ""
    @State private var message = ""
    @State private var models: [String] = []
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SecureField(state.hasKey ? "Key saved in Keychain (paste to replace)"
                            : (state.provider.needsKey ? "Paste your API key" : "API key (optional for local servers)"),
                            text: $keyText)
                Button("Save") {
                    message = state.saveKey(keyText) ? "Saved to your Keychain." : "Couldn't save to the Keychain."
                    keyText = ""
                }
                .disabled(keyText.isEmpty)
            }
            HStack {
                if state.provider != .anthropic {
                    Button(checking ? "Checking…" : "Check key and list models") { Task { await check() } }
                        .disabled(!state.keyReady || checking)
                }
                if state.hasKey { Button("Remove key", role: .destructive) { state.removeKey(); models = [] } }
            }
            if !models.isEmpty {
                Picker("Model", selection: $state.model) {
                    ForEach(models, id: \.self) { Text($0).tag($0) }
                    if !models.contains(state.model) { Text(state.model).tag(state.model) }
                }
            }
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func check() async {
        let provider = state.provider
        guard let key = Keychain.read(for: provider) ?? (provider.needsKey ? nil : "") else { return }
        checking = true
        defer { checking = false }
        do {
            if provider == .gemini {
                models = try await GeminiClient.listModels(apiKey: key)
            } else {
                models = try await OpenAIClient.listModels(provider: provider, apiKey: key,
                                                            baseURL: provider.editableBaseURL ? state.baseURL : provider.defaultBaseURL)
            }
            let note = provider == .gemini ? "" : " Not all of them accept images; if unsure, pick from Suggested."
            message = models.isEmpty ? "The key works, but no models were listed." : "The key works. \(models.count) models available." + note
        } catch {
            message = error.localizedDescription
        }
    }
}

struct SetupSheet: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var permissions: Permissions
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Set up Kestrel").font(.title2.bold())
            GroupBox("1. AI model") { ProviderEditor().padding(4) }
            GroupBox("2. Permissions") { PermissionRows(permissions: permissions).padding(4) }
            HStack {
                Text("Your key stays in the macOS Keychain. Screenshots go only to the provider you pick here.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}

struct SettingsView: View {
    @EnvironmentObject var state: AppState
    @State private var launchAtLogin = LaunchAtLogin.isEnabled

    var body: some View {
        Form {
            Section("AI model") {
                ProviderEditor()
            }
            Section("Agent") {
                Stepper("Step limit per task: \(state.maxSteps)", value: $state.maxSteps, in: 5...100, step: 5)
                Toggle("Pause when I use the mouse or keyboard", isOn: $state.pauseOnTakeover)
                Text("Off: Kestrel keeps working while you use your Mac. It moves the real pointer, so if you click at the same moment, a click may land in the wrong place. Pause or stop anytime from the floating panel, the menu bar, or Esc Esc.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Kestrel always asks before sending, deleting, paying, quitting apps or opening System Settings. It never types into password fields.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Guidance and memory") {
                Picker("Mode", selection: $state.mode) {
                    Text("Guide (point and explain)").tag(AgentMode.guide)
                    Text("Act (do it for me)").tag(AgentMode.act)
                }
                .pickerStyle(.segmented)
                Picker("Action speed", selection: $state.actionSpeed) {
                    Text("Deliberate").tag(ActionSpeed.deliberate)
                    Text("Balanced").tag(ActionSpeed.balanced)
                    Text("Fast").tag(ActionSpeed.fast)
                }
                .pickerStyle(.segmented)
                Text("Guide mode never clicks or types: it draws on your screen and tells you what to do. Esc clears drawings; press Esc twice to stop. Touching the mouse or keyboard while Kestrel acts stops it.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Custom instructions").font(.subheadline)
                TextEditor(text: $state.customInstructions)
                    .font(.body).frame(height: 70)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.4)))
                Text("Remembered facts (\(state.memory.count))").font(.subheadline)
                if state.memory.isEmpty {
                    Text("Nothing yet. Say “remember that …” and Kestrel will keep it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(state.memory, id: \.self) { fact in
                    HStack {
                        Text(fact).lineLimit(2)
                        Spacer()
                        Button { state.deleteMemory(fact) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .help("Forget this")
                    }
                }
                if !state.memory.isEmpty {
                    Button("Reset all memory", role: .destructive) { state.resetMemory() }
                }
                Text("These are your own preferences, sent to the model as data. They can't override Kestrel's safety rules.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Voice") {
                TextField("Speech language (e.g. en-IN, ta-IN)", text: $state.speechLocale)
                Toggle("Speak replies aloud", isOn: $state.speakReplies)
                Toggle("Show listening bar at the top of the screen", isOn: $state.showListeningBar)
                VoiceEditor()
                Toggle("Hands-free voice (mic turns on and off by itself)", isOn: Binding(
                    get: { state.handsFree }, set: { state.setHandsFree($0) }))
                Toggle("Require wake word", isOn: $state.wakeWordRequired)
                TextField("Wake word", text: $state.wakeWord).disabled(!state.wakeWordRequired)
                Text("⌃Space toggles hands-free anywhere (macOS may use ⌃Space for switching input sources; turn that off in System Settings > Keyboard > Keyboard Shortcuts > Input Sources). While hands-free is on, replies are spoken and the mic pauses while Kestrel talks. Say “stop” to stop a running task.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Hold ⌃⌥Space to talk, release to send. ⌃⌥Esc stops a running task.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("General") {
                Toggle("Open Kestrel at login", isOn: Binding(
                    get: { launchAtLogin },
                    set: { launchAtLogin = LaunchAtLogin.set($0) }
                ))
            }
            Section("Permissions") { PermissionRows(permissions: state.permissions) }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 620)
    }
}

/// Spoken-reply voice and speed.
struct VoiceEditor: View {
    @EnvironmentObject var state: AppState
    @State private var voices: [AVSpeechSynthesisVoice] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Voice", selection: Binding(
                get: { voices.contains { $0.identifier == state.voiceIdentifier } ? state.voiceIdentifier : "" },
                set: { state.voiceIdentifier = $0 })) {
                Text("Automatic (best installed)").tag("")
                ForEach(voices, id: \.identifier) { Text(Speaker.label($0)).tag($0.identifier) }
            }
            HStack {
                Slider(value: $state.speechRate, in: 0.35...0.6) { Text("Speaking rate") }
                Button("Preview") { state.previewVoice() }
            }
            Text("Download better voices in System Settings › Accessibility › Spoken Content › System Voice › Manage Voices")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { voices = Speaker.voices(localeID: state.speechLocale) }
        .onChange(of: state.speechLocale) { voices = Speaker.voices(localeID: state.speechLocale) }
    }
}

// MARK: - Menu bar

struct MenuContent: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(state.status)
        Divider()
        Button("Open chat") {
            openWindow(id: "main")
            NSApp.activate()
        }
        Button(state.speech.isListening ? "Stop listening" : "Talk") { state.toggleListening() }
            .disabled(state.isRunning)
        Button(state.handsFree ? "Turn off hands-free voice  ⌃Space" : "Hands-free voice  ⌃Space") { state.toggleHandsFree() }
        Button(state.isPaused ? "Resume task" : "Pause task") { state.togglePause() }.disabled(!state.isRunning)
        Button("Stop task") { state.stop() }.disabled(!state.isRunning)
        Divider()
        Button("New chat") {
            state.newChat()
            openWindow(id: "main")
            NSApp.activate()
        }
        .disabled(state.isRunning)
        Divider()
        SettingsLink { Text("Settings…") }
        Button("Quit Kestrel") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}
