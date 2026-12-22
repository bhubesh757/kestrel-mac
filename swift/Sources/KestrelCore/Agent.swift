import Foundation

// The harness loop, after freefall's brain/loop.py (MIT): per turn take a fresh snapshot,
// build the context, stream the model, and run each complete line through
// parse -> safety gate -> (user OK) -> executor while the model keeps writing.
// After the stream, let the screen settle and start the next turn.

/// The Mac side: screenshots, accessibility facts and input. Implemented by the app.
public protocol Desktop: AnyObject, Sendable {
    func snapshot() async throws -> Snapshot
    /// What the action lands on, read just before it runs.
    func gateContext(for command: Command, in snapshot: Snapshot) async -> GateContext
    func perform(_ command: Command, in snapshot: Snapshot) async throws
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
    case notice(String)
    /// The model asked to remember a lasting fact about the user.
    case remember(String)
    /// A new step began; `screenshot` is the JPEG the model is about to see.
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

    public init(maxTurns: Int = 25, maxActionsPerTurn: Int = 8, settleMilliseconds: Int = 700,
                historyTurns: Int = 3, languageHint: String? = nil, retryDelayMilliseconds: Int = 1000,
                installedApps: [String] = [], mode: AgentMode = .act, customInstructions: String = "",
                memory: [String] = []) {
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
                                   memory: config.memory)
        var history: [ChatTurn] = []
        var confirmed: [String] = []
        var notes: [String] = []
        var feedback: [String] = []
        var emptyTurns = 0

        for turn in 1...config.maxTurns {
            _ = await waitWhilePaused()
            if stopRequested { return .stopped("Stopped.") }
            await observer?.agent(.status("Looking at the screen · step \(turn) of \(config.maxTurns)"))
            let snap: Snapshot
            do {
                snap = try await desktop.snapshot()
            } catch {
                return .failed("I couldn't read the screen: \(error.localizedDescription)")
            }
            await observer?.agent(.step(turn, screenshot: snap.jpeg))
            let context = ContextBuilder.build(ContextInput(
                task: task, turn: turn, maxTurns: config.maxTurns, snapshot: snap,
                confirmed: confirmed, feedback: feedback, notes: notes, conversation: conversation))

            var turns = Array(history.suffix(config.historyTurns * 2))
            if turns.first?.role == .model { turns.removeFirst() }
            turns.append(ChatTurn(role: .user, text: context, jpeg: snap.jpeg))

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
                    for try await delta in model.stream(system: system, turns: turns) {
                        if stopRequested { return .stopped("Stopped.") }
                        reply += delta
                        for line in splitter.feed(delta) {
                            switch await handle(line, snap, &state) {
                            case .next: continue
                            case .endTurn: ended = true
                            case .finish(let o): finished = o; ended = true
                            }
                            if ended { break }
                        }
                        if ended { break }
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
                    // Retry once, but only if nothing ran yet: a retry must not repeat actions.
                    if attempt < 2 && state.actions == 0 && state.commands == 0 {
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

    private func handle(_ line: String, _ snap: Snapshot, _ state: inout TurnState) async -> LineResult {
        if stopRequested { return .finish(.stopped("Stopped.")) }
        if await waitWhilePaused() {
            if stopRequested { return .finish(.stopped("Stopped.")) }
            state.feedback.append("The user paused you and may have changed the screen. Look at the new screenshot before acting.")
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
            return .finish(.done(summary))
        case .ask(let question):
            return .finish(.asked(question))
        case .wait(let ms):
            try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
            return .next
        case .remember(let fact):
            await observer?.agent(.remember(fact))
            return .next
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
            state.feedback.append("Only \(config.maxActionsPerTurn) actions run per step; check the new screenshot.")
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
            return .endTurn
        }
        state.actions += 1
        state.confirmed.append(command.line)
        await observer?.agent(.action(ActionText.describe(command, ctx)))
        if case .open = command { return .endTurn }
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
        }
    }

    static func clip(_ s: String) -> String {
        let one = s.replacingOccurrences(of: "\n", with: "⏎")
        return one.count > 80 ? String(one.prefix(80)) + "…" : one
    }
}
