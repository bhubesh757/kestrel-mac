import AppKit
import Combine
import KestrelCore
import SwiftUI

/// The floating command bar: a small dark pill docked at the bottom centre of the screen (above the Dock).
/// ⌥Space focuses it; type a task and press Return, or tap the mic to talk. With "Show the floating bar
/// at all times" on it stays visible (never taking focus until clicked) and hides while a task runs.
@MainActor
final class CommandBarController {
    static let width: CGFloat = 340
    static let pillWidth: CGFloat = 300
    static let pillHeight: CGFloat = 44
    static let rowHeight: CGFloat = 30
    static let maxRows = 4

    final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
    }

    private let model = CommandBarModel()
    private var panel: Panel?
    private weak var state: AppState?
    private var cancellables = Set<AnyCancellable>()
    private var observers: [NSObjectProtocol] = []
    private var keyMonitor: Any?
    private var clickMonitor: Any?
    /// Focused by the hotkey or a click; typing goes to the bar.
    private var active = false
    /// The × was pressed: stay hidden until ⌥Space, even with "always show" on.
    private var dismissed = false

    /// Builds the panel and starts following the app state. Call once from `AppState.start()`.
    func attach(state: AppState) {
        guard self.state == nil else { return }
        self.state = state
        // The listening bar's × needs the state too; AppState attaches both during start().
        ListeningBarController.appState = state
        let p = Panel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: height(rows: 0)),
                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        let view = CommandBarView(model: model, state: state, speech: state.speech, listener: state.listener,
                                  onSubmit: { [weak self] text in self?.submit(text) },
                                  onClose: { [weak self] in self?.close(dismiss: true) },
                                  onToggleMode: { [weak self] in self?.toggleMode() })
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = []
        p.contentView = hosting
        panel = p

        observers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: p, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.activate() }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: p, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.active else { return }
                self.close(dismiss: false)
            }
        })
        // @Published fires before the value changes, so read the state on the next main-queue turn.
        state.$isRunning.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
            .store(in: &cancellables)
        state.$showFloatingBar.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
            .store(in: &cancellables)
        // The dropdown grows and shrinks with the suggestions.
        model.objectWillChange.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.resize() } }
            .store(in: &cancellables)
        refresh()
    }

    // MARK: Showing

    /// ⌥Space: focus the bar, or put it away when it already has focus.
    func toggle() {
        guard let p = panel else { return }
        if active && p.isVisible { close(dismiss: false) } else { open() }
    }

    func open() {
        guard let state, let p = panel else { return }
        if state.isRunning {
            NSSound.beep()   // the task HUD is up; ⌃⌥Esc stops the task
            return
        }
        dismissed = false
        model.query = ""
        model.hint = nil
        place(p)
        p.makeKeyAndOrderFront(nil)
        activate()
    }

    /// Esc, a click elsewhere or Return: drop focus. With "always show" on the pill stays docked;
    /// `dismiss` (the ×) hides it until the next ⌥Space.
    func close(dismiss: Bool) {
        if dismiss { dismissed = true }
        active = false
        model.query = ""
        model.selection = -1
        model.hint = nil
        removeMonitors()
        // Ordering out gives the keyboard back to the app the user was in.
        panel?.orderOut(nil)
        refresh()
    }

    /// Shows the docked pill or hides it, from the settings and whether a task runs.
    func refresh() {
        guard let state, let p = panel else { return }
        if state.isRunning {
            if active { active = false; removeMonitors() }
            p.orderOut(nil)
            return
        }
        if active { return }
        if state.showFloatingBar && !dismissed {
            resize()
            if !p.isVisible { place(p) }
            p.orderFrontRegardless()
        } else {
            p.orderOut(nil)
        }
    }

    /// The panel became key (hotkey or a click into the docked pill).
    private func activate() {
        model.candidates = recentTasks()
        model.routinePrompts = Set(state?.routines.map { $0.prompt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } ?? [])
        model.focusRequest += 1
        guard !active else { return }
        active = true
        installMonitors()
    }

    // MARK: Running

    private func submit(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let state else { return }
        guard !state.isRunning else {
            model.hint = "Kestrel is busy. ⌃⌥Esc stops it."
            return
        }
        state.send(text)
        let started = state.isRunning
        close(dismiss: false)
        if !started {
            // send() refused (no key or permissions): the chat window says why.
            NSApp.activate(ignoringOtherApps: true)
            state.mainWindow?.makeKeyAndOrderFront(nil)
        }
    }

    private func toggleMode() {
        guard let state, !state.isRunning else { return }
        state.mode = state.mode == .act ? .guide : .act
    }

    /// The user's own tasks from every chat, newest first, then saved routines, without repeats.
    private func recentTasks() -> [String] {
        guard let state else { return [] }
        var texts = state.messages.reversed().filter { $0.kind == .user }.map(\.text)
        for chat in state.chats {
            texts += chat.messages.reversed().filter { $0.kind == .user }.map(\.text)
        }
        texts = Array(CommandSuggestions.dedupe(texts).prefix(300))
        texts += state.routines.map(\.prompt)
        return CommandSuggestions.dedupe(texts)
    }

    // MARK: Keys and clicks

    private func installMonitors() {
        removeMonitors()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, let p = self.panel, event.window === p else { return false }
                return self.handleKey(event)
            }
            return handled ? nil : event
        }
        // Clicks in other apps (they don't make our panel resign key).
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.active else { return }
                self.close(dismiss: false)
            }
        }
    }

    private func removeMonitors() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        keyMonitor = nil
        clickMonitor = nil
    }

    /// True when the key was used.
    private func handleKey(_ event: NSEvent) -> Bool {
        let rows = model.suggestions.count
        switch Int(event.keyCode) {
        case 53:  // Esc
            close(dismiss: false)
            return true
        case 125:  // ↓
            guard rows > 0 else { return false }
            model.selection = min(model.selection + 1, rows - 1)
            return true
        case 126:  // ↑
            guard rows > 0 else { return false }
            model.selection = max(model.selection - 1, -1)
            return true
        case 36, 76:  // Return, Enter
            let items = model.suggestions
            if model.selection >= 0 && model.selection < items.count {
                submit(items[model.selection])
            } else {
                submit(model.query)
            }
            return true
        default:
            if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
               event.charactersIgnoringModifiers?.lowercased() == "g" {
                toggleMode()
                return true
            }
            return false
        }
    }

    // MARK: Layout

    private func height(rows: Int) -> CGFloat {
        let dropdown: CGFloat = rows > 0 ? CGFloat(rows) * Self.rowHeight + 8 + 6 : 0
        return 10 + dropdown + Self.pillHeight + 6 + 16 + 8
    }

    /// Bottom centre of the screen under the mouse, just above the Dock.
    private func place(_ p: NSPanel) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return }
        let vf = screen.visibleFrame
        let h = height(rows: model.suggestions.count)
        p.setFrame(NSRect(x: vf.midX - Self.width / 2, y: vf.minY + 18, width: Self.width, height: h), display: true)
    }

    /// Keeps the bottom edge still while the dropdown above the pill changes.
    private func resize() {
        guard let p = panel else { return }
        let h = height(rows: model.suggestions.count)
        guard abs(p.frame.height - h) > 0.5 else { return }
        var f = p.frame
        f.size.height = h
        p.setFrame(f, display: true)
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
    }
}

@MainActor
final class CommandBarModel: ObservableObject {
    @Published var query = ""
    /// The highlighted suggestion; -1 runs what is typed.
    @Published var selection = -1
    /// Replaces the "Speak to Kestrel" line for a moment, e.g. when Kestrel is busy.
    @Published var hint: String?
    /// Bumped to move the keyboard focus into the field.
    @Published var focusRequest = 0
    var candidates: [String] = []
    /// Lowercased routine prompts, to mark them in the list.
    var routinePrompts: Set<String> = []

    /// Shown only while typing.
    var suggestions: [String] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return CommandSuggestions.filter(candidates, query: query, limit: CommandBarController.maxRows)
    }
}

struct CommandBarView: View {
    @ObservedObject var model: CommandBarModel
    @ObservedObject var state: AppState
    @ObservedObject var speech: SpeechInput
    @ObservedObject var listener: HandsFreeListener
    let onSubmit: (String) -> Void
    let onClose: () -> Void
    let onToggleMode: () -> Void
    @FocusState private var focused: Bool

    /// The thin light-teal edge of the pill.
    static let glow = Color(red: 0x6F / 255.0, green: 0xB7 / 255.0, blue: 0xD6 / 255.0)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let items = model.suggestions
            if !items.isEmpty {
                dropdown(items)
            }
            pill
            footer
        }
        .padding(.leading, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .environment(\.colorScheme, .dark)
        .onAppear { focused = true }
        .onChange(of: model.focusRequest) { focused = true }
        .onChange(of: model.query) {
            model.selection = -1
            model.hint = nil
        }
    }

    // MARK: Pill

    /// The mic stays on for the next command (a voice conversation or hands-free) and no task runs.
    private var conversing: Bool { (state.voiceConversation || state.handsFree) && !state.isRunning }

    /// What hands-free is hearing right now; typed text takes precedence.
    private var heard: String {
        guard conversing, listener.isHearing, model.query.isEmpty else { return "" }
        return listener.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var pill: some View {
        HStack(spacing: 8) {
            if speech.isListening {
                Text(speech.transcript.isEmpty ? "Listening…" : speech.transcript)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                if conversing {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                }
                TextField("", text: $model.query,
                          prompt: Text(conversing ? "Listening\u{2026} say \u{201C}close\u{201D} to stop" : "Control computer")
                              .foregroundColor(Color.white.opacity(conversing ? 0.8 : 0.45)))
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.white)
                    .focused($focused)
                    .frame(maxWidth: .infinity)
                    // Hidden, not removed, so the field keeps the keyboard focus.
                    .opacity(heard.isEmpty ? 1 : 0)
                    .overlay(alignment: .leading) {
                        if !heard.isEmpty {
                            Text(heard)
                                .font(.system(size: 14))
                                .foregroundStyle(Color.white)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                    }
            }
            Button {
                state.toggleListening()
            } label: {
                Image(systemName: speech.isListening ? "stop.fill" : "mic.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(speech.isListening ? Color.red : Color.white.opacity(0.85))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.white.opacity(speech.isListening ? 0.16 : 0.08)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(speech.isListening ? "Stop and send" : "Talk to Kestrel")
            .disabled(state.isRunning)
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .frame(width: CommandBarController.pillWidth, height: CommandBarController.pillHeight)
        .background(Capsule().fill(Color.black.opacity(0.85)))
        .overlay(Capsule().strokeBorder(Self.glow.opacity(0.6), lineWidth: 1))
        .shadow(color: Self.glow.opacity(0.25), radius: 6)
        .overlay(alignment: .topTrailing) {
            closeButton.offset(x: 7, y: -7)
        }
    }

    private var closeButton: some View {
        Button {
            if conversing { state.endVoiceConversation() } else { onClose() }
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 7, weight: .heavy))
                .foregroundStyle(Color.black.opacity(0.8))
                .frame(width: 16, height: 16)
                .background(Circle().fill(Color(white: 0.92)))
                .shadow(color: Color.black.opacity(0.3), radius: 1.5, y: 0.5)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(conversing ? "Stop listening" : "Close")
        .accessibilityLabel(conversing ? "Stop listening" : "Close")
    }

    // MARK: Below the pill

    private var footer: some View {
        HStack(spacing: 6) {
            Button(action: onToggleMode) {
                Text(state.mode == .act ? "Act" : "Guide")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.7))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.black.opacity(0.55)))
                    .overlay(Capsule().strokeBorder(Self.glow.opacity(0.35), lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .help("Act does it for you; Guide points and explains. ⌘G switches.")
            .disabled(state.isRunning)
            Spacer(minLength: 4)
            Text(model.hint ?? "Speak to Kestrel (⌥Space)")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: CommandBarController.pillWidth, height: 16)
    }

    // MARK: Suggestions

    private func dropdown(_ items: [String]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, text in
                HStack(spacing: 8) {
                    Image(systemName: model.routinePrompts.contains(text.lowercased()) ? "repeat" : "clock.arrow.circlepath")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.5))
                    Text(text.replacingOccurrences(of: "\n", with: " "))
                        .font(.system(size: 13))
                        .foregroundStyle(Color.white.opacity(0.9))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .frame(height: CommandBarController.rowHeight)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(index == model.selection ? Self.glow.opacity(0.22) : Color.clear)
                        .padding(.horizontal, 4)
                )
                .contentShape(Rectangle())
                .onTapGesture { onSubmit(text) }
            }
        }
        .padding(.vertical, 4)
        .frame(width: CommandBarController.pillWidth)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black.opacity(0.85)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Self.glow.opacity(0.35), lineWidth: 1))
    }
}
