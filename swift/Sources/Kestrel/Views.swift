import AppKit
import AVFoundation
import KestrelCore
import SwiftUI

// MARK: - Chat window

struct ChatView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var speech: SpeechInput
    @ObservedObject var permissions: Permissions
    @FocusState private var composerFocused: Bool

    var body: some View {
        messageList
            .safeAreaInset(edge: .top, spacing: 0) {
                if !permissions.allRequiredGranted || !state.keyReady {
                    setupBanner
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
            .background(AmbientBackground())
            .background(WindowGrabber { state.mainWindow = $0 })
            .toolbar { toolbarContent }
            .sheet(isPresented: $state.showSetup) { SetupSheet(permissions: permissions).environmentObject(state) }
            .onAppear {
                state.start()
                composerFocused = true
            }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("Mode", selection: $state.mode) {
                Label("Guide", systemImage: "hand.point.up.left").tag(AgentMode.guide)
                Label("Act", systemImage: "cursorarrow.click.2").tag(AgentMode.act)
            }
            .pickerStyle(.segmented)
            .labelStyle(.titleAndIcon)
            .frame(width: 170)
            .disabled(state.isRunning)
            .help("Guide: Kestrel only points, draws and talks. Act: Kestrel also clicks and types.")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Section(state.provider.serviceName) {
                    ForEach(state.provider.suggestedModels, id: \.self) { m in
                        Button {
                            state.model = m
                        } label: {
                            if m == state.model { Label(m, systemImage: "checkmark") } else { Text(m) }
                        }
                    }
                }
                Divider()
                SettingsLink { Text("AI Model Settings…") }
            } label: {
                Label(modelLabel, systemImage: state.isRunning ? "bolt.fill" : "cpu")
                    .labelStyle(.titleAndIcon)
            }
            .disabled(state.isRunning)
            .help("Model in use. Click to switch.")
            SettingsLink { Label("Settings", systemImage: "gearshape") }
                .help("Settings (⌘,)")
        }
    }

    private var modelLabel: String {
        let active = state.activeProviderLabel
        let label = state.isRunning && !active.isEmpty ? active : "\(state.provider.serviceName) · \(state.model)"
        return label.count > 42 ? String(label.prefix(41)) + "…" : label
    }

    // MARK: Banner

    private var setupBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
                .font(.title3)
            VStack(alignment: .leading, spacing: 1) {
                Text("Finish setting up").font(.callout.weight(.semibold))
                Text(state.keyReady ? "Kestrel needs a couple of permissions." : "Add your API key and permissions to start.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Set up") { state.showSetup = true }
                .buttonStyle(PillButtonStyle(tint: KTheme.orange, prominent: true))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassCard(radius: KTheme.radius, material: .regularMaterial)
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }

    // MARK: Messages

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if state.messages.isEmpty {
                        EmptyStateView { prompt in
                            state.draft = prompt
                            state.sendDraft()
                        }
                        .transition(.opacity)
                    }
                    ForEach(state.messages) { message in
                        MessageRow(message: message, live: message.id == state.liveRunID)
                            .id(message.id)
                            .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                                    removal: .opacity))
                    }
                    if state.isRunning {
                        ThinkingRow(status: state.status, paused: state.isPaused)
                            .id(Self.thinkingID)
                            .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .leading)))
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 18)
                .frame(maxWidth: 860)
                .frame(maxWidth: .infinity)
                .animation(.spring(response: 0.38, dampingFraction: 0.86), value: state.messages.count)
                .animation(.easeOut(duration: 0.2), value: state.isRunning)
            }
            .onChange(of: state.messages.count) { scrollToEnd(proxy, animated: true) }
            .onChange(of: state.isRunning) { scrollToEnd(proxy, animated: true) }
            .onChange(of: state.currentChatID) { scrollToEnd(proxy, animated: false) }
        }
    }

    private static let thinkingID = "kestrel.thinking"

    private func scrollToEnd(_ proxy: ScrollViewProxy, animated: Bool) {
        let action: () -> Void = {
            if state.isRunning {
                proxy.scrollTo(Self.thinkingID, anchor: .bottom)
            } else if let last = state.messages.last {
                proxy.scrollTo(last.id, anchor: .bottom)
            }
        }
        if animated { withAnimation(.easeOut(duration: 0.25), action) } else { action() }
    }

    // MARK: Composer

    private var bottomBar: some View {
        VStack(spacing: 8) {
            if speech.isListening {
                HStack(spacing: 10) {
                    WaveformBars(level: 0.05, active: true, bars: 7, color: .red, maxHeight: 14)
                    Text(speech.transcript.isEmpty ? "Listening…" : speech.transcript)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glassCard(radius: 16, material: .thinMaterial, shadow: false)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if state.handsFree {
                HandsFreeBar(listener: state.listener)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            composer
        }
        .frame(maxWidth: 820)
        .padding(.horizontal, 18)
        .padding(.top, 6)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: speech.isListening)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: state.handsFree)
    }

    private var placeholder: String {
        state.mode == .guide ? "Ask Kestrel to show you how…" : "Ask or tell Kestrel what to do…"
    }

    private var canSend: Bool { !state.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 4) {
            Button {
                state.toggleListening()
            } label: {
                Image(systemName: speech.isListening ? "mic.fill" : "mic")
            }
            .buttonStyle(CircleIconButtonStyle(size: 32, tint: speech.isListening ? Color.white : Color.secondary,
                                               fill: speech.isListening ? Color.red : nil))
            .background { if speech.isListening { PulseRing(color: .red) } }
            .disabled(state.isRunning)
            .help("Talk (or hold ⌃⌥Space anywhere)")
            .accessibilityLabel(speech.isListening ? "Stop listening and send" : "Talk")

            Button {
                state.toggleHandsFree()
            } label: {
                Image(systemName: "waveform")
            }
            .buttonStyle(CircleIconButtonStyle(size: 32, tint: state.handsFree ? Color.green : Color.secondary,
                                               fill: state.handsFree ? Color.green.opacity(0.16) : nil))
            .keyboardShortcut("d", modifiers: .command)
            .help("Hands-free voice: mic turns on and off by itself (⌃Space anywhere, ⌘D here)")
            .accessibilityLabel(state.handsFree ? "Turn off hands-free voice" : "Turn on hands-free voice")

            TextField(placeholder, text: $state.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .lineLimit(1...6)
                .focused($composerFocused)
                .disabled(state.isRunning)
                .onSubmit { state.sendDraft() }
                .padding(.vertical, 7)
                .padding(.horizontal, 4)

            if state.isRunning {
                Button(role: .destructive) { state.stop() } label: { Image(systemName: "stop.fill") }
                    .buttonStyle(CircleIconButtonStyle(size: 32, tint: Color.white, fill: Color.red))
                    .keyboardShortcut(.escape, modifiers: [])
                    .help("Stop (Esc)")
                    .accessibilityLabel("Stop")
                    .transition(.scale.combined(with: .opacity))
            } else {
                Button { state.sendDraft() } label: { Image(systemName: "arrow.up") }
                    .buttonStyle(CircleIconButtonStyle(size: 32, filled: canSend, fill: canSend ? nil : Color.secondary.opacity(0.15)))
                    .keyboardShortcut(.return, modifiers: [.command])
                    .disabled(!canSend)
                    .help("Send (⌘↩)")
                    .accessibilityLabel("Send")
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .glassCard(radius: 22, material: .regularMaterial)
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(KTheme.accent, lineWidth: 1.25)
                .opacity(composerFocused ? 0.75 : 0)
        )
        .animation(.easeOut(duration: 0.18), value: composerFocused)
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: state.isRunning)
        .animation(.easeOut(duration: 0.15), value: canSend)
    }
}

/// Level meter and live transcript for hands-free voice.
struct HandsFreeBar: View {
    @ObservedObject var listener: HandsFreeListener

    var body: some View {
        HStack(spacing: 10) {
            WaveformBars(level: listener.level, active: listener.isHearing, bars: 7,
                         color: listener.isHearing ? .green : .secondary, maxHeight: 14)
            Text(listener.isHearing ? (listener.transcript.isEmpty ? "Listening…" : listener.transcript)
                                    : (listener.isEnabled ? "Listening for your next command · say “close” to stop" : "Mic paused while Kestrel talks"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Circle()
                .fill(listener.isEnabled ? Color.green : Color.secondary)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassCard(radius: 16, material: .thinMaterial, shadow: false)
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

// MARK: - Empty state

private struct Suggestion: Identifiable {
    let id = UUID()
    let icon: String
    let tint: Color
    let title: String
    let prompt: String

    static let all: [Suggestion] = [
        Suggestion(icon: "safari", tint: .blue, title: "Search the web",
                   prompt: "Open Safari and search for flights from Chennai to Delhi"),
        Suggestion(icon: "note.text", tint: .yellow, title: "Write a note",
                   prompt: "Make a new note called Groceries with milk and eggs"),
        Suggestion(icon: "questionmark.bubble", tint: .purple, title: "Ask anything",
                   prompt: "What's the difference between RAM and storage?"),
        Suggestion(icon: "folder", tint: .teal, title: "Tidy up",
                   prompt: "Open Finder and show my Downloads folder sorted by date"),
    ]
}

struct EmptyStateView: View {
    let onPick: (String) -> Void
    @State private var spin = false
    @State private var float = false

    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(AngularGradient(colors: [KTheme.orange, KTheme.pink, KTheme.violet, KTheme.orange], center: .center))
                    .frame(width: 112, height: 112)
                    .blur(radius: 26)
                    .opacity(0.55)
                    .rotationEffect(.degrees(spin ? 360 : 0))
                KestrelAvatar(size: 78)
                    .offset(y: float ? -4 : 4)
            }
            .frame(height: 130)
            .onAppear {
                withAnimation(.linear(duration: 9).repeatForever(autoreverses: false)) { spin = true }
                withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true)) { float = true }
            }

            VStack(spacing: 6) {
                Text("What can I do for you?")
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                Text("Ask a question, or tell Kestrel what to do on your Mac.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(Suggestion.all) { s in
                    SuggestionCard(suggestion: s) { onPick(s.prompt) }
                }
            }
            .frame(maxWidth: 580)
            .padding(.top, 6)

            HStack(spacing: 18) {
                ShortcutHint(keys: "⌃⌥Space", label: "Hold to talk")
                ShortcutHint(keys: "⌃Space", label: "Hands-free")
                ShortcutHint(keys: "⌃⌥Esc", label: "Stop")
            }
            .padding(.top, 8)
        }
        .padding(.top, 28)
        .frame(maxWidth: .infinity)
    }
}

private struct SuggestionCard: View {
    let suggestion: Suggestion
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: suggestion.icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(suggestion.tint)
                    .frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(suggestion.tint.opacity(0.15)))
                VStack(alignment: .leading, spacing: 3) {
                    Text(suggestion.title).font(.callout.weight(.semibold)).foregroundStyle(.primary)
                    Text(suggestion.prompt)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
            .glassCard(radius: KTheme.radius, material: .regularMaterial, shadow: hovering)
            .overlay(
                RoundedRectangle(cornerRadius: KTheme.radius, style: .continuous)
                    .strokeBorder(KTheme.accent, lineWidth: 1)
                    .opacity(hovering ? 0.6 : 0)
            )
            .offset(y: hovering ? -2 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: hovering)
        .help("Send: \(suggestion.prompt)")
    }
}

private struct ShortcutHint: View {
    let keys: String
    let label: String

    var body: some View {
        HStack(spacing: 6) {
            Text(keys)
                .font(.caption.monospaced().weight(.medium))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.07)))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Messages

struct MessageRow: View {
    let message: ChatMessage
    var live = false

    var body: some View {
        switch message.kind {
        case .run:
            RunCard(message: message, live: live)
                .padding(.leading, 36)
        case .user:
            HStack {
                Spacer(minLength: 80)
                Text(message.text)
                    .textSelection(.enabled)
                    .font(.system(size: 14))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(KTheme.accent, in: BubbleShape(tail: .trailing))
                    .shadow(color: KTheme.pink.opacity(0.25), radius: 6, y: 3)
            }
        case .assistant:
            AssistantBubble(text: message.text)
        case .action:
            HStack(spacing: 6) {
                Image(systemName: "cursorarrow.click.2").foregroundStyle(KTheme.orange)
                Text(message.text).foregroundStyle(.secondary).textSelection(.enabled)
            }
            .font(.caption)
            .padding(.leading, 36)
        case .notice:
            HStack {
                Spacer(minLength: 0)
                Label(message.text, systemImage: "info.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.orange.opacity(0.1)))
                    .overlay(Capsule().strokeBorder(Color.orange.opacity(0.2), lineWidth: 0.5))
                    .textSelection(.enabled)
                Spacer(minLength: 0)
            }
        case .error:
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "xmark.octagon.fill").foregroundStyle(.red).font(.title3)
                Text(message.text).font(.callout).textSelection(.enabled)
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: KTheme.radius, style: .continuous).fill(Color.red.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: KTheme.radius, style: .continuous).strokeBorder(Color.red.opacity(0.25), lineWidth: 0.75))
            .padding(.leading, 36)
        }
    }
}

/// A rounded bubble with one squarer corner on the speaker's side.
struct BubbleShape: Shape {
    enum Tail { case leading, trailing }
    var tail: Tail
    var radius: CGFloat = 16
    var tailRadius: CGFloat = 5

    func path(in rect: CGRect) -> Path {
        let r = min(radius, rect.height / 2, rect.width / 2)
        let t = min(tailRadius, r)
        // Bottom corner on the speaker's side is tighter.
        let bl = tail == .leading ? t : r
        let br = tail == .trailing ? t : r
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + r, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        p.addArc(center: CGPoint(x: rect.maxX - r, y: rect.minY + r), radius: r,
                 startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - br))
        p.addArc(center: CGPoint(x: rect.maxX - br, y: rect.maxY - br), radius: br,
                 startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        p.addLine(to: CGPoint(x: rect.minX + bl, y: rect.maxY))
        p.addArc(center: CGPoint(x: rect.minX + bl, y: rect.maxY - bl), radius: bl,
                 startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addArc(center: CGPoint(x: rect.minX + r, y: rect.minY + r), radius: r,
                 startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        p.closeSubpath()
        return p
    }
}

private struct AssistantBubble: View {
    let text: String
    @State private var hovering = false
    @State private var copied = false

    private var rendered: AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            KestrelAvatar(size: 26)
            Text(rendered)
                .textSelection(.enabled)
                .font(.system(size: 14))
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.regularMaterial, in: BubbleShape(tail: .leading))
                .overlay(BubbleShape(tail: .leading).stroke(Color.primary.opacity(0.08), lineWidth: 0.75))
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copied = true
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    copied = false
                }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(CircleIconButtonStyle(size: 24, tint: .secondary))
            .opacity(hovering || copied ? 1 : 0)
            .help("Copy")
            .accessibilityLabel("Copy reply")
            Spacer(minLength: 60)
        }
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

/// Shown at the end of the chat while a task runs.
struct ThinkingRow: View {
    let status: String
    let paused: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            KestrelAvatar(size: 26)
            HStack(spacing: 10) {
                if paused {
                    Image(systemName: "pause.circle.fill").foregroundStyle(.orange)
                } else {
                    ThinkingDots(color: KTheme.pink, size: 6)
                }
                Text(status.isEmpty ? "Working…" : status)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .contentTransition(.opacity)
                    .animation(.easeOut(duration: 0.2), value: status)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.thinMaterial, in: BubbleShape(tail: .leading))
            .overlay(BubbleShape(tail: .leading).stroke(KTheme.accent, lineWidth: 1).opacity(0.45))
            Spacer(minLength: 60)
        }
    }
}

// MARK: - Run cards

/// A task's steps in the chat: a glass card with a timeline, one row per step with the screenshot Kestrel saw.
struct RunCard: View {
    let message: ChatMessage
    let live: Bool
    @State private var expanded: Bool?

    private var isExpanded: Bool { expanded ?? live }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { expanded = !isExpanded }
            } label: {
                header.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isExpanded ? "Hide steps" : "Show steps")

            if live {
                ShimmerBar(height: 2).padding(.top, 10)
            }
            if isExpanded {
                Group {
                    if message.steps.isEmpty {
                        Text("Steps show up here as Kestrel works.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        StepTimeline(steps: message.steps, live: live)
                    }
                }
                .padding(.top, 12)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(12)
        .glassCard(radius: KTheme.radius, material: .thinMaterial)
        .animation(.easeOut(duration: 0.2), value: message.steps.count)
    }

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(live ? AnyShapeStyle(KTheme.accent) : AnyShapeStyle(tint.opacity(0.16)))
                if live {
                    Image(systemName: "sparkles")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .symbolEffect(.pulse)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(tint)
                }
            }
            .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 1) {
                Text(live ? "Working" : (message.text.isEmpty ? "Task" : message.text))
                    .font(.callout.weight(.semibold))
                Text("\(message.steps.count) step\(message.steps.count == 1 ? "" : "s") · \(actionCount) action\(actionCount == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
            Spacer(minLength: 8)
            if !isExpanded { thumbStrip }
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
        }
    }

    /// The last few screenshots, fanned out, when the card is collapsed.
    private var thumbStrip: some View {
        let recent = Array(message.steps.filter { $0.thumbnail != nil }.suffix(3))
        return HStack(spacing: -14) {
            ForEach(recent) { step in
                if let data = step.thumbnail, let image = NSImage(data: data) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 40, height: 26)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.white.opacity(0.5), lineWidth: 1))
                        .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                }
            }
        }
    }

    private var actionCount: Int { message.steps.reduce(0) { $0 + $1.actions.count } }

    private var icon: String {
        switch message.text {
        case "Done": return "checkmark"
        case "Failed": return "xmark"
        case "Stopped": return "stop.fill"
        case "Waiting for you": return "questionmark"
        default: return "clock"
        }
    }

    private var tint: Color {
        switch message.text {
        case "Done": return .green
        case "Failed": return .red
        case "Waiting for you": return .blue
        default: return .orange
        }
    }
}

/// Steps joined by a vertical line, newest last. Used by run cards and the floating panel.
struct StepTimeline: View {
    let steps: [RunStep]
    var live = false
    var thumbnailWidth: CGFloat = 120

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                let isLast = index == steps.count - 1
                StepRow(step: step, thumbnailWidth: thumbnailWidth)
                    .padding(.leading, 22)
                    .padding(.bottom, isLast ? 0 : 14)
                    .background(alignment: .topLeading) {
                        TimelineRail(isLast: isLast, active: live && isLast)
                    }
                    .id(step.id)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
    }
}

private struct TimelineRail: View {
    let isLast: Bool
    let active: Bool

    var body: some View {
        ZStack(alignment: .top) {
            if !isLast {
                Rectangle()
                    .fill(LinearGradient(colors: [Color.green.opacity(0.5), Color.secondary.opacity(0.2)],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(width: 2)
                    .frame(maxHeight: .infinity)
                    .padding(.top, 14)
            }
            ZStack {
                if active { PulseRing(color: KTheme.pink) }
                Circle()
                    .fill(active ? AnyShapeStyle(KTheme.accent) : AnyShapeStyle(Color.green))
                Circle().strokeBorder(Color.white.opacity(0.7), lineWidth: 1.5)
            }
            .frame(width: 10, height: 10)
            .padding(.top, 3)
        }
        .frame(width: 12)
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityHidden(true)
    }
}

struct StepRow: View {
    let step: RunStep
    var thumbnailWidth: CGFloat = 120
    @State private var zoomed = false
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if let data = step.thumbnail, let image = NSImage(data: data) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: thumbnailWidth)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75))
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(4)
                            .background(Circle().fill(Color.black.opacity(0.5)))
                            .padding(4)
                            .opacity(hovering ? 1 : 0)
                    }
                    .scaleEffect(hovering ? 1.04 : 1)
                    .shadow(color: .black.opacity(hovering ? 0.2 : 0.06), radius: hovering ? 8 : 2, y: hovering ? 4 : 1)
                    .onHover { hovering = $0 }
                    .animation(.spring(response: 0.3, dampingFraction: 0.7), value: hovering)
                    .onTapGesture { zoomed = true }
                    .help("Click to enlarge")
                    .accessibilityLabel("Screenshot for step \(step.number)")
                    .accessibilityAddTraits(.isButton)
                    .popover(isPresented: $zoomed) {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 680)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .padding(10)
                    }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Step \(step.number)")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                if step.actions.isEmpty {
                    Label("Looked at the screen", systemImage: "eye")
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
        HStack(alignment: .firstTextBaseline, spacing: 5) {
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
                .navigationSplitViewColumnWidth(min: 200, ideal: 250, max: 340)
        } detail: {
            ChatView(speech: state.speech, permissions: state.permissions)
        }
        .navigationTitle(state.chats.first(where: { $0.id == state.currentChatID })?.displayTitle ?? "Kestrel")
        .navigationSubtitle(state.status)
        .routineEditorSheet(state)
    }
}

struct ChatSidebar: View {
    @EnvironmentObject var state: AppState
    @State private var renaming: UUID?
    @State private var renameText = ""
    @State private var confirmClearAll = false
    @State private var query = ""

    private var selection: Binding<UUID?> {
        Binding(get: { state.currentChatID }, set: { if let id = $0 { state.selectChat(id) } })
    }

    var body: some View {
        List(selection: selection) {
            if query.isEmpty { RoutinesSection() }
            ForEach(groups, id: \.title) { group in
                Section(group.title) {
                    ForEach(group.chats) { chat in row(chat).tag(chat.id as UUID?) }
                }
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $query, placement: .sidebar, prompt: "Search chats")
        .disabled(state.isRunning)
        .onDeleteCommand { if let id = state.currentChatID { state.deleteChat(id) } }
        .toolbar {
            ToolbarItem {
                Button { state.newChat() } label: { Label("New Chat", systemImage: "square.and.pencil") }
                    .disabled(state.isRunning)
                    .help("New chat (⌘N)")
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { brandHeader }
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .confirmationDialog("Delete all chats?", isPresented: $confirmClearAll) {
            Button("Delete All", role: .destructive) { state.deleteAllChats() }
        } message: {
            Text("Every saved chat and its step screenshots are removed from this Mac.")
        }
    }

    private var brandHeader: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                KestrelAvatar(size: 30)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Kestrel").font(.system(size: 15, weight: .bold, design: .rounded))
                    HStack(spacing: 5) {
                        Circle()
                            .fill(state.isRunning ? (state.isPaused ? Color.orange : Color.green) : Color.secondary.opacity(0.6))
                            .frame(width: 6, height: 6)
                        Text(state.isRunning ? (state.isPaused ? "Paused" : "Working") : "Ready")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            Button { state.newChat() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus")
                    Text("New Chat")
                    Spacer()
                    Text("⌘N").font(.caption).foregroundStyle(.secondary)
                }
                .font(.callout.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.06)))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(KTheme.accent, lineWidth: 1).opacity(0.5))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(state.isRunning)
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Chip(text: state.mode == .guide ? "Guide" : "Act",
                 systemImage: state.mode == .guide ? "hand.point.up.left.fill" : "cursorarrow.click.2",
                 tint: KTheme.pink)
            Text("\(state.chats.filter { !$0.messages.isEmpty }.count) chats").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Menu {
                Button("Delete All Chats…", role: .destructive) { confirmClearAll = true }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(state.isRunning)
                .accessibilityLabel("More")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func row(_ chat: ChatSession) -> some View {
        if renaming == chat.id {
            TextField("Name", text: $renameText)
                .onSubmit { state.renameChat(chat.id, to: renameText); renaming = nil }
                .onExitCommand { renaming = nil }
        } else {
            HStack(spacing: 8) {
                Image(systemName: icon(for: chat))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(chat.id == state.currentChatID && state.isRunning ? AnyShapeStyle(KTheme.accent) : AnyShapeStyle(Color.secondary))
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text(chat.displayTitle).lineLimit(1)
                    Text(chat.updated, format: .relative(presentation: .named))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2)
            .contextMenu {
                Button("Rename…") { renameText = chat.title; renaming = chat.id }
                Button("Delete", role: .destructive) { state.deleteChat(chat.id) }
            }
        }
    }

    private func icon(for chat: ChatSession) -> String {
        if chat.id == state.currentChatID && state.isRunning { return "sparkles" }
        return chat.messages.contains { $0.kind == .run } ? "bolt.horizontal.circle" : "bubble.left"
    }

    private struct ChatGroup { let title: String; let chats: [ChatSession] }

    private var filteredChats: [ChatSession] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return state.chats }
        return state.chats.filter { chat in
            chat.displayTitle.localizedCaseInsensitiveContains(q)
                || chat.messages.contains { $0.text.localizedCaseInsensitiveContains(q) }
        }
    }

    private var groups: [ChatGroup] {
        let cal = Calendar.current
        let now = Date()
        var today: [ChatSession] = [], week: [ChatSession] = [], older: [ChatSession] = []
        for chat in filteredChats {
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
            HStack(spacing: 10) {
                ZStack {
                    if hud.paused {
                        Circle().fill(Color.orange.opacity(0.18))
                        Image(systemName: "pause.fill").foregroundStyle(.orange).font(.system(size: 13, weight: .bold))
                    } else {
                        PulseRing(color: KTheme.pink)
                        KestrelAvatar(size: 30)
                    }
                }
                .frame(width: 30, height: 30)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(hud.paused ? "Paused" : "Kestrel is working")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        if !hud.modeLabel.isEmpty {
                            Text(hud.modeLabel)
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(KTheme.accent))
                        }
                        if listener.isHearing {
                            WaveformBars(level: listener.level, active: true, bars: 5, color: .green, maxHeight: 10)
                        }
                    }
                    Text(statusText)
                        .font(.callout.weight(.medium))
                        .lineLimit(hud.expanded ? 2 : 1)
                        .truncationMode(.tail)
                        .contentTransition(.opacity)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button { hud.expanded.toggle() } label: {
                    Image(systemName: "chevron.up")
                        .rotationEffect(.degrees(hud.expanded ? 180 : 0))
                }
                .buttonStyle(CircleIconButtonStyle(size: 26, tint: .secondary))
                .help(hud.expanded ? "Hide steps" : "Show steps")
                .accessibilityLabel(hud.expanded ? "Hide steps" : "Show steps")

                Button(action: onPause) { Image(systemName: hud.paused ? "play.fill" : "pause.fill") }
                    .buttonStyle(CircleIconButtonStyle(size: 30, tint: .orange, fill: Color.orange.opacity(0.18)))
                    .help(hud.paused ? "Resume" : "Pause")
                    .accessibilityLabel(hud.paused ? "Resume" : "Pause")

                Button(action: onStop) { Image(systemName: "stop.fill") }
                    .buttonStyle(CircleIconButtonStyle(size: 30, tint: Color.white, fill: Color.red))
                    .help("Stop (Esc Esc)")
                    .accessibilityLabel("Stop")
            }
            if hud.expanded {
                Divider().opacity(0.5)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            if hud.steps.isEmpty {
                                HStack(spacing: 8) {
                                    ThinkingDots(color: KTheme.pink, size: 5)
                                    Text("Steps show up here as Kestrel works.").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            StepTimeline(steps: hud.steps, live: !hud.paused, thumbnailWidth: 104)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, 4)
                    }
                    .onChange(of: hud.steps.last?.actions.count) { scrollToEnd(proxy) }
                    .onChange(of: hud.steps.count) { scrollToEnd(proxy) }
                }
                .transition(.opacity)
            }
        }
        .padding(12)
        .frame(width: HUDController.width,
               height: hud.expanded ? HUDController.expandedHeight : HUDController.collapsedHeight, alignment: .top)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75)
        )
        .overlay(alignment: .top) {
            ShimmerBar(height: 2, active: !hud.paused)
                .padding(.horizontal, 22)
                .padding(.top, 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .animation(.easeOut(duration: 0.18), value: hud.paused)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: hud.expanded)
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
                        Text(kind.rawValue + (kind.required ? "" : (kind == .screen ? " (optional)" : " (for voice)"))).bold()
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
            HStack(spacing: 12) {
                KestrelAvatar(size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Set up Kestrel").font(.system(size: 22, weight: .bold, design: .rounded))
                    Text("Two quick steps and Kestrel can work on your Mac.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            SetupStep(number: 1, title: "AI model", done: state.keyReady) { ProviderEditor() }
            SetupStep(number: 2, title: "Permissions", done: permissions.allRequiredGranted) {
                PermissionRows(permissions: permissions)
            }
            HStack {
                Text("Your key stays in the macOS Keychain. Screenshots go only to the provider you pick here.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 540)
    }
}

/// A numbered card in the setup sheet; the number turns into a check when the step is done.
private struct SetupStep<Content: View>: View {
    let number: Int
    let title: String
    let done: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ZStack {
                    Circle().fill(done ? AnyShapeStyle(Color.green) : AnyShapeStyle(KTheme.accent))
                    if done {
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                    } else {
                        Text("\(number)").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                    }
                }
                .frame(width: 22, height: 22)
                Text(title).font(.headline)
            }
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(radius: KTheme.radius, material: .regularMaterial, shadow: false)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: done)
    }
}


/// Settings: one tab per area, like other Mac apps.
struct SettingsView: View {
    @EnvironmentObject var state: AppState
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var confirmClearChats = false

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label("General", systemImage: "gearshape") }
            aiModelsTab
                .tabItem { Label("AI Models", systemImage: "cpu") }
            UsageView(usage: UsageStore.shared)
                .tabItem { Label("Usage", systemImage: "chart.bar.xaxis") }
            voiceTab
                .tabItem { Label("Voice", systemImage: "waveform") }
            agentTab
                .tabItem { Label("Agent", systemImage: "cursorarrow.click.2") }
            privacyTab
                .tabItem { Label("Privacy", systemImage: "hand.raised") }
        }
        .frame(width: 600, height: 600)
    }

    // MARK: General

    private var generalTab: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    KestrelAvatar(size: 52)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Kestrel").font(.system(size: 20, weight: .bold, design: .rounded))
                        Text("Version \(appVersion)").font(.caption).foregroundStyle(.secondary)
                        Text("Operates your Mac by voice or chat.").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Chip(text: state.keyReady ? "Ready" : "Needs a key",
                         systemImage: state.keyReady ? "checkmark" : "key.fill",
                         tint: state.keyReady ? .green : .orange)
                }
                .padding(.vertical, 4)
            }
            Section("Startup") {
                Toggle("Open Kestrel at login", isOn: Binding(
                    get: { launchAtLogin },
                    set: { launchAtLogin = LaunchAtLogin.set($0) }
                ))
            }
            Section("Default mode") {
                Picker("Mode", selection: $state.mode) {
                    Text("Guide (point and explain)").tag(AgentMode.guide)
                    Text("Act (do it for me)").tag(AgentMode.act)
                }
                .pickerStyle(.segmented)
                .disabled(state.isRunning)
            }
            Section("Keyboard shortcuts") {
                ShortcutRow(keys: "⌃⌥Space", what: "Hold to talk, release to send")
                ShortcutRow(keys: "⌃Space", what: "Hands-free voice on or off")
                ShortcutRow(keys: "⌃⌥Esc", what: "Stop a running task")
                ShortcutRow(keys: "Esc Esc", what: "Stop (Esc once clears drawings)")
                ShortcutRow(keys: "⇧⌘P", what: "Pause or resume")
                ShortcutRow(keys: "⌘N", what: "New chat")
            }
            Section {
                Toggle("Show the floating bar at all times", isOn: $state.showFloatingBar)
                Toggle(isOn: $state.commandBarEnabled) {
                    ShortcutRow(keys: "⌥Space", what: "Command bar: type or speak a task")
                }
                Toggle(isOn: $state.textActionsEnabled) {
                    ShortcutRow(keys: "⌃⌥T", what: "Text actions on selected text")
                }
            } header: {
                Text("Shortcuts")
            } footer: {
                Text("The floating bar sits above the Dock and hides while a task runs. Text actions summarize, explain, translate or fix the text you selected in any app; password fields are never read.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.2"
    }

    // MARK: AI Models

    private var aiModelsTab: some View {
        Form {
            Section("Usage") {
                UsageCompactCard(usage: UsageStore.shared)
            }
            Section("AI model") {
                ProviderEditor()
            }
            FallbackSettingsSection()
        }
        .formStyle(.grouped)
    }

    // MARK: Voice

    private var voiceTab: some View {
        Form {
            Section("Speech") {
                TextField("Speech language (e.g. en-IN, ta-IN)", text: $state.speechLocale)
                Toggle("Show listening bar at the top of the screen", isOn: $state.showListeningBar)
                Text("Hold ⌃⌥Space to talk, release to send. ⌃⌥Esc stops a running task.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Spoken replies") {
                Toggle("Speak replies aloud", isOn: $state.speakReplies)
                VoiceEditor()
            }
            Section("Conversation") {
                Toggle("Keep listening after a spoken command", isOn: $state.keepListening)
                Text("After you talk to Kestrel, the mic stays on for your next command. Say “close”, “goodbye” or “that's all” to stop listening.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Hands-free") {
                Toggle("Hands-free voice (mic turns on and off by itself)", isOn: Binding(
                    get: { state.handsFree }, set: { state.setHandsFree($0) }))
                Toggle("Require wake word", isOn: $state.wakeWordRequired)
                TextField("Wake word", text: $state.wakeWord).disabled(!state.wakeWordRequired)
                Text("⌃Space toggles hands-free anywhere (macOS may use ⌃Space for switching input sources; turn that off in System Settings > Keyboard > Keyboard Shortcuts > Input Sources). While hands-free is on, replies are spoken and the mic pauses while Kestrel talks. Say “stop” to stop a running task.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Agent

    private var agentTab: some View {
        Form {
            Section("Running tasks") {
                Stepper("Step limit per task: \(state.maxSteps)", value: $state.maxSteps, in: 5...100, step: 5)
                Toggle("Pause when I use the mouse or keyboard", isOn: $state.pauseOnTakeover)
                Picker("Screenshots", selection: $state.screenshotPolicy) {
                    ForEach(LookMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Text("Kestrel reads windows through Accessibility. Only when needed: it captures the screen (and macOS shows the recording indicator) only when it asks to look, a page has too few readable elements, or actions keep failing. Questions never capture.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Off: Kestrel keeps working while you use your Mac. It moves the real pointer, so if you click at the same moment, a click may land in the wrong place. Pause or stop anytime from the floating panel, the menu bar, or Esc Esc.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Kestrel always asks before sending, deleting, paying, quitting apps or opening System Settings. It never types into password fields.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Guidance") {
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
            }
            Section("Custom instructions") {
                TextEditor(text: $state.customInstructions)
                    .font(.body)
                    .frame(height: 90)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.3)))
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Privacy

    private var privacyTab: some View {
        Form {
            Section("Remembered facts (\(state.memory.count))") {
                if state.memory.isEmpty {
                    Text("Nothing yet. Say “remember that …” and Kestrel will keep it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(state.memory, id: \.self) { fact in
                    HStack {
                        Image(systemName: "brain").foregroundStyle(KTheme.pink)
                        Text(fact).lineLimit(2)
                        Spacer()
                        Button { state.deleteMemory(fact) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .help("Forget this")
                            .accessibilityLabel("Forget this")
                    }
                }
                if !state.memory.isEmpty {
                    Button("Reset all memory", role: .destructive) { state.resetMemory() }
                }
                Text("These are your own preferences, sent to the model as data. They can't override Kestrel's safety rules.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Chat history") {
                LabeledContent("Saved chats", value: "\(state.chats.filter { !$0.messages.isEmpty }.count)")
                Button("Delete All Chats…", role: .destructive) { confirmClearChats = true }
                    .disabled(state.isRunning)
                Text("Chats and step screenshots are stored only on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Permissions") { PermissionRows(permissions: state.permissions) }
        }
        .formStyle(.grouped)
        .confirmationDialog("Delete all chats?", isPresented: $confirmClearChats) {
            Button("Delete All", role: .destructive) { state.deleteAllChats() }
        } message: {
            Text("Every saved chat and its step screenshots are removed from this Mac.")
        }
    }
}

private struct ShortcutRow: View {
    let keys: String
    let what: String

    var body: some View {
        HStack {
            Text(what)
            Spacer()
            Text(keys)
                .font(.callout.monospaced().weight(.medium))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.07)))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        }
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

/// The menu bar popover: status, a quick task field and the main controls.
struct MenuBarPopover: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var speech: SpeechInput
    @Environment(\.openWindow) private var openWindow
    @State private var quick = ""
    @FocusState private var quickFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if state.isRunning {
                ShimmerBar(height: 3, active: !state.isPaused)
            }
            quickField
            controls
            MenuBarRoutines()
            Divider()
            VStack(spacing: 2) {
                Button {
                    state.newChat()
                    openMain()
                } label: { MenuRow(title: "New Chat", systemImage: "square.and.pencil", shortcut: "⌘N") }
                .disabled(state.isRunning)
                Button { openMain() } label: { MenuRow(title: "Open Kestrel", systemImage: "macwindow") }
                SettingsLink { MenuRow(title: "Settings…", systemImage: "gearshape", shortcut: "⌘,") }
                Button { NSApp.terminate(nil) } label: { MenuRow(title: "Quit Kestrel", systemImage: "power", shortcut: "⌘Q") }
                    .keyboardShortcut("q")
            }
            .buttonStyle(MenuRowButtonStyle())
        }
        .padding(14)
        .frame(width: 320)
        .onAppear { quickFocused = true }
    }

    private var header: some View {
        HStack(spacing: 10) {
            KestrelAvatar(size: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text("Kestrel").font(.system(size: 15, weight: .bold, design: .rounded))
                Text(state.status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Chip(text: state.mode == .guide ? "Guide" : "Act",
                 systemImage: state.mode == .guide ? "hand.point.up.left.fill" : "cursorarrow.click.2",
                 tint: KTheme.pink)
        }
    }

    private var quickField: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .foregroundStyle(KTheme.accent)
            TextField("Ask Kestrel to do something…", text: $quick)
                .textFieldStyle(.plain)
                .focused($quickFocused)
                .onSubmit(sendQuick)
                .disabled(state.isRunning)
            Button(action: sendQuick) { Image(systemName: "arrow.up") }
                .buttonStyle(CircleIconButtonStyle(size: 24, filled: canSend, fill: canSend ? nil : Color.secondary.opacity(0.15)))
                .disabled(!canSend || state.isRunning)
                .accessibilityLabel("Send")
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .glassCard(radius: 12, material: .thinMaterial, shadow: false)
    }

    private var canSend: Bool { !quick.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var controls: some View {
        HStack(spacing: 8) {
            QuickTile(title: speech.isListening ? "Send" : "Talk",
                      systemImage: speech.isListening ? "mic.fill" : "mic",
                      tint: .red, active: speech.isListening) { state.toggleListening() }
                .disabled(state.isRunning)
            QuickTile(title: "Hands-free", systemImage: "waveform",
                      tint: .green, active: state.handsFree) { state.toggleHandsFree() }
            QuickTile(title: state.isPaused ? "Resume" : "Pause",
                      systemImage: state.isPaused ? "play.fill" : "pause.fill",
                      tint: .orange, active: state.isPaused) { state.togglePause() }
                .disabled(!state.isRunning)
            QuickTile(title: "Stop", systemImage: "stop.fill",
                      tint: .red, active: false) { state.stop() }
                .disabled(!state.isRunning)
        }
    }

    private func sendQuick() {
        let text = quick
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !state.isRunning else { return }
        quick = ""
        state.send(text)
        // Setup problems are explained in the chat window.
        if state.showSetup { openMain() }
    }

    private func openMain() {
        openWindow(id: "main")
        NSApp.activate()
    }
}

private struct QuickTile: View {
    let title: String
    let systemImage: String
    let tint: Color
    let active: Bool
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(active ? Color.white : tint)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(active ? tint : tint.opacity(hovering ? 0.22 : 0.13)))
                    .background { if active { PulseRing(color: tint) } }
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.4)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .accessibilityLabel(title)
    }
}

private struct MenuRow: View {
    let title: String
    let systemImage: String
    var shortcut: String?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage).frame(width: 18)
            Text(title)
            Spacer()
            if let shortcut { Text(shortcut).foregroundStyle(.secondary).font(.caption) }
        }
    }
}

private struct MenuRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration)
    }

    private struct Row: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.callout)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hovering && isEnabled ? Color.accentColor.opacity(0.85) : Color.clear)
                )
                .foregroundStyle(hovering && isEnabled ? Color.white : Color.primary)
                .opacity(isEnabled ? 1 : 0.4)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}
