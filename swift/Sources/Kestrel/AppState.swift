import AppKit
import AVFoundation
import Foundation
import KestrelCore
import SwiftUI

struct ChatMessage: Identifiable, Equatable, Codable {
    enum Kind: String, Codable { case user, assistant, action, notice, error, run }
    var id = UUID()
    let kind: Kind
    /// For `.run`: how the task ended ("" while it runs).
    var text: String
    /// For `.run`: the task's steps.
    var steps: [RunStep] = []

    init(kind: Kind, text: String, steps: [RunStep] = []) {
        self.kind = kind
        self.text = text
        self.steps = steps
    }
}

/// App-wide state: chat log, settings, the running agent, voice and the stop controls.
@MainActor
final class AppState: ObservableObject {
    @Published var messages: [ChatMessage] = [] { didSet { syncCurrentChat() } }
    /// Saved chats for the sidebar, newest first.
    @Published private(set) var chats: [ChatSession] = []
    @Published private(set) var currentChatID: UUID?
    /// The run card of the task in progress.
    @Published private(set) var liveRunID: UUID?
    /// The assistant bubble filling in while a reply streams; the finished reply replaces its text.
    private var typingID: UUID?
    @Published private(set) var isPaused = false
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
    /// When a model's free limit runs out, move on to the next provider with a saved key.
    @Published var autoSwitch: Bool = UserDefaults.standard.object(forKey: "autoSwitch") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoSwitch, forKey: "autoSwitch") }
    }
    /// The order auto-switch tries the other providers in.
    @Published var fallbackOrder: [LLMProvider] =
        LLMProvider.fallbackOrder(fromRaw: UserDefaults.standard.stringArray(forKey: "fallbackOrder")) {
        didSet { UserDefaults.standard.set(fallbackOrder.map(\.rawValue), forKey: "fallbackOrder") }
    }
    /// Let auto-switch fall back to the local OpenAI-compatible server (Ollama, LM Studio). Off by default.
    @Published var useLocalFallback: Bool = UserDefaults.standard.bool(forKey: "useLocalFallback") {
        didSet { UserDefaults.standard.set(useLocalFallback, forKey: "useLocalFallback") }
    }
    /// The provider and model answering the current (or last) task, e.g. "Groq · llama-4-scout". "" before the first task.
    @Published private(set) var activeProviderLabel = ""
    /// Pick a faster model for questions and single actions, the main model for multi-step tasks.
    @Published var routeByTask: Bool = UserDefaults.standard.object(forKey: "routeByTask") as? Bool ?? true {
        didSet { UserDefaults.standard.set(routeByTask, forKey: "routeByTask") }
    }
    /// The preferred model for each kind of task; used only when its provider has a saved key.
    @Published var taskRoutes: [TaskKind: TaskRoute] = AppState.loadRoutes() {
        didSet {
            for kind in TaskKind.allCases {
                let r = taskRoutes[kind] ?? TaskRoute.defaultRoute(for: kind)
                UserDefaults.standard.set(r.provider?.rawValue ?? "", forKey: "route.\(kind.rawValue).provider")
                UserDefaults.standard.set(r.model, forKey: "route.\(kind.rawValue).model")
            }
        }
    }
    /// Bumped when a key is saved or removed, so views listing every provider's key refresh.
    @Published private(set) var keysVersion = 0
    /// "" picks the best installed voice.
    @Published var voiceIdentifier: String { didSet { defaults.set(voiceIdentifier, forKey: "voiceIdentifier") } }
    @Published var speechRate: Float { didSet { defaults.set(speechRate, forKey: "speechRate") } }
    @Published var maxSteps: Int { didSet { defaults.set(maxSteps, forKey: "maxSteps") } }
    /// Pause the task when the user moves the mouse or types. Off: Kestrel keeps going.
    @Published var pauseOnTakeover: Bool = UserDefaults.standard.bool(forKey: "pauseOnTakeover") {
        didSet { UserDefaults.standard.set(pauseOnTakeover, forKey: "pauseOnTakeover") }
    }
    @Published var speakReplies: Bool { didSet { defaults.set(speakReplies, forKey: "speakReplies") } }
    /// When the agent may capture the screen (Settings › Agent). Default: only when needed.
    @Published var screenshotPolicy: LookMode =
        LookMode(rawValue: UserDefaults.standard.string(forKey: "screenshotPolicy") ?? "") ?? .whenNeeded {
        didSet { UserDefaults.standard.set(screenshotPolicy.rawValue, forKey: "screenshotPolicy") }
    }
    @Published var showListeningBar: Bool = UserDefaults.standard.object(forKey: "showListeningBar") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showListeningBar, forKey: "showListeningBar") }
    }
    /// ⌥Space opens the command bar (CommandBar.swift).
    @Published var commandBarEnabled: Bool = UserDefaults.standard.object(forKey: "commandBarEnabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(commandBarEnabled, forKey: "commandBarEnabled")
            if started { hotkeys.setOptional(Hotkeys.commandBarID, enabled: commandBarEnabled) }
        }
    }
    /// ⌃⌥T opens text actions on the selected text (TextActions.swift).
    @Published var textActionsEnabled: Bool = UserDefaults.standard.object(forKey: "textActionsEnabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(textActionsEnabled, forKey: "textActionsEnabled")
            if started { hotkeys.setOptional(Hotkeys.textActionsID, enabled: textActionsEnabled) }
        }
    }
    /// Keep the floating command bar docked at the bottom of the screen (hidden while a task runs).
    @Published var showFloatingBar: Bool = UserDefaults.standard.object(forKey: "showFloatingBar") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showFloatingBar, forKey: "showFloatingBar") }
    }
    let commandBar = CommandBarController()
    let textActions = TextActionsController()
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
    /// Saved tasks (Routines.swift). Saved to routines.json on every change.
    @Published var routines: [Routine] = RoutineStore.load() { didSet { RoutineStore.save(routines) } }
    /// The routine open in the editor sheet; nil when closed.
    @Published var editingRoutine: Routine?
    let routineScheduler = RoutineScheduler()

    let permissions = Permissions()
    let speech = SpeechInput()
    let listener = HandsFreeListener()
    weak var mainWindow: NSWindow?

    private let defaults = UserDefaults.standard
    private let speaker = Speaker()
    private let hotkeys = Hotkeys()
    private let hud = HUDController()
    private let listeningBar = ListeningBarController()
    private let desktop = MacDesktop()
    private let escape = EscapeMonitor()
    private var takeover: TakeoverMonitor?
    /// Set when the user (not the model) ended the run, so the chat says why.
    private var stopReason: String?
    private var agent: Agent?
    private var runTask: Task<Void, Never>?
    private var conversation: [String] = [] { didSet { syncCurrentChat() } }
    private var switchingChat = false
    private var saveTask: Task<Void, Never>?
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
        restoreChats()
    }

    static func storedModel(_ provider: LLMProvider, _ defaults: UserDefaults) -> String {
        if let saved = defaults.string(forKey: "model.\(provider.rawValue)") {
            // A model the service switched off fails every request and forces a slow fallback.
            let current = LLMProvider.replacingRetired(saved)
            if current != saved { defaults.set(current, forKey: "model.\(provider.rawValue)") }
            return current
        }
        // Before 2.1 the only model setting was Gemini's, under "model".
        if provider == .gemini, let old = defaults.string(forKey: "model") { return old }
        return provider.defaultModel
    }

    static func storedBaseURL(_ provider: LLMProvider, _ defaults: UserDefaults) -> String {
        if let saved = defaults.string(forKey: "baseURL.\(provider.rawValue)") { return saved }
        // Before 2.2 the only base URL setting was the OpenAI-compatible one, under "baseURL".
        if provider == .openaiCompatible, let old = defaults.string(forKey: "baseURL") { return old }
        return provider.defaultBaseURL
    }

    func start() {
        guard !started else { return }
        started = true
        routineScheduler.start(self)
        escape.onSingle = { OverlayController.shared.clear() }
        escape.onDouble = { [weak self] in self?.stop() }
        escape.install()
        listeningBar.attach(speech: speech, listener: listener, enabled: $showListeningBar.eraseToAnyPublisher())
        hasKey = Keychain.read(for: provider) != nil
        permissions.refresh()
        showSetup = !permissions.allRequiredGranted || !keyReady
        hotkeys.onTalk = { [weak self] pressed in
            guard let self else { return }
            if pressed { self.startListening() } else { Task { await self.stopListeningAndSend() } }
        }
        hotkeys.onStop = { [weak self] in self?.stop() }
        hotkeys.onToggleHandsFree = { [weak self] in self?.toggleHandsFree() }
        hotkeys.onCommandBar = { [weak self] in
            guard let self, self.commandBarEnabled else { return }
            self.commandBar.toggle()
        }
        hotkeys.onTextActions = { [weak self] in
            guard let self, self.textActionsEnabled else { return }
            self.textActions.show(state: self)
        }
        hotkeys.register()
        hotkeys.setOptional(Hotkeys.commandBarID, enabled: commandBarEnabled)
        hotkeys.setOptional(Hotkeys.textActionsID, enabled: textActionsEnabled)
        commandBar.attach(state: self)
        configureHandsFree()
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            // Capture `self` weakly in the Task itself: a @Sendable closure can't use the outer captured var.
            Task { @MainActor [weak self] in self?.lastOtherApp = app }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushSave() }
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
        keysVersion += 1
        return ok
    }

    func removeKey() {
        Keychain.delete(for: provider)
        hasKey = false
        keysVersion += 1
    }

    // MARK: Running

    nonisolated private static func loadRoutes() -> [TaskKind: TaskRoute] {
        let d = UserDefaults.standard
        var out: [TaskKind: TaskRoute] = [:]
        for kind in TaskKind.allCases {
            if let raw = d.string(forKey: "route.\(kind.rawValue).provider") {
                // Models a service retired (gemini-2.5-flash-lite, NVIDIA's Llama 4) move to their replacement.
                let model = LLMProvider.replacingRetired(d.string(forKey: "route.\(kind.rawValue).model") ?? "")
                out[kind] = TaskRoute(provider: LLMProvider(rawValue: raw), model: model)
            } else {
                out[kind] = TaskRoute.defaultRoute(for: kind)
            }
        }
        return out
    }

    /// The provider, model and key preferred for this kind of task, or nil to use the main model.
    private func routedModel(for kind: TaskKind) -> (provider: LLMProvider, model: String, key: String)? {
        guard routeByTask else { return nil }
        var candidates = [taskRoutes[kind] ?? TaskRoute.defaultRoute(for: kind)]
        // Without a Groq key, questions go to Gemini's light model.
        if kind == .chat { candidates.append(TaskRoute(provider: .gemini, model: PlannerFactory.geminiBackupModel)) }
        for route in candidates {
            guard let p = route.provider else { return nil }
            let k = Keychain.read(for: p) ?? ""
            let ready = p == .openaiCompatible ? useLocalFallback : !k.isEmpty
            guard ready else { continue }
            let m = route.model.trimmingCharacters(in: .whitespaces)
            return (p, m.isEmpty ? Self.storedModel(p, defaults) : m, k)
        }
        return nil
    }

    /// The chosen model, wrapped in an auto-switch chain when that is on and another provider is ready.
    private func makePlanner(key: String, task: String) -> any PlannerModel {
        let d = defaults
        let mainLabel = PlannerFactory.label(provider: provider, model: model)
        // Task routing: a lighter model for questions and single actions; the main model stays next in line.
        var first = (provider: provider, model: model, key: key, baseURL: baseURL)
        let kind = TaskRouter.classify(task)
        if let r = routedModel(for: kind) {
            first = (r.provider, r.model, r.key, r.provider == provider ? baseURL : Self.storedBaseURL(r.provider, d))
        }
        let firstLabel = PlannerFactory.label(provider: first.provider, model: first.model)
        activeProviderLabel = firstLabel
        if firstLabel != mainLabel {
            messages.append(ChatMessage(kind: .notice, text: "Using \(firstLabel) for \(kind.purpose)."))
        }
        guard autoSwitch else {
            return PlannerFactory.make(provider: first.provider, model: first.model, key: first.key, baseURL: first.baseURL)
        }
        let entries = PlannerFactory.makeChain(
            primary: first.provider, primaryModel: first.model, primaryKey: first.key, primaryBaseURL: first.baseURL,
            order: [provider] + fallbackOrder, includeLocal: useLocalFallback || provider == .openaiCompatible,
            key: { Keychain.read(for: $0) },
            model: { Self.storedModel($0, d) },
            baseURL: { Self.storedBaseURL($0, d) })
        guard entries.count > 1 else {
            return PlannerFactory.make(provider: first.provider, model: first.model, key: first.key, baseURL: first.baseURL)
        }
        return FallbackPlanner(entries: entries, onSwitch: { [weak self] from, to, reason in
            Task { @MainActor in
                guard let self else { return }
                self.activeProviderLabel = to
                self.messages.append(ChatMessage(kind: .notice, text: "\(from): \(reason) — switched to \(to)."))
                self.status = "Switched to \(to)"
            }
        }, shouldSkip: { UsageStore.isCoolingDown($0) })
    }

    /// A text-only planner for one-shot jobs (text actions): the questions route first, then the main model
    /// and the auto-switch chain. Adds nothing to the chat. Nil when no model is ready.
    func makeTextPlanner() -> (any PlannerModel)? {
        let d = defaults
        var first = (provider: provider, model: model, key: Keychain.read(for: provider) ?? "", baseURL: baseURL)
        if let r = routedModel(for: .chat) {
            first = (r.provider, r.model, r.key, r.provider == provider ? baseURL : Self.storedBaseURL(r.provider, d))
        }
        guard !first.provider.needsKey || !first.key.isEmpty else { return nil }
        let single = PlannerFactory.make(provider: first.provider, model: first.model, key: first.key, baseURL: first.baseURL)
        guard autoSwitch else { return single }
        let entries = PlannerFactory.makeChain(
            primary: first.provider, primaryModel: first.model, primaryKey: first.key, primaryBaseURL: first.baseURL,
            order: [provider] + fallbackOrder, includeLocal: useLocalFallback || provider == .openaiCompatible,
            key: { Keychain.read(for: $0) },
            model: { Self.storedModel($0, d) },
            baseURL: { Self.storedBaseURL($0, d) })
        return entries.count > 1 ? FallbackPlanner(entries: entries) : single
    }

    func sendDraft() {
        let text = draft
        draft = ""
        send(text)
    }

    func send(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isRunning else { return }
        waitingForAnswer = false
        let key = Keychain.read(for: provider) ?? ""
        guard !provider.needsKey || !key.isEmpty else {
            messages.append(ChatMessage(kind: .error, text: "Add your \(provider.serviceName) API key in Settings (⌘,) first."))
            showSetup = true
            return
        }
        permissions.refresh()
        guard permissions.allRequiredGranted else {
            messages.append(ChatMessage(kind: .error, text: "Allow Accessibility first. Then quit and reopen Kestrel."))
            showSetup = true
            return
        }
        messages.append(ChatMessage(kind: .user, text: text))
        let run = ChatMessage(kind: .run, text: "")
        messages.append(run)
        liveRunID = run.id
        hud.steps = []
        isPaused = false
        hud.paused = false
        let config = AgentConfig(maxTurns: maxSteps, settleMilliseconds: actionSpeed.settleMilliseconds,
                                 languageHint: languageName(speechLocale),
                                 installedApps: AppCatalog.names(), mode: mode,
                                 customInstructions: customInstructions, memory: memory,
                                 lookMode: screenshotPolicy)
        let planner = makePlanner(key: key, task: text)
        let agent = Agent(model: planner, desktop: desktop,
                          confirmer: AlertConfirmer(state: self), observer: UIObserver(state: self), config: config)
        self.agent = agent
        isRunning = true
        status = "Starting"
        stopReason = nil
        // In Guide mode the user is expected to use the Mac while Kestrel points, so only Act mode watches for takeover.
        // Off by default: Kestrel keeps working while the user uses the Mac. Opt in under Settings › Agent.
        if mode == .act && pauseOnTakeover { startTakeoverWatch() }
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
        isPaused = false
        hud.paused = false
        agent?.stop()
        runTask?.cancel()
        speaker.stop()
    }

    // MARK: Pause

    /// Holds the task before its next action. After Resume, Kestrel looks at the screen again first.
    func pause(reason: String = "Paused. Use the Mac freely, then press Resume.") {
        guard isRunning, !isPaused, let agent else { return }
        agent.pause()
        isPaused = true
        hud.paused = true
        hud.pauseReason = reason
        status = "Paused"
        // While paused the user's mouse and keys are theirs.
        takeover?.suspended = true
    }

    func resume() {
        guard isRunning, isPaused, let agent else { return }
        isPaused = false
        hud.paused = false
        status = "Resuming"
        agent.resume()
        // A moment to move the hand away from Resume before takeover watching starts again.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, self.isRunning, !self.isPaused else { return }
            self.takeover?.rearm()
            self.takeover?.suspended = false
        }
    }

    func togglePause() { isPaused ? resume() : pause() }

    // MARK: Chats

    private func restoreChats() {
        chats = ChatStore.loadAll()
        if let latest = chats.first {
            switchTo(latest)
        } else {
            let fresh = ChatSession()
            chats = [fresh]
            switchTo(fresh)
        }
    }

    /// Starts a new chat, unless the current one is still empty.
    func newChat() {
        guard !isRunning else { return }
        if let current = chats.first(where: { $0.id == currentChatID }), current.messages.isEmpty { return }
        flushSave()
        let fresh = ChatSession()
        chats.insert(fresh, at: 0)
        switchTo(fresh)
    }

    func selectChat(_ id: UUID) {
        guard !isRunning, id != currentChatID, let chat = chats.first(where: { $0.id == id }) else { return }
        flushSave()
        // Drop the empty chat being left.
        chats.removeAll { $0.id == currentChatID && $0.messages.isEmpty }
        switchTo(chat)
    }

    func renameChat(_ id: UUID, to title: String) {
        guard let i = chats.firstIndex(where: { $0.id == id }) else { return }
        chats[i].title = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        ChatStore.save(chats[i])
    }

    func deleteChat(_ id: UUID) {
        guard !(isRunning && id == currentChatID) else { return }
        if id == currentChatID { saveTask?.cancel() }
        chats.removeAll { $0.id == id }
        ChatStore.delete(id)
        guard id == currentChatID else { return }
        if let next = chats.first {
            switchTo(next)
        } else {
            let fresh = ChatSession()
            chats = [fresh]
            switchTo(fresh)
        }
    }

    func deleteAllChats() {
        guard !isRunning else { return }
        saveTask?.cancel()
        ChatStore.deleteAll()
        let fresh = ChatSession()
        chats = [fresh]
        switchTo(fresh)
    }

    private func switchTo(_ chat: ChatSession) {
        switchingChat = true
        currentChatID = chat.id
        messages = chat.messages
        conversation = chat.context
        switchingChat = false
        draft = ""
        if !isRunning { status = "Ready" }
    }

    /// Copies the open chat into the sidebar list and saves it shortly after.
    private func syncCurrentChat() {
        guard !switchingChat, let id = currentChatID, let i = chats.firstIndex(where: { $0.id == id }) else { return }
        chats[i].messages = messages
        chats[i].context = conversation
        chats[i].updated = Date()
        if chats[i].title.isEmpty, let first = messages.first(where: { $0.kind == .user }) {
            chats[i].title = String(first.text.prefix(60))
        }
        if i != 0 { chats.insert(chats.remove(at: i), at: 0) }
        let chat = chats[0]
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            ChatStore.save(chat)
        }
    }

    private func flushSave() {
        saveTask?.cancel()
        if let chat = chats.first(where: { $0.id == currentChatID }) { ChatStore.save(chat) }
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
                self.pause(reason: "You took over, so I paused. Press Resume when you're ready, or Stop.")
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
        isPaused = false
        hud.paused = false
        if let id = liveRunID, let i = messages.firstIndex(where: { $0.id == id }) {
            if messages[i].steps.isEmpty {
                messages.remove(at: i)
            } else {
                messages[i].text = Self.outcomeLabel(outcome)
            }
        }
        liveRunID = nil
        agent = nil
        runTask = nil
        conversation.append("User: \(task)")
        switch outcome {
        case .done(let summary):
            let isRepeat = typingID == nil && messages.last?.text == summary
            if !isRepeat { settleReply(summary) } else { typingID = nil }
            conversation.append("Kestrel: \(summary.isEmpty ? "done" : summary)")
            if voiceConversation, !summary.isEmpty, !isRepeat { speakAloud(summary) }
            status = "Done"
        case .asked(let question):
            if typingID != nil { settleReply(question) } else { messages.append(ChatMessage(kind: .assistant, text: question)) }
            if speakReplies || handsFree { speakAloud(question) }
            conversation.append("Kestrel asked: \(question)")
            status = "Waiting for your answer"
            waitingForAnswer = true
        case .stopped(let agentWhy):
            dropTyping()
            let why = stopReason ?? agentWhy
            messages.append(ChatMessage(kind: .notice, text: why))
            conversation.append("Kestrel: stopped (\(why))")
            status = "Stopped"
        case .failed(let why):
            dropTyping()
            messages.append(ChatMessage(kind: .error, text: why))
            conversation.append("Kestrel: failed (\(why))")
            status = "Error"
        case .outOfSteps(let n):
            dropTyping()
            messages.append(ChatMessage(kind: .notice, text: "I stopped after \(n) steps without finishing. Tell me how to continue, or raise the step limit in Settings."))
            conversation.append("Kestrel: ran out of steps")
            status = "Out of steps"
        }
        if conversation.count > 16 { conversation.removeFirst(conversation.count - 16) }
        exitRunMode()
        handsFreeDidFinish(outcome)
    }

    /// Puts a finished reply in the streaming bubble if there is one, else in a new bubble.
    /// Returns false if the same text is already the last message.
    @discardableResult
    private func settleReply(_ text: String) -> Bool {
        defer { typingID = nil }
        if let id = typingID, let i = messages.firstIndex(where: { $0.id == id }) {
            if text.isEmpty { messages.remove(at: i) } else { messages[i].text = text }
            return true
        }
        guard !text.isEmpty, messages.last?.text != text else { return false }
        messages.append(ChatMessage(kind: .assistant, text: text))
        return true
    }

    /// Drops a half-streamed bubble (the run stopped or failed mid-line).
    private func dropTyping() {
        if let id = typingID, let i = messages.firstIndex(where: { $0.id == id }) { messages.remove(at: i) }
        typingID = nil
    }

    private static func outcomeLabel(_ outcome: AgentOutcome) -> String {
        switch outcome {
        case .done: return "Done"
        case .asked: return "Waiting for you"
        case .stopped: return "Stopped"
        case .failed: return "Failed"
        case .outOfSteps: return "Out of steps"
        }
    }

    func handle(_ event: AgentEvent) {
        switch event {
        case .status(let s):
            if !isPaused { status = s }
            hud.status = s
        case .step(let n, let jpeg):
            let step = RunStep(number: n, thumbnail: Thumbnail.make(jpeg))
            hud.steps.append(step)
            if hud.steps.count > 40 { hud.steps.removeFirst(hud.steps.count - 40) }
            if let id = liveRunID, let i = messages.firstIndex(where: { $0.id == id }) {
                messages[i].steps.append(step)
            }
        case .action(let a):
            hud.status = a
            if !hud.steps.isEmpty { hud.steps[hud.steps.count - 1].actions.append(a) }
            if let id = liveRunID, let i = messages.firstIndex(where: { $0.id == id }), !messages[i].steps.isEmpty {
                messages[i].steps[messages[i].steps.count - 1].actions.append(a)
            } else {
                messages.append(ChatMessage(kind: .action, text: a))
            }
        case .say(let t):
            if typingID != nil { settleReply(t) } else { messages.append(ChatMessage(kind: .assistant, text: t)) }
            if speakReplies || handsFree { speakAloud(t) }
        case .typing(let t):
            hud.status = t
            if let id = typingID, let i = messages.firstIndex(where: { $0.id == id }) {
                messages[i].text = t
            } else {
                let m = ChatMessage(kind: .assistant, text: t)
                typingID = m.id
                messages.append(m)
            }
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
        guard !isRunning, !speech.isStopping else { return }
        announceListeningAfterSpeech = false
        speaker.stop()       // the mic must not record Kestrel's own voice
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
        let held = speech.heldSeconds
        status = "Hearing the last words…"
        let text = await speech.stop()
        status = "Ready"
        if text.isEmpty {
            resumeHandsFreeIfIdle()
            let hint = held < 0.6 ? " Keep the mic on while you talk."
                : (speech.lastError.map { " (\($0))" } ?? "")
            messages.append(ChatMessage(kind: .notice, text: "I didn't catch anything.\(hint)"))
        } else if isCloseCommand(text) {
            endVoiceConversation()
        } else {
            resumeHandsFreeIfIdle()
            send(text)
            // Only when the task really started (send stops early without a key or permission).
            if isRunning { startVoiceConversationIfWanted() }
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
        // A conversation started by the mic is not saved: Kestrel never wakes up listening by itself.
        didSet { if !voiceConversation { UserDefaults.standard.set(handsFree, forKey: "handsFree") } }
    }
    /// After a spoken command, keep the mic on for the next one until "close" (Settings > Voice).
    @Published var keepListening: Bool = UserDefaults.standard.object(forKey: "keepListening") as? Bool ?? true {
        didSet { UserDefaults.standard.set(keepListening, forKey: "keepListening") }
    }
    /// True while a mic-started conversation is running (hands-free on, wake word not needed).
    @Published private(set) var voiceConversation = false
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
        speaker.onFinished = { [weak self] in
            guard let self else { return }
            if self.announceListeningAfterSpeech {
                self.announceListeningAfterSpeech = false
                self.announceListening()
            } else {
                self.resumeHandsFreeIfIdle()
            }
        }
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
            voiceConversation = false
            queuedUtterances = []
            if !isRunning { status = "Ready" }
            NSSound(named: "Bottle")?.play()
        }
    }

    /// Turns the mic on after a spoken command so the next one needs no click.
    private func startVoiceConversationIfWanted() {
        guard keepListening, !handsFree else { return }
        if let err = listener.enable(localeID: speechLocale) {
            messages.append(ChatMessage(kind: .error, text: "I can't keep listening: \(err)"))
            return
        }
        voiceConversation = true
        handsFree = true
        if speaker.isSpeaking { listener.suspend() }   // resumes when the speech ends
    }

    private var announceListeningAfterSpeech = false
    /// The last task ended with a question: the next utterance is probably the answer.
    private var waitingForAnswer = false

    /// Ready for the next command: a soft tick first, then the mic opens, so it doesn't hear the tick.
    private func announceListening() {
        guard handsFree, !isRunning else { resumeHandsFreeIfIdle(); return }
        status = "Listening for your next command. Say “close” to stop."
        NSSound(named: "Tink")?.play()
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            self?.resumeHandsFreeIfIdle()
        }
    }

    /// "close", "goodbye", "that's all": stop listening. A running task carries on.
    func endVoiceConversation() {
        speaker.stop()
        queuedUtterances = []
        if handsFree {
            let wasConversation = voiceConversation
            listener.disable()
            handsFree = false
            voiceConversation = false
            // Persistent hands-free was switched off by voice: remember that.
            if !wasConversation { UserDefaults.standard.set(false, forKey: "handsFree") }
        }
        NSSound(named: "Bottle")?.play()
        messages.append(ChatMessage(kind: .notice, text: "Voice closed. Click the mic or hold ⌃⌥Space to talk again."))
        if !isRunning { status = "Ready" }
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

    /// "close", "goodbye"… While Kestrel waits for an answer only the unmistakable ones count,
    /// so an answer like "I'm done" is sent, not taken as goodbye.
    private func isCloseCommand(_ text: String) -> Bool {
        waitingForAnswer ? VoiceCommandWords.isExplicitClose(text) : VoiceCommandWords.isClose(text)
    }

    private func handleUtterance(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if wakeWordRequired && !voiceConversation {
            // With a wake word, "close" counts only after it: someone in the room saying "bye" isn't for Kestrel.
            guard let rest = VoiceCommandWords.stripWakeWord(text, wakeWord: wakeWord) else {
                // Stopping never needs the wake word.
                if isRunning, VoiceCommandWords.isStop(text) { stop() }
                return
            }
            text = rest
            if text.isEmpty { status = "Yes? Say a command after “\(wakeWord)”"; return }
        }
        if isCloseCommand(text) { endVoiceConversation(); return }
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
        if handsFree, queuedUtterances.isEmpty, case .done = outcome {
            if speaker.isSpeaking {
                announceListeningAfterSpeech = true   // done in speaker.onFinished
            } else {
                announceListening()
            }
        } else {
            resumeHandsFreeIfIdle()
        }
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

/// An always-on-top panel while the agent works: status, Pause/Resume, Stop, and (expanded) the live steps.
@MainActor
final class HUDController: ObservableObject {
    static let width: CGFloat = 380
    static let collapsedHeight: CGFloat = 64
    static let expandedHeight: CGFloat = 360

    @Published var status = ""
    @Published var modeLabel = ""
    @Published var steps: [RunStep] = []
    @Published var paused = false
    @Published var pauseReason = ""
    @Published var expanded: Bool = UserDefaults.standard.object(forKey: "hudExpanded") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(expanded, forKey: "hudExpanded")
            place()
        }
    }
    private var panel: NSPanel?

    final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    func show(state: AppState) {
        if panel == nil {
            let p = Panel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: Self.collapsedHeight),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isFloatingPanel = true
            p.level = .statusBar
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.contentView = NSHostingView(rootView: HUDView(hud: self, listener: state.listener,
                                                            onStop: { [weak state] in state?.stop() },
                                                            onPause: { [weak state] in state?.togglePause() }))
            panel = p
            HUDPassThrough.panel = p
        }
        place()
        panel?.orderFrontRegardless()
    }

    /// Bottom-right corner of the main screen, growing upwards when expanded.
    private func place() {
        guard let p = panel, let screen = NSScreen.main else { return }
        let vf = screen.visibleFrame
        let h = expanded ? Self.expandedHeight : Self.collapsedHeight
        p.setFrame(NSRect(x: vf.maxX - Self.width - 16, y: vf.minY + 16, width: Self.width, height: h), display: true)
    }

    func hide() {
        panel?.orderOut(nil)
        status = ""
    }
}
