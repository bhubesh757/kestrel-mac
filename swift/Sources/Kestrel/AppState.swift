import AppKit
import AVFoundation
import Foundation
import KestrelCore
import SwiftUI

struct ChatMessage: Identifiable, Equatable {
    enum Kind { case user, assistant, action, notice, error }
    let id = UUID()
    let kind: Kind
    let text: String
}

/// App-wide state: chat log, settings, the running agent, voice and the stop controls.
@MainActor
final class AppState: ObservableObject {
    @Published var messages: [ChatMessage] = []
    @Published var draft = ""
    @Published var status = "Ready"
    @Published private(set) var isRunning = false
    @Published private(set) var hasKey = false
    @Published var showSetup = false

    @Published var provider: LLMProvider {
        didSet {
            defaults.set(provider.rawValue, forKey: "provider")
            model = Self.storedModel(provider, defaults)
            baseURL = Self.storedBaseURL(provider, defaults)
            hasKey = Keychain.read(for: provider) != nil
        }
    }
    /// Model id for the selected provider; each provider remembers its own.
    @Published var model: String { didSet { defaults.set(model, forKey: "model.\(provider.rawValue)") } }
    /// Server address for providers whose base URL the user edits; each remembers its own.
    @Published var baseURL: String {
        didSet { if provider.editableBaseURL { defaults.set(baseURL, forKey: "baseURL.\(provider.rawValue)") } }
    }
    /// True when the selected provider has what it needs to be called.
    var keyReady: Bool { hasKey || !provider.needsKey }
    /// "" picks the best installed voice.
    @Published var voiceIdentifier: String { didSet { defaults.set(voiceIdentifier, forKey: "voiceIdentifier") } }
    @Published var speechRate: Float { didSet { defaults.set(speechRate, forKey: "speechRate") } }
    @Published var maxSteps: Int { didSet { defaults.set(maxSteps, forKey: "maxSteps") } }
    @Published var speakReplies: Bool { didSet { defaults.set(speakReplies, forKey: "speakReplies") } }
    @Published var speechLocale: String { didSet { defaults.set(speechLocale, forKey: "speechLocale") } }
    @Published var mode: AgentMode { didSet { defaults.set(mode.rawValue, forKey: "agentMode") } }
    @Published var actionSpeed: ActionSpeed {
        didSet {
            defaults.set(actionSpeed.rawValue, forKey: "actionSpeed")
            OverlayController.shared.glideSeconds = actionSpeed.glideSeconds
        }
    }
    @Published var customInstructions: String { didSet { defaults.set(customInstructions, forKey: "customInstructions") } }
    @Published private(set) var memory: [String] { didSet { defaults.set(memory, forKey: "memory") } }

    let permissions = Permissions()
    let speech = SpeechInput()
    let listener = HandsFreeListener()
    weak var mainWindow: NSWindow?

    private let defaults = UserDefaults.standard
    private let speaker = Speaker()
    private let hotkeys = Hotkeys()
    private let hud = HUDController()
    private let desktop = MacDesktop()
    private let escape = EscapeMonitor()
    private var takeover: TakeoverMonitor?
    /// Set when the user (not the model) ended the run, so the chat says why.
    private var stopReason: String?
    private var agent: Agent?
    private var runTask: Task<Void, Never>?
    private var conversation: [String] = []
    private var lastOtherApp: NSRunningApplication?
    private var started = false
    private var activationObserver: NSObjectProtocol?

    init() {
        let d = UserDefaults.standard
        let savedProvider = LLMProvider(rawValue: d.string(forKey: "provider") ?? "") ?? .gemini
        provider = savedProvider
        model = Self.storedModel(savedProvider, d)
        baseURL = Self.storedBaseURL(savedProvider, d)
        voiceIdentifier = d.string(forKey: "voiceIdentifier") ?? ""
        let rate = (d.object(forKey: "speechRate") as? NSNumber)?.floatValue ?? AVSpeechUtteranceDefaultSpeechRate
        speechRate = min(max(rate, 0.35), 0.6)
        let steps = d.integer(forKey: "maxSteps")
        maxSteps = steps == 0 ? 25 : steps
        speakReplies = d.object(forKey: "speakReplies") as? Bool ?? false
        speechLocale = d.string(forKey: "speechLocale") ?? Locale.current.identifier
        mode = AgentMode(rawValue: d.string(forKey: "agentMode") ?? "") ?? .act
        let speed = ActionSpeed(rawValue: d.string(forKey: "actionSpeed") ?? "") ?? .balanced
        actionSpeed = speed
        OverlayController.shared.glideSeconds = speed.glideSeconds
        customInstructions = d.string(forKey: "customInstructions") ?? ""
        memory = d.stringArray(forKey: "memory") ?? []
    }

    private static func storedModel(_ provider: LLMProvider, _ defaults: UserDefaults) -> String {
        if let saved = defaults.string(forKey: "model.\(provider.rawValue)") { return saved }
        // Before 2.1 the only model setting was Gemini's, under "model".
        if provider == .gemini, let old = defaults.string(forKey: "model") { return old }
        return provider.defaultModel
    }

    private static func storedBaseURL(_ provider: LLMProvider, _ defaults: UserDefaults) -> String {
        if let saved = defaults.string(forKey: "baseURL.\(provider.rawValue)") { return saved }
        // Before 2.2 the only base URL setting was the OpenAI-compatible one, under "baseURL".
        if provider == .openaiCompatible, let old = defaults.string(forKey: "baseURL") { return old }
        return provider.defaultBaseURL
    }

    func start() {
        guard !started else { return }
        started = true
        escape.onSingle = { OverlayController.shared.clear() }
        escape.onDouble = { [weak self] in self?.stop() }
        escape.install()
        hasKey = Keychain.read(for: provider) != nil
        permissions.refresh()
        showSetup = !permissions.allRequiredGranted || !keyReady
        hotkeys.onTalk = { [weak self] pressed in
            guard let self else { return }
            if pressed { self.startListening() } else { Task { await self.stopListeningAndSend() } }
        }
        hotkeys.onStop = { [weak self] in self?.stop() }
        hotkeys.onToggleHandsFree = { [weak self] in self?.toggleHandsFree() }
        hotkeys.register()
        configureHandsFree()
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            // Capture `self` weakly in the Task itself: a @Sendable closure can't use the outer captured var.
            Task { @MainActor [weak self] in self?.lastOtherApp = app }
        }
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            lastOtherApp = front
        }
    }

    // MARK: Key

    func saveKey(_ key: String) -> Bool {
        let ok = Keychain.save(key, for: provider)
        hasKey = Keychain.read(for: provider) != nil
        return ok
    }

    func removeKey() {
        Keychain.delete(for: provider)
        hasKey = false
    }

    // MARK: Running

    func sendDraft() {
        let text = draft
        draft = ""
        send(text)
    }

    func send(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isRunning else { return }
        let key = Keychain.read(for: provider) ?? ""
        guard !provider.needsKey || !key.isEmpty else {
            messages.append(ChatMessage(kind: .error, text: "Add your \(provider.serviceName) API key in Settings (⌘,) first."))
            showSetup = true
            return
        }
        permissions.refresh()
        guard permissions.allRequiredGranted else {
            messages.append(ChatMessage(kind: .error, text: "Allow Accessibility and Screen Recording first. Then quit and reopen Kestrel."))
            showSetup = true
            return
        }
        messages.append(ChatMessage(kind: .user, text: text))
        let config = AgentConfig(maxTurns: maxSteps, settleMilliseconds: actionSpeed.settleMilliseconds,
                                 languageHint: languageName(speechLocale),
                                 installedApps: AppCatalog.names(), mode: mode,
                                 customInstructions: customInstructions, memory: memory)
        let planner = PlannerFactory.make(provider: provider, model: model, key: key, baseURL: baseURL)
        let agent = Agent(model: planner, desktop: desktop,
                          confirmer: AlertConfirmer(state: self), observer: UIObserver(state: self), config: config)
        self.agent = agent
        isRunning = true
        status = "Starting"
        stopReason = nil
        // In Guide mode the user is expected to use the Mac while Kestrel points, so only Act mode watches for takeover.
        if mode == .act { startTakeoverWatch() }
        enterRunMode()
        let history = conversation
        runTask = Task { [weak self] in
            let outcome = await agent.run(task: text, conversation: history)
            self?.finish(outcome, task: text)
        }
    }

    func stop() {
        guard isRunning else { return }
        status = "Stopping"
        agent?.stop()
        runTask?.cancel()
        speaker.stop()
    }

    // MARK: Memory

    func addMemory(_ fact: String) {
        let t = fact.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !memory.contains(t) else { return }
        memory.append(String(t.prefix(CommandParser.maxMemoryLength)))
        if memory.count > 50 { memory.removeFirst(memory.count - 50) }
    }

    func deleteMemory(at offsets: IndexSet) {
        memory.remove(atOffsets: offsets)
    }

    func deleteMemory(_ fact: String) {
        memory.removeAll { $0 == fact }
    }

    func resetMemory() {
        memory = []
    }

    // MARK: User takeover

    private func startTakeoverWatch() {
        takeover?.stop()
        let monitor = TakeoverMonitor { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.stopReason = "You took over."
                self.stop()
            }
        }
        if monitor.start() {
            takeover = monitor
        } else {
            takeover = nil
            messages.append(ChatMessage(kind: .notice, text: "Allow Input Monitoring for Kestrel to let me notice when you take over the mouse or keyboard. Esc twice still stops me."))
        }
    }

    private func stopTakeoverWatch() {
        takeover?.stop()
        takeover = nil
    }

    private func finish(_ outcome: AgentOutcome, task: String) {
        stopTakeoverWatch()
        isRunning = false
        agent = nil
        runTask = nil
        conversation.append("User: \(task)")
        switch outcome {
        case .done(let summary):
            if !summary.isEmpty, messages.last?.text != summary {
                messages.append(ChatMessage(kind: .assistant, text: summary))
            }
            conversation.append("Kestrel: \(summary.isEmpty ? "done" : summary)")
            status = "Done"
        case .asked(let question):
            messages.append(ChatMessage(kind: .assistant, text: question))
            if speakReplies || handsFree { speakAloud(question) }
            conversation.append("Kestrel asked: \(question)")
            status = "Waiting for your answer"
        case .stopped(let agentWhy):
            let why = stopReason ?? agentWhy
            messages.append(ChatMessage(kind: .notice, text: why))
            conversation.append("Kestrel: stopped (\(why))")
            status = "Stopped"
        case .failed(let why):
            messages.append(ChatMessage(kind: .error, text: why))
            conversation.append("Kestrel: failed (\(why))")
            status = "Error"
        case .outOfSteps(let n):
            messages.append(ChatMessage(kind: .notice, text: "I stopped after \(n) steps without finishing. Tell me how to continue, or raise the step limit in Settings."))
            conversation.append("Kestrel: ran out of steps")
            status = "Out of steps"
        }
        if conversation.count > 16 { conversation.removeFirst(conversation.count - 16) }
        exitRunMode()
        handsFreeDidFinish(outcome)
    }

    func handle(_ event: AgentEvent) {
        switch event {
        case .status(let s):
            status = s
            hud.status = s
        case .action(let a):
            messages.append(ChatMessage(kind: .action, text: a))
            hud.status = a
        case .say(let t):
            messages.append(ChatMessage(kind: .assistant, text: t))
            if speakReplies || handsFree { speakAloud(t) }
        case .notice(let n):
            messages.append(ChatMessage(kind: .notice, text: n))
        case .remember(let fact):
            addMemory(fact)
            messages.append(ChatMessage(kind: .notice, text: "Remembered: \(fact)"))
        }
    }

    /// The chat window steps aside so clicks and keys reach the app the user was using.
    private func enterRunMode() {
        mainWindow?.orderOut(nil)
        if let app = lastOtherApp, !app.isTerminated { app.activate() }
        hud.modeLabel = mode == .guide ? "Guide" : "Act"
        hud.show(state: self)
        let mouse = NSEvent.mouseLocation  // bottom-left origin
        let primaryHeight = NSScreen.screens.first.map { Double($0.frame.height) } ?? 0
        OverlayController.shared.beginRun(cursor: CGPoint(x: mouse.x, y: primaryHeight - Double(mouse.y)))
    }

    private func exitRunMode() {
        OverlayController.shared.endRun()
        hud.hide()
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    // MARK: Confirmation

    func askPermission(action: String, reason: String) async -> Bool {
        let previous = NSWorkspace.shared.frontmostApplication
        hud.status = "Waiting for your OK"
        // The user's clicks in this dialog are answers, not a takeover.
        takeover?.suspended = true
        defer { takeover?.suspended = false }
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Allow this step?"
        alert.informativeText = "\(action)\n\n\(reason)"
        // "Don't allow" is first, so Return or Esc never approves by accident.
        alert.addButton(withTitle: "Don't allow")
        alert.addButton(withTitle: "Allow once")
        let ok = alert.runModal() == .alertSecondButtonReturn
        if let previous, previous.processIdentifier != ProcessInfo.processInfo.processIdentifier, !previous.isTerminated {
            previous.activate()
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        messages.append(ChatMessage(kind: .notice, text: ok ? "You allowed: \(action)" : "You declined: \(action)"))
        return ok
    }

    // MARK: Voice

    func startListening() {
        guard !isRunning else { return }
        listener.suspend()   // push-to-talk and hands-free never share the mic
        if let err = speech.start(localeID: speechLocale) {
            messages.append(ChatMessage(kind: .error, text: err))
            showSetup = true
            resumeHandsFreeIfIdle()
        } else {
            status = "Listening… release ⌃⌥Space to send"
        }
    }

    func stopListeningAndSend() async {
        guard speech.isListening else { return }
        let text = await speech.stop()
        status = "Ready"
        resumeHandsFreeIfIdle()
        if text.isEmpty {
            messages.append(ChatMessage(kind: .notice, text: "I didn't catch anything."))
        } else {
            send(text)
        }
    }

    func toggleListening() {
        if speech.isListening {
            Task { await stopListeningAndSend() }
        } else {
            startListening()
        }
    }

    // MARK: Hands-free

    @Published private(set) var handsFree: Bool = UserDefaults.standard.bool(forKey: "handsFree") {
        didSet { UserDefaults.standard.set(handsFree, forKey: "handsFree") }
    }
    @Published var wakeWordRequired: Bool = UserDefaults.standard.bool(forKey: "wakeWordRequired") {
        didSet { UserDefaults.standard.set(wakeWordRequired, forKey: "wakeWordRequired") }
    }
    @Published var wakeWord: String = UserDefaults.standard.string(forKey: "wakeWord") ?? "Kestrel" {
        didSet { UserDefaults.standard.set(wakeWord, forKey: "wakeWord") }
    }
    private var queuedUtterances: [String] = []

    /// Wires the listener and restores the saved on/off state at launch.
    private func configureHandsFree() {
        listener.onSpeechStarted = { NSSound(named: "Pop")?.play() }
        listener.onUtterance = { [weak self] text in self?.handleUtterance(text) }
        speaker.onFinished = { [weak self] in self?.resumeHandsFreeIfIdle() }
        if handsFree, let err = listener.enable(localeID: speechLocale) {
            handsFree = false
            messages.append(ChatMessage(kind: .error, text: "Hands-free voice is off: \(err)"))
        } else if handsFree {
            status = "Hands-free: listening"
        }
    }

    func toggleHandsFree() { setHandsFree(!handsFree) }

    func setHandsFree(_ on: Bool) {
        guard on != handsFree else { return }
        if on {
            if let err = listener.enable(localeID: speechLocale) {
                messages.append(ChatMessage(kind: .error, text: err))
                showSetup = true
                return
            }
            handsFree = true
            status = "Hands-free: listening"
            NSSound(named: "Pop")?.play()
        } else {
            listener.disable()
            handsFree = false
            queuedUtterances = []
            if !isRunning { status = "Ready" }
            NSSound(named: "Bottle")?.play()
        }
    }

    private func resumeHandsFreeIfIdle() {
        guard handsFree, !speech.isListening, !speaker.isSpeaking else { return }
        listener.resume()
    }

    /// Speaks text; in hands-free mode the mic pauses meanwhile so Kestrel never hears itself.
    private func speakAloud(_ text: String) {
        if handsFree { listener.suspend() }
        speaker.speak(text, localeID: speechLocale, voiceIdentifier: voiceIdentifier, rate: speechRate)
    }

    func previewVoice() {
        // Not while something is being said: a cancelled utterance would unpause the mic too early.
        guard !speaker.isSpeaking else { return }
        speakAloud("Hi, I'm Kestrel.")
    }

    private func handleUtterance(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if wakeWordRequired {
            guard let rest = VoiceCommandWords.stripWakeWord(text, wakeWord: wakeWord) else {
                // Stopping never needs the wake word.
                if isRunning, VoiceCommandWords.isStop(text) { stop() }
                return
            }
            text = rest
            if text.isEmpty { status = "Yes? Say a command after “\(wakeWord)”"; return }
        }
        NSSound(named: "Bottle")?.play()
        if VoiceCommandWords.isStop(text) {
            if isRunning { stop() } else { speaker.stop() }
            return
        }
        if isRunning {
            messages.append(ChatMessage(kind: .notice, text: "Heard while working: \(text)"))
            queuedUtterances.append(text)
        } else {
            send(text)
        }
    }

    /// After a task: drop queued speech if it was stopped, otherwise send it as the next task.
    private func handsFreeDidFinish(_ outcome: AgentOutcome) {
        if case .stopped = outcome { queuedUtterances = [] }
        guard !queuedUtterances.isEmpty else { return }
        let next = queuedUtterances.joined(separator: ". ")
        queuedUtterances = []
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            self?.send(next)
        }
    }

    private func languageName(_ localeID: String) -> String? {
        let code = Locale(identifier: localeID).language.languageCode?.identifier ?? ""
        guard !code.isEmpty, code != "en" else { return nil }
        return Locale(identifier: "en").localizedString(forLanguageCode: code)
    }
}

struct UIObserver: AgentObserver {
    let state: AppState
    func agent(_ event: AgentEvent) async {
        await state.handle(event)
    }
}

struct AlertConfirmer: Confirmer {
    let state: AppState
    func confirm(action: String, reason: String) async -> Bool {
        await state.askPermission(action: action, reason: reason)
    }
}

/// A small always-on-top panel with the current step and a Stop button while the agent works.
@MainActor
final class HUDController: ObservableObject {
    @Published var status = ""
    @Published var modeLabel = ""
    private var panel: NSPanel?

    final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    func show(state: AppState) {
        if panel == nil {
            let p = Panel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 64),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isFloatingPanel = true
            p.level = .statusBar
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.contentView = NSHostingView(rootView: HUDView(hud: self, listener: state.listener, onStop: { [weak state] in state?.stop() }))
            panel = p
        }
        if let screen = NSScreen.main, let p = panel {
            let vf = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: vf.maxX - p.frame.width - 16, y: vf.minY + 16))
        }
        panel?.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
        status = ""
    }
}
