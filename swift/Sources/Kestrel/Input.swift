import AppKit
import CoreGraphics
import Foundation
import KestrelCore

/// Mouse and keyboard through CGEvent (needs the Accessibility permission).
final class InputController: @unchecked Sendable {
    typealias Point = (x: Double, y: Double)
    private let source = CGEventSource(stateID: .hidSystemState)

    private func post(_ event: CGEvent?) {
        // Tag Kestrel's own events so the takeover monitor can tell them from the user's.
        event?.setIntegerValueField(.eventSourceUserData, value: TakeoverMonitor.syntheticTag)
        event?.post(tap: .cghidEventTap)
    }

    private func pause(_ ms: UInt64) async {
        try? await Task.sleep(nanoseconds: ms * 1_000_000)
    }

    private func cg(_ p: Point) -> CGPoint { CGPoint(x: p.x, y: p.y) }

    func move(to p: Point) async {
        let point = cg(p)
        if await MainActor.run(body: { HUDPassThrough.clear(point) }) { await pause(40) }
        post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: cg(p), mouseButton: .left))
        await pause(40)
    }

    func click(at p: Point, button: MouseButton, count: Int) async {
        let down: CGEventType
        let up: CGEventType
        let cgButton: CGMouseButton
        switch button {
        case .left: down = .leftMouseDown; up = .leftMouseUp; cgButton = .left
        case .right: down = .rightMouseDown; up = .rightMouseUp; cgButton = .right
        case .middle: down = .otherMouseDown; up = .otherMouseUp; cgButton = .center
        }
        await move(to: p)
        for i in 1...max(1, min(count, 3)) {
            let d = CGEvent(mouseEventSource: source, mouseType: down, mouseCursorPosition: cg(p), mouseButton: cgButton)
            d?.setIntegerValueField(.mouseEventClickState, value: Int64(i))
            post(d)
            let u = CGEvent(mouseEventSource: source, mouseType: up, mouseCursorPosition: cg(p), mouseButton: cgButton)
            u?.setIntegerValueField(.mouseEventClickState, value: Int64(i))
            post(u)
            await pause(45)
        }
    }

    func drag(from a: Point, to b: Point) async {
        let end = cg(b)
        _ = await MainActor.run(body: { HUDPassThrough.clear(end) })
        await move(to: a)
        post(CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: cg(a), mouseButton: .left))
        await pause(80)
        let steps = 16
        for i in 1...steps {
            let t = Double(i) / Double(steps)
            let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            post(CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left))
            await pause(15)
        }
        await pause(60)
        post(CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: cg(b), mouseButton: .left))
        await pause(40)
    }

    func scroll(at p: Point, dx: Int, dy: Int) async {
        await move(to: p)
        // Positive wheel values scroll content up/left, so flip the model's "DY > 0 scrolls down".
        var remainingX = dx
        var remainingY = dy
        while remainingX != 0 || remainingY != 0 {
            let sx = max(-120, min(120, remainingX))
            let sy = max(-120, min(120, remainingY))
            post(CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                         wheel1: Int32(-sy), wheel2: Int32(-sx), wheel3: 0))
            remainingX -= sx
            remainingY -= sy
            await pause(16)
        }
    }

    func press(_ chord: KeyChord) async {
        guard let code = KeyCodes.code(chord.key) else { return }
        var flags = CGEventFlags()
        if chord.modifiers.contains(.cmd) { flags.insert(.maskCommand) }
        if chord.modifiers.contains(.shift) { flags.insert(.maskShift) }
        if chord.modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if chord.modifiers.contains(.ctrl) { flags.insert(.maskControl) }
        if chord.modifiers.contains(.fn) { flags.insert(.maskSecondaryFn) }
        let d = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: true)
        d?.flags = flags
        post(d)
        await pause(20)
        let u = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: false)
        u?.flags = flags
        post(u)
        await pause(40)
    }

    /// Types Unicode text; new lines and tabs are pressed as Return and Tab.
    func type(_ text: String) async {
        var chunk = ""
        func flush() async {
            guard !chunk.isEmpty else { return }
            await typeChunk(chunk)
            chunk = ""
        }
        for ch in text {
            if ch == "\n" || ch == "\r\n" {
                await flush()
                await press(KeyChord(key: "return"))
            } else if ch == "\t" {
                await flush()
                await press(KeyChord(key: "tab"))
            } else {
                chunk.append(ch)
                if chunk.utf16.count >= 8 { await flush() }
            }
        }
        await flush()
    }

    private func typeChunk(_ s: String) async {
        let units = Array(s.utf16)
        let d = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true)
        let u = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
        d?.flags = []
        u?.flags = []
        units.withUnsafeBufferPointer { buf in
            d?.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: buf.baseAddress)
            u?.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: buf.baseAddress)
        }
        post(d)
        post(u)
        await pause(12)
    }
}

/// `open "Name"`: apps (running or installed), common folders, paths and web/mail links.
/// Main-actor bound because it drives NSWorkspace.
@MainActor
enum AppOpener {
    static let folders: [String: FileManager.SearchPathDirectory] = [
        "downloads": .downloadsDirectory, "documents": .documentDirectory, "desktop": .desktopDirectory,
        "applications": .applicationDirectory, "pictures": .picturesDirectory, "movies": .moviesDirectory,
        "music": .musicDirectory,
    ]

    static let appDirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities",
                          "/Applications/Utilities", NSHomeDirectory() + "/Applications", "/System/Library/CoreServices"]

    static func open(_ target: String) async throws {
        let key = target.lowercased().trimmingCharacters(in: .whitespaces)
        if SafetyGate.urlScheme(target) != nil {
            guard let url = URL(string: target.trimmingCharacters(in: .whitespaces)), NSWorkspace.shared.open(url) else {
                throw DesktopError.openFailed(target)
            }
            return
        }
        if let dir = folders[key], let url = FileManager.default.urls(for: dir, in: .userDomainMask).first {
            NSWorkspace.shared.open(url)
            return
        }
        if key == "home" || key == "~" {
            NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser)
            return
        }
        if target.hasPrefix("/") || target.hasPrefix("~") {
            let path = (target as NSString).expandingTildeInPath
            guard FileManager.default.fileExists(atPath: path) else { throw DesktopError.openFailed(target) }
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
            return
        }
        guard let appURL = findApp(target) else { throw DesktopError.openFailed(target) }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
    }

    static func findApp(_ raw: String) -> URL? {
        let name = raw.lowercased().hasSuffix(".app") ? String(raw.dropLast(4)) : raw
        if let running = NSWorkspace.shared.runningApplications.first(where: {
            $0.localizedName?.caseInsensitiveCompare(name) == .orderedSame
        }), let url = running.bundleURL {
            return url
        }
        let wanted = (name + ".app").lowercased()
        for dir in appDirs {
            guard let items = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
            if let match = items.first(where: { $0.lowercased() == wanted }) {
                return URL(fileURLWithPath: dir).appendingPathComponent(match)
            }
        }
        if name.contains("."), let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: name) {
            return url
        }
        return AppCatalog.bestMatch(name)
    }
}
