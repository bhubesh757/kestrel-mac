import Foundation

/// When a routine runs on its own. Weekdays use `Calendar` numbering: 1 = Sunday … 7 = Saturday.
public enum RoutineSchedule: Codable, Equatable, Sendable {
    case daily(hour: Int, minute: Int)
    /// Monday to Friday.
    case weekdays(hour: Int, minute: Int)
    case weekly(weekday: Int, hour: Int, minute: Int)
    /// Every `n` minutes; `n` is at least 15.
    case everyMinutes(Int)

    public static let minimumInterval = 15

    /// Short label such as "Daily 09:00", "Weekdays 08:30", "Mon 18:00", "Every 30 min".
    public func summary(calendar: Calendar = .current) -> String {
        func time(_ h: Int, _ m: Int) -> String { String(format: "%02d:%02d", h, m) }
        switch self {
        case let .daily(h, m): return "Daily \(time(h, m))"
        case let .weekdays(h, m): return "Weekdays \(time(h, m))"
        case let .weekly(wd, h, m):
            let symbols = calendar.shortWeekdaySymbols
            let name = (1...7).contains(wd) && symbols.count == 7 ? symbols[wd - 1] : "Day \(wd)"
            return "\(name) \(time(h, m))"
        case let .everyMinutes(n):
            let n = max(n, Self.minimumInterval)
            if n % 60 == 0 { return n == 60 ? "Every hour" : "Every \(n / 60) h" }
            return "Every \(n) min"
        }
    }
}

/// A saved task Kestrel can run on demand or on a schedule.
public struct Routine: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// The task text. Several lines are sent together as one task.
    public var prompt: String
    /// `AgentMode` raw value: "act" or "guide".
    public var mode: String
    /// SF Symbol name.
    public var icon: String
    public var schedule: RoutineSchedule?
    /// Whether the schedule is active. Running by hand works either way.
    public var enabled: Bool
    public var lastRun: Date?
    public var runCount: Int

    public init(id: UUID = UUID(), name: String, prompt: String, mode: String = "act", icon: String = "sparkles",
                schedule: RoutineSchedule? = nil, enabled: Bool = false, lastRun: Date? = nil, runCount: Int = 0) {
        self.id = id
        self.name = name
        self.prompt = prompt
        self.mode = mode
        self.icon = icon
        self.schedule = schedule
        self.enabled = enabled
        self.lastRun = lastRun
        self.runCount = runCount
    }

    public var displayName: String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? "Untitled routine" : n
    }

    /// The first scheduled time strictly after `date`, or nil when there is no schedule.
    /// Interval schedules count from `lastRun` when it is at or before `date`, otherwise from `date`.
    public func nextRun(after date: Date, calendar: Calendar = .current) -> Date? {
        guard let schedule else { return nil }
        switch schedule {
        case let .daily(h, m):
            return Self.next(after: date, matching: DateComponents(hour: h, minute: m, second: 0), calendar: calendar)
        case let .weekdays(h, m):
            var cursor = date
            for _ in 0..<8 {
                guard let d = Self.next(after: cursor, matching: DateComponents(hour: h, minute: m, second: 0),
                                        calendar: calendar) else { return nil }
                let wd = calendar.component(.weekday, from: d)
                if (2...6).contains(wd) { return d }
                cursor = d
            }
            return nil
        case let .weekly(wd, h, m):
            guard (1...7).contains(wd) else { return nil }
            return Self.next(after: date, matching: DateComponents(hour: h, minute: m, second: 0, weekday: wd),
                             calendar: calendar)
        case let .everyMinutes(n):
            let step = TimeInterval(max(n, RoutineSchedule.minimumInterval) * 60)
            guard let last = lastRun, last <= date else { return date.addingTimeInterval(step) }
            let k = (date.timeIntervalSince(last) / step).rounded(.down) + 1
            return last.addingTimeInterval(k * step)
        }
    }

    /// Whether a scheduled run is waiting at `now`. `reference` is the last moment already handled
    /// (last run, app launch, last edit). Runs older than `grace` are reported as missed so they can be skipped.
    public func pending(now: Date, since reference: Date, calendar: Calendar = .current,
                        grace: TimeInterval = 600) -> RoutineDue {
        guard enabled, schedule != nil else { return .notDue }
        let from = max(reference, lastRun ?? .distantPast)
        guard let due = nextRun(after: from, calendar: calendar), due <= now else { return .notDue }
        return now.timeIntervalSince(due) <= grace ? .due(due) : .missed(due)
    }

    /// `Calendar.nextDate`, guaranteed to be strictly later than `date`.
    private static func next(after date: Date, matching comps: DateComponents, calendar: Calendar) -> Date? {
        var cursor = date
        for _ in 0..<3 {
            guard let d = calendar.nextDate(after: cursor, matching: comps, matchingPolicy: .nextTime) else { return nil }
            if d > date { return d }
            cursor = d.addingTimeInterval(1)
        }
        return nil
    }
}

public enum RoutineDue: Equatable, Sendable {
    case notDue
    case due(Date)
    case missed(Date)
}
