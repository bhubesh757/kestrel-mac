import AppKit
import Foundation
import KestrelCore
import UserNotifications

/// Routines live in ~/Library/Application Support/<bundle id>/routines.json, next to the Chats folder.
enum RoutineStore {
    static var file: URL {
        ChatStore.directory.deletingLastPathComponent().appendingPathComponent("routines.json")
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    /// Saved routines; on first launch, a few examples (schedules off).
    static func load() -> [Routine] {
        guard FileManager.default.fileExists(atPath: file.path) else {
            let seeded = examples
            save(seeded)
            return seeded
        }
        guard let data = try? Data(contentsOf: file),
              let routines = try? decoder.decode([Routine].self, from: data) else { return [] }
        return routines
    }

    static func save(_ routines: [Routine]) {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(routines).write(to: file, options: [.atomic])
        } catch {
            NSLog("Kestrel: couldn't save routines: \(error.localizedDescription)")
        }
    }

    static var examples: [Routine] {
        [
            Routine(name: "Morning brief",
                    prompt: "Open Calendar and Mail, then summarize today for me: my events and the important unread emails.",
                    mode: AgentMode.act.rawValue, icon: "sun.max.fill",
                    schedule: .weekdays(hour: 8, minute: 30), enabled: false),
            Routine(name: "Focus mode",
                    prompt: "Turn on Do Not Disturb.\nQuit Slack and Messages if they are open.",
                    mode: AgentMode.act.rawValue, icon: "moon.fill"),
            Routine(name: "Play Tamil hits",
                    prompt: "Open YouTube and play popular Tamil songs.",
                    mode: AgentMode.act.rawValue, icon: "music.note"),
        ]
    }
}

/// Checks every 30 seconds for routines that are due and runs them when Kestrel is free.
@MainActor
final class RoutineScheduler {
    private weak var state: AppState?
    private var timer: Timer?
    /// Per routine, the last moment whose runs are already handled (skipped, edited, failed to start).
    private var handled: [UUID: Date] = [:]
    /// Lets a run that fell due just before launch still happen.
    private var launchReference = Date().addingTimeInterval(-600)
    private var askedForNotifications = false

    func start(_ state: AppState) {
        self.state = state
        guard timer == nil else { return }
        launchReference = Date().addingTimeInterval(-600)
        let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Call when a routine is created or edited so a time that already passed doesn't fire right away.
    func markHandled(_ id: UUID, at date: Date = Date()) {
        handled[id] = date
    }

    func tick(now: Date = Date()) {
        guard let state else { return }
        for routine in state.routines {
            let reference = max(launchReference, handled[routine.id] ?? .distantPast)
            switch routine.pending(now: now, since: reference) {
            case .notDue:
                continue
            case .missed:
                // Asleep or quit when it was due: skip it rather than replaying a backlog.
                handled[routine.id] = now
            case .due:
                // Busy: try again on the next tick (until the run is 10 minutes late).
                guard !state.isRunning else { return }
                if state.runRoutine(routine) {
                    notify("Kestrel ran \(routine.displayName)", body: String(routine.prompt.prefix(120)))
                } else {
                    // Couldn't start (no key, missing permission): don't retry every 30 seconds.
                    handled[routine.id] = now
                }
                return
            }
        }
    }

    private func notify(_ title: String, body: String) {
        // UNUserNotificationCenter needs a real app bundle; `swift run` builds have none.
        guard Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        let post = { center.add(request) { _ in } }
        if askedForNotifications {
            post()
        } else {
            askedForNotifications = true
            center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                if granted { post() }
            }
        }
    }
}

extension AppState {
    /// Runs a routine now in a new chat. Returns false when Kestrel is busy or the task couldn't start.
    @discardableResult
    func runRoutine(_ routine: Routine) -> Bool {
        guard !isRunning else { return false }
        if let m = AgentMode(rawValue: routine.mode) { mode = m }
        newChat()
        send(routine.prompt)
        guard isRunning else { return false }
        if let i = routines.firstIndex(where: { $0.id == routine.id }) {
            routines[i].lastRun = Date()
            routines[i].runCount += 1
        }
        return true
    }

    /// Adds or replaces a routine.
    func saveRoutine(_ routine: Routine) {
        routineScheduler.markHandled(routine.id)
        if let i = routines.firstIndex(where: { $0.id == routine.id }) {
            routines[i] = routine
        } else {
            routines.append(routine)
        }
    }

    func deleteRoutine(_ routine: Routine) {
        routines.removeAll { $0.id == routine.id }
    }

    func duplicateRoutine(_ routine: Routine) {
        var copy = routine
        copy.id = UUID()
        copy.name = routine.displayName + " copy"
        copy.lastRun = nil
        copy.runCount = 0
        copy.enabled = false
        if let i = routines.firstIndex(where: { $0.id == routine.id }) {
            routines.insert(copy, at: i + 1)
        } else {
            routines.append(copy)
        }
    }

    /// The last task the user typed in the current chat, for "Save from current chat".
    var lastTaskText: String? {
        messages.last(where: { $0.kind == .user })?.text
    }
}
