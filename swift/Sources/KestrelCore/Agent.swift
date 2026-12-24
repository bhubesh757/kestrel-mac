import Foundation

// The harness loop, after freefall's brain/loop.py (MIT): per turn take a fresh snapshot,
// build the context, stream the model, and run each complete line through
// parse -> safety gate -> (user OK) -> executor while the model keeps writing.
// After the stream, let the screen settle and start the next turn.
//
// Accessibility first, "look only when needed": every step reads the frontmost app, window title,
// URL, selected text, visible windows, focused element and element list, but the screen is captured
// only when the model writes `look`, when the list is sparse right after an action, or after actions
// keep failing. Step 1 never captures, and questions never do, so macOS shows no screen-recording
// indicator right after the user sends a task.

/// The Mac side: screenshots, accessibility facts and input. Implemented by the app.
public protocol Desktop: AnyObject, Sendable {
    /// Read the screen. With `includeImage` false only accessibility facts are read: no screen capture
    /// happens (no recording indicator) and the snapshot's `jpeg` is empty.
    func snapshot(includeImage: Bool) async throws -> Snapshot
    /// What the action lands on, read just before it runs.
    func gateContext(for command: Command, in snapshot: Snapshot) async -> GateContext
    func perform(_ command: Command, in snapshot: Snapshot) async throws
}

extension Desktop {
    /// A full look: accessibility facts plus a screenshot.
    public func snapshot() async throws -> Snapshot {
        try await snapshot(includeImage: true)
    }
}

/// When the agent attaches a screenshot to a step.
public enum LookMode: String, Sendable, CaseIterable, Equatable {
    /// Never capture the screen: accessibility only, `look` is refused.
    case never
    /// Accessibility first: only on `look`, a sparse element list right after an action, or repeated failures.
    case whenNeeded
    /// Every step.
    case always

    /// Label for the Settings picker.
    public var title: String {
        switch self {
        case .never: return "Never (accessibility only)"
        case .whenNeeded: return "Only when needed"
        case .always: return "Every step"
        }
    }
}

/// Why a step carries a screenshot.
public enum LookReason: String, Sendable, Equatable {
    /// The model wrote `look`.
    case asked
    /// Actions failed twice in a row.
    case actionFailed
    /// The element list was sparse right after an action.
    case sparseElements
}

/// Model errors that must not be retried.
public enum ModelErrors {
    /// Only dropped connections and server-side (5xx) errors are worth one retry.
    /// A rejected key, a retired model or a bad request fails the same way again.
    public static func isRetryable(_ error: Error) -> Bool {
        if error is FallbackError { return false }
        if let e = error as? ProviderError {
            switch e {
            case .http(_, let code, _): return code >= 500 || code == 408
            default: return false
            }
        }
        if let e = error as? GeminiError {
            if case .http(let code, _) = e { return code >= 500 || code == 408 }
            return false
        }
        return true
    }

    static let quotaWords = ["http 429", "quota", "rate limit", "rate-limit", "ratelimit", "resource_exhausted",
                             "too many requests"]

    /// A friendly message when the error is a quota or rate-limit refusal (HTTP 429), else nil.
    /// Retrying such an error only spends more quota.
    public static func quotaMessage(_ error: Error) -> String? {
        var who = "The model"
        var code: Int?
        var msg = error.localizedDescription
        if let e = error as? ProviderError, case .http(let w, let c, let m) = e {
            who = w; code = c; msg = m
        } else if let e = error as? GeminiError, case .http(let c, let m) = e {
            who = "Gemini"; code = c; msg = m
        }
        let lower = error.localizedDescription.lowercased()
        guard code == 429 || quotaWords.contains(where: { lower.contains($0) }) else { return nil }
        return "\(who) quota or rate limit reached: \(Prompt.plain(msg, limit: 300))"
    }
}

public protocol PlannerModel: Sendable {
    func stream(system: String, turns: [ChatTurn]) -> AsyncThrowingStream<String, Error>
}

public protocol Confirmer: Sendable {
    /// Ask the user before a risky step. Returns true only on an explicit yes.
    func confirm(action: String, reason: String) async -> Bool
}

public enum AgentEvent: Sendable, Equatable {
    case status(String)
    case action(String)
    case say(String)
    /// The words of a reply line still arriving; replaced by `.say` or the run's outcome when it completes.
    case typing(String)
    case notice(String)
    /// The model asked to remember a lasting fact about the user.
    case remember(String)
    /// A new step began; `screenshot` is the JPEG the model is about to see (empty on accessibility-only steps).
    case step(Int, screenshot: Data)
}

public protocol AgentObserver: Sendable {
    func agent(_ event: AgentEvent) async
}

public enum AgentOutcome: Sendable, Equatable {
    case done(String)
    case asked(String)
    case stopped(String)
    case failed(String)
    case outOfSteps(Int)
}

/// How fast Kestrel acts: the cursor glide before a click and the pause after a step.
public enum ActionSpeed: String, Sendable, CaseIterable, Equatable {
    case deliberate, balanced, fast

    public var glideSeconds: Double {
        switch self {
        case .deliberate: return 0.9
        case .balanced: return 0.5
        case .fast: return 0.2
        }
    }

    public var settleMilliseconds: Int {
        switch self {
        case .deliberate: return 1200
        case .balanced: return 700
        case .fast: return 350
        }
    }
}

public struct AgentConfig: Sendable {
    public var maxTurns: Int
    public var maxActionsPerTurn: Int
    public var settleMilliseconds: Int
    public var historyTurns: Int
    public var languageHint: String?
    /// Pause before the one retry after a dropped model stream.
    public var retryDelayMilliseconds: Int
    /// Names of the apps installed on the Mac, listed in the system prompt so `open "Name"` works for any of them.
    public var installedApps: [String]
    public var mode: AgentMode
    /// The user's own standing instructions and remembered facts (user-owned data, see Prompt.userPreferences).
    public var customInstructions: String
    public var memory: [String]
    /// When a step carries a screenshot.
    public var lookMode: LookMode
    /// Fewer accessibility elements than this (web content, canvas apps) means the step needs a screenshot.
    public var sparseElementThreshold: Int

    public init(maxTurns: Int = 25, maxActionsPerTurn: Int = 8, settleMilliseconds: Int = 700,
                historyTurns: Int = 3, languageHint: String? = nil, retryDelayMilliseconds: Int = 1000,
                installedApps: [String] = [], mode: AgentMode = .act, customInstructions: String = "",
                memory: [String] = [], lookMode: LookMode = .whenNeeded, sparseElementThreshold: Int = 5) {
        self.lookMode = lookMode
        self.sparseElementThreshold = max(0, sparseElementThreshold)
        self.installedApps = installedApps
        self.mode = mode
        self.customInstructions = customInstructions
        self.memory = memory
        self.maxTurns = max(1, min(maxTurns, 200))
        self.maxActionsPerTurn = max(1, maxActionsPerTurn)
        self.settleMilliseconds = max(0, settleMilliseconds)
        self.historyTurns = max(0, historyTurns)
        self.languageHint = languageHint
        self.retryDelayMilliseconds = max(0, retryDelayMilliseconds)
    }
}

public final class Agent: @unchecked Sendable {
    private let model: PlannerModel
    private let desktop: Desktop
    private let confirmer: Confirmer
    private let observer: AgentObserver?
    private let gate: SafetyGate
    private let config: AgentConfig
    private let lock = NSLock()
    private var stopFlag = false
    private var pauseFlag = false

    public init(model: PlannerModel, desktop: Desktop, confirmer: Confirmer, observer: AgentObserver? = nil,
                gate: SafetyGate = SafetyGate(), config: AgentConfig = AgentConfig()) {
        self.model = model
        self.desktop = desktop
        self.confirmer = confirmer
        self.observer = observer
        self.gate = gate
        self.config = config
    }

    /// Ask the running task to stop. Safe from any thread; the current action finishes, nothing after it runs.
    public func stop() {
        setStopFlag(true)
    }

    /// Hold the task before its next action or step. The screen may change meanwhile,
    /// so after `resume()` the agent takes a fresh look instead of running the rest of the old step.
    public func pause() {
        lock.lock(); pauseFlag = true; lock.unlock()
    }

    public func resume() {
        lock.lock(); pauseFlag = false; lock.unlock()
    }

    public var isPaused: Bool {
        lock.lock(); defer { lock.unlock() }
        return pauseFlag
    }

    // NSLock.lock() is unavailable from async contexts, so the lock is only taken in these sync helpers.
    private func setStopFlag(_ value: Bool) {
        lock.lock(); stopFlag = value; lock.unlock()
    }

    /// Waits while paused. True when it had to wait.
    private func waitWhilePaused() async -> Bool {
        guard isPaused else { return false }
        while isPaused && !stopRequested {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return true
    }

    private var stopRequested: Bool {
        lock.lock(); defer { lock.unlock() }
        return stopFlag || Task.isCancelled
    }

    private struct TurnState {
        var confirmed: [String]
        var feedback: [String] = []
        var notes: [String]
        var actions = 0
        var commands = 0
        /// Set when the next step needs a screenshot.
        var look: LookReason?
        /// Actions that failed this step.
        var failures = 0
    }

    private enum LineResult {
        case next
        case endTurn
        case finish(AgentOutcome)
    }

    public func run(task: String, conversation: [String] = []) async -> AgentOutcome {
        setStopFlag(false)
        resume()
        let system = Prompt.system(languageHint: config.languageHint, installedApps: config.installedApps,
                                   mode: config.mode, customInstructions: config.customInstructions,
                                   memory: config.memory, lookMode: config.lookMode)
        var history: [ChatTurn] = []
        var confirmed: [String] = []
        var notes: [String] = []
        var feedback: [String] = []
        var emptyTurns = 0
        // Step 1 never captures: the first look is accessibility only.
        var lookReason: LookReason?
        var actedLastStep = false
        var failuresInARow = 0

        for turn in 1...config.maxTurns {
            _ = await waitWhilePaused()
            if stopRequested { return .stopped("Stopped.") }
            // All screen reading happens here, before "Thinking": the model call never captures the screen.
            let snap: Snapshot
            do {
                let read = try await readScreen(turn: turn, reason: lookReason, actedLastStep: actedLastStep)
                snap = read.snapshot
                if let note = read.feedback { feedback.append(note) }
            } catch {
                return .failed("I couldn't read the screen: \(error.localizedDescription)")
            }
            lookReason = nil
            await observer?.agent(.step(turn, screenshot: snap.jpeg))
            let context = ContextBuilder.build(ContextInput(
                task: task, turn: turn, maxTurns: config.maxTurns, snapshot: snap,
                confirmed: confirmed, feedback: feedback, notes: notes, conversation: conversation,
                screenshotsOff: config.lookMode == .never))

            var turns = Array(history.suffix(config.historyTurns * 2))
            if turns.first?.role == .model { turns.removeFirst() }
            turns.append(ChatTurn(role: .user, text: context, jpeg: snap.hasImage ? snap.jpeg : nil))

            var state = TurnState(confirmed: confirmed, notes: notes)
            var reply = ""
            var finished: AgentOutcome?
            var attempt = 0

            await observer?.agent(.status("Thinking · step \(turn)"))
            streamLoop: while true {
                attempt += 1
                var splitter = LineSplitter()
                do {
                    var ended = false
                    var shown = ""
                    for try await delta in model.stream(system: system, turns: turns) {
                        if stopRequested { return .stopped("Stopped.") }
                        reply += delta
                        for line in splitter.feed(delta) {
                            shown = ""
                            switch await handle(line, snap, &state) {
                            case .next: continue
                            case .endTurn: ended = true
                            case .finish(let o): finished = o; ended = true
                            }
                            if ended { break }
                        }
                        if ended { break }
                        // Show a reply's words as they arrive instead of when its line ends.
                        if let partial = PartialReply.text(fromPartialLine: splitter.pending),
                           !partial.isEmpty, partial != shown {
                            shown = partial
                            await observer?.agent(.typing(partial))
                        }
                    }
                    if !ended {
                        for line in splitter.flush() {
                            switch await handle(line, snap, &state) {
                            case .next: continue
                            case .endTurn: ended = true
                            case .finish(let o): finished = o; ended = true
                            }
                            if ended { break }
                        }
                    }
                    break streamLoop
                } catch {
                    if stopRequested || error is CancellationError { return .stopped("Stopped.") }
                    // A quota or rate-limit refusal (HTTP 429) won't clear in a second; a retry only spends more quota.
                    // Provider fallback, if any, already ran inside the planner.
                    if let quota = ModelErrors.quotaMessage(error) { return .failed(quota) }
                    // Retry once, but only if nothing ran yet: a retry must not repeat actions.
                    if attempt < 2 && state.actions == 0 && state.commands == 0 && ModelErrors.isRetryable(error) {
                        reply = ""
                        // Start the retry clean so feedback from the dropped reply isn't repeated.
                        state = TurnState(confirmed: confirmed, notes: notes)
                        await observer?.agent(.notice("The model connection dropped; trying once more."))
                        if config.retryDelayMilliseconds > 0 {
                            try? await Task.sleep(nanoseconds: UInt64(config.retryDelayMilliseconds) * 1_000_000)
                        }
                        continue streamLoop
                    }
                    return .failed(error.localizedDescription)
                }
            }

            confirmed = state.confirmed
            notes = state.notes
            feedback = state.feedback
            lookReason = state.look
            actedLastStep = state.actions > 0
            if state.failures > 0 {
                failuresInARow += state.failures
            } else if state.actions > 0 {
                failuresInARow = 0
            }
            if failuresInARow >= 2 {
                // Two failed actions: the element list isn't enough, so take one look and start counting again.
                lookReason = lookReason ?? .actionFailed
                failuresInARow = 0
            }
            history.append(ChatTurn(role: .user, text: context))
            history.append(ChatTurn(role: .model, text: reply.isEmpty ? "(no reply)" : reply))

            if let finished { return finished }
            if state.commands == 0 {
                emptyTurns += 1
                if emptyTurns >= 3 { return .failed("The model kept replying without usable commands.") }
                feedback.append("Your last reply had no usable commands. Reply with command lines only, from the list.")
            } else {
                emptyTurns = 0
            }
            if state.actions > 0, config.settleMilliseconds > 0 {
                try? await Task.sleep(nanoseconds: UInt64(config.settleMilliseconds) * 1_000_000)
            }
        }
        return .outOfSteps(config.maxTurns)
    }

    /// Reads the screen for one step: accessibility facts always, a screenshot only when needed.
    /// A failed capture (say, no Screen Recording permission) falls back to the accessibility read with feedback.
    private func readScreen(turn: Int, reason: LookReason?, actedLastStep: Bool) async throws
        -> (snapshot: Snapshot, feedback: String?) {
        let step = "step \(turn) of \(config.maxTurns)"
        switch config.lookMode {
        case .never:
            await observer?.agent(.status("Reading the window · \(step)"))
            return (try await desktop.snapshot(includeImage: false), nil)
        case .always:
            return try await capture(step: step, fallback: nil)
        case .whenNeeded:
            if reason != nil { return try await capture(step: step, fallback: nil) }
            await observer?.agent(.status("Reading the window · \(step)"))
            let text = try await desktop.snapshot(includeImage: false)
            // A sparse list (web content, canvas apps) only matters when the task is acting on the screen.
            guard actedLastStep, text.elements.count < config.sparseElementThreshold else { return (text, nil) }
            return try await capture(step: step, fallback: text)
        }
    }

    private func capture(step: String, fallback: Snapshot?) async throws -> (snapshot: Snapshot, feedback: String?) {
        await observer?.agent(.status("Looking at the screen · \(step)"))
        do {
            return (try await desktop.snapshot(includeImage: true), nil)
        } catch {
            if stopRequested { throw error }
            let text: Snapshot
            if let fallback { text = fallback } else { text = try await desktop.snapshot(includeImage: false) }
            return (text, "No screenshot (\(error.localizedDescription)); use the element list.")
        }
    }

    private func handle(_ line: String, _ snap: Snapshot, _ state: inout TurnState) async -> LineResult {
        if stopRequested { return .finish(.stopped("Stopped.")) }
        if await waitWhilePaused() {
            if stopRequested { return .finish(.stopped("Stopped.")) }
            state.feedback.append("The user paused you and may have changed the screen. Read the new element list before acting.")
            return .endTurn
        }
        let command: Command
        switch CommandParser.parse(line) {
        case .skip:
            return .next
        case .invalid(let why):
            state.feedback.append("Ignored \"\(Prompt.plain(line, limit: 80))\": \(why)")
            return .next
        case .command(let c):
            command = c
        }
        state.commands += 1

        switch command {
        case .say(let text):
            await observer?.agent(.say(text))
            return .next
        case .note(let text):
            state.notes.append(text)
            return .next
        case .done(let summary):
            // "done" written right after actions claims a result nobody has seen yet (the app may not have
            // opened, the song may not play). End the step instead, so the model checks the new screen first.
            if state.actions > 0 {
                state.feedback.append("You wrote done right after acting, before seeing the result. Check this screen: "
                    + "if every part of the task is really finished, write done again; otherwise continue.")
                return .endTurn
            }
            return .finish(.done(summary))
        case .ask(let question):
            return .finish(.asked(question))
        case .wait(let ms):
            try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
            return .next
        case .remember(let fact):
            await observer?.agent(.remember(fact))
            return .next
        case .look:
            if config.lookMode == .never {
                state.feedback.append("Screenshots are off; use the element list.")
                return .next
            }
            state.look = .asked
            return .endTurn
        case .point, .box, .arrow, .clear:
            // Guidance is drawn on the overlay and never touches the Mac, so it skips the gate and the action budget.
            do {
                try await desktop.perform(command, in: snap)
                state.confirmed.append(command.line)
            } catch {
                state.feedback.append("\(command.line) failed: \(error.localizedDescription)")
            }
            return .next
        default:
            break
        }

        if state.actions >= config.maxActionsPerTurn {
            state.feedback.append("Only \(config.maxActionsPerTurn) actions run per step; check the result first.")
            return .endTurn
        }
        if let id = command.elementID, snap.element(id) == nil {
            state.feedback.append("#\(id) is not in this step's element list.")
            return .endTurn
        }

        let ctx = await desktop.gateContext(for: command, in: snap)
        var activeGate = gate
        activeGate.mode = config.mode
        switch activeGate.check(command, ctx) {
        case .allow:
            break
        case .deny(let why):
            state.feedback.append("Refused \(command.line): \(why)")
            await observer?.agent(.notice("Blocked: \(why)"))
            return .endTurn
        case .confirm(let why):
            await observer?.agent(.status("Waiting for your OK"))
            let ok = await confirmer.confirm(action: ActionText.describe(command, ctx), reason: why)
            if !ok { return .finish(.stopped("You said no to: \(ActionText.describe(command, ctx)).")) }
            if stopRequested { return .finish(.stopped("Stopped.")) }
        }

        do {
            try await desktop.perform(command, in: snap)
        } catch {
            state.feedback.append("\(command.line) failed: \(error.localizedDescription)")
            state.failures += 1
            return .endTurn
        }
        state.actions += 1
        state.confirmed.append(command.line)
        await observer?.agent(.action(ActionText.describe(command, ctx)))
        if case .open = command {
            // The next step reads the newly opened app through accessibility (no screenshot).
            return .endTurn
        }
        return .next
    }
}

/// Plain-words description of an action, for the chat log and the confirmation dialog.
public enum ActionText {
    public static func describe(_ c: Command, _ ctx: GateContext) -> String {
        let app = ctx.appName.isEmpty ? "" : " in \(ctx.appName)"
        let target = ctx.target.map { $0.name.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
        func on(_ fallback: String) -> String { target.map { "“\(clip($0))”" } ?? fallback }
        switch c {
        case .move: return "Move the pointer"
        case .click(_, _, let b, let n):
            let verb = n == 2 ? "Double-click" : (b == .right ? "Right-click" : "Click")
            return "\(verb) \(on("a spot"))\(app)"
        case .drag: return "Drag to \(on("a spot"))\(app)"
        case .scroll: return "Scroll\(app)"
        case .type(let t): return "Type “\(clip(t))”\(app)"
        case .typeElement(_, let t): return "Type “\(clip(t))” into \(on("a field"))\(app)"
        case .press(let k): return "Press \(k)\(app)"
        case .pressElement: return "Press \(on("a control"))\(app)"
        case .focusElement: return "Focus \(on("a field"))\(app)"
        case .open(let t): return "Open \(clip(t))"
        case .wait(let ms): return "Wait \(ms) ms"
        case .say(let t), .ask(let t), .note(let t), .done(let t): return clip(t)
        case .point(_, _, let l): return l.isEmpty ? "Point at a spot" : "Point at \(clip(l))"
        case .box(_, _, _, _, let l): return l.isEmpty ? "Outline an area" : "Outline \(clip(l))"
        case .arrow(_, _, _, _, let l): return l.isEmpty ? "Draw an arrow" : "Arrow: \(clip(l))"
        case .clear: return "Clear drawings"
        case .remember(let t): return "Remember: \(clip(t))"
        case .look: return "Take a fresh look at the screen"
        }
    }

    static func clip(_ s: String) -> String {
        let one = s.replacingOccurrences(of: "\n", with: "⏎")
        return one.count > 80 ? String(one.prefix(80)) + "…" : one
    }
}
