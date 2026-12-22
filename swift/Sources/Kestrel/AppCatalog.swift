import Foundation

/// The apps installed on this Mac: a cached index used to match names and to list them for the planner.
enum AppCatalog {
    private struct Entry {
        let name: String
        let url: URL
    }

    private static let dirs: [String] = [
        "/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
        NSHomeDirectory() + "/Applications", "/Applications/Setapp",
    ]
    private static let maxAge: TimeInterval = 600

    private static let lock = NSLock()
    private static var cached: [Entry] = []
    private static var cachedAt: Date?

    /// Sorted, unique display names of the installed apps (without ".app").
    static func names() -> [String] {
        entries().map { $0.name }
    }

    /// The app that best matches a spoken or typed name: exact, then prefix, then contains, then shared words.
    static func bestMatch(_ query: String) -> URL? {
        let q = normalize(query)
        guard !q.isEmpty else { return nil }
        let items = entries().map { (url: $0.url, key: normalize($0.name)) }
        if let hit = items.first(where: { $0.key == q }) { return hit.url }
        if let hit = items.first(where: { $0.key.hasPrefix(q) }) { return hit.url }
        if let hit = items.first(where: { $0.key.contains(q) }) { return hit.url }
        let queryWords = Set(tokens(q))
        guard !queryWords.isEmpty else { return nil }
        var best: URL?
        var bestScore = 0
        for item in items {
            let score = queryWords.intersection(tokens(item.key)).count
            if score > bestScore {
                best = item.url
                bestScore = score
            }
        }
        return best
    }

    private static func normalize(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if t.hasSuffix(".app") { t = String(t.dropLast(4)) }
        return t
    }

    private static func tokens(_ s: String) -> [String] {
        s.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { String($0) }
    }

    private static func entries() -> [Entry] {
        lock.lock()
        defer { lock.unlock() }
        if let at = cachedAt, Date().timeIntervalSince(at) < maxAge { return cached }
        let fm = FileManager.default
        var seen = Set<String>()
        var out: [Entry] = []
        for dir in dirs {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for item in items where item.lowercased().hasSuffix(".app") {
                let name = String(item.dropLast(4))
                let key = name.lowercased()
                guard !name.isEmpty, !seen.contains(key) else { continue }
                seen.insert(key)
                out.append(Entry(name: name, url: URL(fileURLWithPath: dir).appendingPathComponent(item)))
            }
        }
        out.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        cached = out
        cachedAt = Date()
        return out
    }
}
