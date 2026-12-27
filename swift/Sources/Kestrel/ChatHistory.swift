import AppKit
import Foundation

/// One step of a task: what the model saw (a small copy of the screenshot) and what Kestrel did.
struct RunStep: Identifiable, Equatable, Codable {
    var id = UUID()
    var number: Int
    var thumbnail: Data?
    var actions: [String] = []
}

/// A chat in the sidebar. Saved as JSON on this Mac only.
struct ChatSession: Identifiable, Equatable, Codable {
    var id = UUID()
    var title = ""
    var created = Date()
    var updated = Date()
    var messages: [ChatMessage] = []
    /// The short "User: … / Kestrel: …" lines given to the model as earlier conversation.
    var context: [String] = []

    var displayTitle: String { title.isEmpty ? "New chat" : title }
}

/// Chats live in ~/Library/Application Support/<bundle id>/Chats, one file each.
enum ChatStore {
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "Kestrel", isDirectory: true)
            .appendingPathComponent("Chats", isDirectory: true)
    }

    private static func file(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).json") }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    /// Saved chats, newest first. Empty chats are not kept.
    static func loadAll() -> [ChatSession] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var chats: [ChatSession] = []
        for url in urls where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url), let chat = try? decoder.decode(ChatSession.self, from: data) else { continue }
            if chat.messages.isEmpty { try? FileManager.default.removeItem(at: url) } else { chats.append(chat) }
        }
        return chats.sorted { $0.updated > $1.updated }
    }

    static func save(_ chat: ChatSession) {
        guard !chat.messages.isEmpty else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try encoder.encode(chat).write(to: file(chat.id), options: [.atomic, .completeFileProtection])
        } catch {
            NSLog("Kestrel: couldn't save chat: \(error.localizedDescription)")
        }
    }

    static func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: file(id))
    }

    static func deleteAll() {
        try? FileManager.default.removeItem(at: directory)
    }
}

enum Thumbnail {
    /// A small JPEG of a screenshot for the step list, about 480 points wide.
    static func make(_ jpeg: Data, maxWidth: CGFloat = 480) -> Data? {
        guard let src = NSBitmapImageRep(data: jpeg), let cg = src.cgImage else { return nil }
        let scale = min(1, maxWidth / CGFloat(cg.width))
        let w = Int(CGFloat(cg.width) * scale), h = Int(CGFloat(cg.height) * scale)
        guard w > 0, h > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let small = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: small).representation(using: .jpeg, properties: [.compressionFactor: 0.6])
    }
}

/// Keeps Kestrel's own stop panel from catching the clicks Kestrel makes for the user.
@MainActor
enum HUDPassThrough {
    static weak var panel: NSPanel?
    private static var restore: Task<Void, Never>?

    /// If `p` (global coordinates, top-left origin) is under the panel, let pointer events pass through it for a moment.
    /// Returns true when it did.
    static func clear(_ p: CGPoint) -> Bool {
        guard let panel, panel.isVisible else { return false }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let f = panel.frame
        let rect = CGRect(x: f.minX, y: primaryHeight - f.maxY, width: f.width, height: f.height).insetBy(dx: -4, dy: -4)
        guard rect.contains(p) else { return false }
        panel.ignoresMouseEvents = true
        panel.alphaValue = 0.2
        restore?.cancel()
        restore = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            panel.ignoresMouseEvents = false
            panel.alphaValue = 1
        }
        return true
    }
}
