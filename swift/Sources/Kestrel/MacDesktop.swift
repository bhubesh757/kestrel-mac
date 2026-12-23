import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ImageIO
import KestrelCore
import ScreenCaptureKit
import UniformTypeIdentifiers

enum DesktopError: LocalizedError {
    case noScreenRecording
    case noAccessibility
    case noDisplay
    case captureFailed
    case staleElement(Int)
    case openFailed(String)
    case secureField

    var errorDescription: String? {
        switch self {
        case .noScreenRecording: return "Kestrel needs Screen Recording permission (System Settings › Privacy & Security)."
        case .noAccessibility: return "Kestrel needs Accessibility permission to click and type (System Settings › Privacy & Security)."
        case .noDisplay: return "No display found."
        case .captureFailed: return "The screenshot failed."
        case .staleElement(let id): return "#\(id) changed or disappeared; use the new element list."
        case .openFailed(let name): return "Couldn't find \(name) to open."
        case .secureField: return "That spot is on a password field; I don't draw there. Point somewhere else."
        }
    }
}

/// Facts read from AppKit on the main actor, passed back as plain values.
private struct FrontmostInfo: Sendable {
    var pid: pid_t?
    var name: String?
    var bundleID: String?
    var cursorX: Double
    var cursorY: Double
}

/// The real Mac: ScreenCaptureKit screenshots, Accessibility element tables, CGEvent input.
final class MacDesktop: Desktop, @unchecked Sendable {
    private let lock = NSLock()
    private var counter = 0
    /// AX handles behind the `#N` ids of each snapshot (only the latest is kept).
    private var handles: [Int: AXUIElement] = [:]
    private var handlesSnapshot = -1
    private let input = InputController()
    private let maxImageSide = 1366

    // MARK: Snapshot

    /// With `includeImage` false nothing touches ScreenCaptureKit (not even SCShareableContent): only
    /// Accessibility and the window list's names are read, so macOS shows no screen-recording indicator.
    func snapshot(includeImage: Bool) async throws -> Snapshot {
        var bounds = CGDisplayBounds(CGMainDisplayID())
        var jpeg = Data()
        var imageWidth = 0
        var imageHeight = 0
        if includeImage {
            guard CGPreflightScreenCaptureAccess() else { throw DesktopError.noScreenRecording }
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let mainID = CGMainDisplayID()
            guard let display = content.displays.first(where: { $0.displayID == mainID }) ?? content.displays.first else {
                throw DesktopError.noDisplay
            }
            // Leave Kestrel's own windows (chat, stop panel) out of what the model sees.
            let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
            bounds = CGDisplayBounds(display.displayID)
            let scale = min(1.0, Double(maxImageSide) / Double(max(bounds.width, bounds.height)))
            let config = SCStreamConfiguration()
            config.width = max(1, Int((bounds.width * scale).rounded()))
            config.height = max(1, Int((bounds.height * scale).rounded()))
            config.showsCursor = true
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            guard let data = Self.jpeg(image) else { throw DesktopError.captureFailed }
            jpeg = data
            imageWidth = image.width
            imageHeight = image.height
        } else if bounds.width <= 0 || bounds.height <= 0 {
            throw DesktopError.noDisplay
        }

        let front = await Self.frontmost(fallbackHeight: Double(bounds.height))
        var elements: [ElementInfo] = []
        var truncated = false
        var focused: ElementInfo?
        var windowTitle: String?
        var url: String?
        var selectedText: String?
        var table: [Int: AXUIElement] = [:]
        if AXIsProcessTrusted(), let pid = front.pid {
            let reader = AXReader(pid: pid, screen: ScreenRect(bounds))
            (elements, table, truncated) = reader.elements(limit: ContextBuilder.maxElementsListed)
            focused = reader.focusedElement()
            windowTitle = reader.windowTitle()
            url = reader.documentURL(bundleID: front.bundleID)
            selectedText = reader.selectedText()
        }
        let windows = Self.visibleWindows(excludingPID: front.pid)
        let id = storeHandles(table)

        return Snapshot(id: id, jpeg: jpeg, imageWidth: imageWidth, imageHeight: imageHeight,
                        display: ScreenRect(bounds), appName: front.name ?? "unknown",
                        bundleID: front.bundleID, focused: focused, elements: elements,
                        elementsTruncated: truncated, cursor: (x: front.cursorX, y: front.cursorY),
                        windowTitle: windowTitle, visibleWindows: windows, url: url, selectedText: selectedText)
    }

    /// On-screen windows of other apps as "App — Title", from the window server's list. This reads names
    /// only (titles are blank without Screen Recording permission) and never captures pixels, so it
    /// shows no recording indicator.
    static func visibleWindows(excludingPID front: pid_t?) -> [String] {
        let own = ProcessInfo.processInfo.processIdentifier
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        var out: [String] = []
        for w in list {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid != own,
                  let app = w[kCGWindowOwnerName as String] as? String, !app.isEmpty else { continue }
            let title = (w[kCGWindowName as String] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
            var entry = title.isEmpty ? app : "\(app) — \(title)"
            if pid == front { entry += " (frontmost)" }
            if !out.contains(entry) { out.append(entry) }
            if out.count >= 15 { break }
        }
        return out
    }

    /// Frontmost app and pointer, read on the main actor (AppKit) and returned as plain values.
    @MainActor
    private static func frontmost(fallbackHeight: Double) -> FrontmostInfo {
        let app = NSWorkspace.shared.frontmostApplication
        let mouse = NSEvent.mouseLocation  // bottom-left origin
        let primaryHeight = NSScreen.screens.first.map { Double($0.frame.height) } ?? fallbackHeight
        return FrontmostInfo(pid: app?.processIdentifier, name: app?.localizedName, bundleID: app?.bundleIdentifier,
                             cursorX: Double(mouse.x), cursorY: primaryHeight - Double(mouse.y))
    }

    // NSLock.lock() is unavailable from async contexts, so the lock is only taken in sync helpers.
    private func storeHandles(_ table: [Int: AXUIElement]) -> Int {
        lock.lock()
        defer { lock.unlock() }
        counter += 1
        handles = table
        handlesSnapshot = counter
        return counter
    }

    private func handle(_ id: Int, snapshotID: Int) -> AXUIElement? {
        lock.lock()
        defer { lock.unlock() }
        return handlesSnapshot == snapshotID ? handles[id] : nil
    }

    /// JPEG through ImageIO (thread-safe, no AppKit), quality 0.65.
    static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let options = [kCGImageDestinationLossyCompressionQuality: 0.65] as CFDictionary
        CGImageDestinationAddImage(dest, image, options)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    // MARK: Gate context

    func gateContext(for command: Command, in snapshot: Snapshot) async -> GateContext {
        let front = await Self.frontmost(fallbackHeight: snapshot.display.height)
        var ctx = GateContext(appName: front.name ?? snapshot.appName,
                              bundleID: front.bundleID ?? snapshot.bundleID)
        guard AXIsProcessTrusted() else { return ctx }
        if let pid = front.pid {
            ctx.focused = AXReader(pid: pid, screen: snapshot.display).focusedElement()
        }
        if let id = command.elementID {
            ctx.target = snapshot.element(id)
        } else if let p = command.targetPoint {
            let s = snapshot.mapper.toScreen(p.x, p.y)
            ctx.target = AXReader.element(atX: s.x, y: s.y)
        }
        return ctx
    }

    // MARK: Perform

    func perform(_ command: Command, in snapshot: Snapshot) async throws {
        if command.isGuidance {
            try await draw(command, in: snapshot)
            return
        }
        if case .open(let target) = command {
            try await AppOpener.open(target)
            return
        }
        guard AXIsProcessTrusted() else { throw DesktopError.noAccessibility }
        let m = snapshot.mapper
        switch command {
        case .move(let x, let y):
            await glide(to: m.toScreen(x, y), snapshot)
            await input.move(to: m.toScreen(x, y))
        case .click(let x, let y, let button, let count):
            await glide(to: m.toScreen(x, y), snapshot)
            await input.click(at: m.toScreen(x, y), button: button, count: count)
        case .drag(let x1, let y1, let x2, let y2):
            await glide(to: m.toScreen(x1, y1), snapshot)
            await input.drag(from: m.toScreen(x1, y1), to: m.toScreen(x2, y2))
            await glide(to: m.toScreen(x2, y2), snapshot)
        case .scroll(let x, let y, let dx, let dy):
            await glide(to: m.toScreen(x, y), snapshot)
            await input.scroll(at: m.toScreen(x, y), dx: dx, dy: dy)
        case .type(let text):
            await input.type(text)
        case .press(let chord):
            await input.press(chord)
        case .pressElement(let id):
            let (el, info) = try element(id, snapshot)
            await glide(to: (info.centerX, info.centerY), snapshot)
            if !AXReader.press(el) {
                await input.click(at: (info.centerX, info.centerY), button: .left, count: 1)
            }
        case .focusElement(let id):
            let (el, info) = try element(id, snapshot)
            await glide(to: (info.centerX, info.centerY), snapshot)
            if !AXReader.focus(el) {
                await input.click(at: (info.centerX, info.centerY), button: .left, count: 1)
            }
        case .typeElement(let id, let text):
            let (el, info) = try element(id, snapshot)
            await glide(to: (info.centerX, info.centerY), snapshot)
            if !AXReader.focus(el) {
                await input.click(at: (info.centerX, info.centerY), button: .left, count: 1)
            }
            try? await Task.sleep(nanoseconds: 80_000_000)
            await input.type(text)
        default:
            break
        }
    }

    /// Kestrel's cursor glides to the target before the real input lands there.
    private func glide(to p: (x: Double, y: Double), _ snapshot: Snapshot) async {
        let from = snapshot.cursor.map { CGPoint(x: $0.x, y: $0.y) }
        await OverlayController.shared.glide(to: CGPoint(x: p.x, y: p.y), from: from)
    }

    /// Draws point/box/arrow/clear on the overlay. Nothing is drawn over a password field.
    private func draw(_ command: Command, in snapshot: Snapshot) async throws {
        let m = snapshot.mapper
        let overlay = OverlayController.shared
        func pt(_ x: Int, _ y: Int) -> CGPoint {
            let s = m.toScreen(x, y)
            return CGPoint(x: s.x, y: s.y)
        }
        if case .clear = command {
            await overlay.clear()
            return
        }
        let secure = await secureRegions(snapshot)
        func blocked(_ r: CGRect) -> Bool { secure.contains { $0.intersects(r) } }
        switch command {
        case .point(let x, let y, let label):
            let p = pt(x, y)
            if blocked(CGRect(x: p.x - 20, y: p.y - 20, width: 40, height: 40)) { throw DesktopError.secureField }
            await overlay.glide(to: p, from: snapshot.cursor.map { CGPoint(x: $0.x, y: $0.y) })
            await overlay.add(OverlayMark(kind: .point(p), label: label))
        case .box(let x1, let y1, let x2, let y2, let label):
            let a = pt(x1, y1)
            let b = pt(x2, y2)
            let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: max(4, abs(a.x - b.x)), height: max(4, abs(a.y - b.y)))
            if blocked(r) { throw DesktopError.secureField }
            await overlay.add(OverlayMark(kind: .box(r), label: label))
        case .arrow(let x1, let y1, let x2, let y2, let label):
            let a = pt(x1, y1)
            let b = pt(x2, y2)
            if blocked(CGRect(x: a.x - 10, y: a.y - 10, width: 20, height: 20)) ||
                blocked(CGRect(x: b.x - 10, y: b.y - 10, width: 20, height: 20)) { throw DesktopError.secureField }
            await overlay.add(OverlayMark(kind: .arrow(a, b), label: label))
        default:
            break
        }
    }

    /// Screen rectangles of password fields we know about: the focused one, and an estimate around listed ones.
    private func secureRegions(_ snapshot: Snapshot) async -> [CGRect] {
        var out: [CGRect] = []
        for e in snapshot.elements where e.isSecure {
            out.append(CGRect(x: e.centerX - 140, y: e.centerY - 24, width: 280, height: 48))
        }
        if AXIsProcessTrusted() {
            let front = await Self.frontmost(fallbackHeight: snapshot.display.height)
            if let pid = front.pid, let f = AXReader(pid: pid, screen: snapshot.display).focusedSecureFrame() {
                out.append(f.insetBy(dx: -8, dy: -8))
            }
        }
        return out
    }

    /// The live AX handle for `#id`, re-checked so a changed screen refuses instead of misfiring.
    private func element(_ id: Int, _ snapshot: Snapshot) throws -> (AXUIElement, ElementInfo) {
        // `guard let` can't rebind a local of the same scope, so the optional has its own name.
        let live = handle(id, snapshotID: snapshot.id)
        guard let el = live, let info = snapshot.element(id) else { throw DesktopError.staleElement(id) }
        if let role = AXReader.string(el, kAXRoleAttribute), role != info.role { throw DesktopError.staleElement(id) }
        return (el, info)
    }
}

extension ScreenRect {
    init(_ r: CGRect) {
        self.init(x: Double(r.origin.x), y: Double(r.origin.y), width: Double(r.width), height: Double(r.height))
    }
}

// MARK: - Accessibility

struct AXReader {
    let app: AXUIElement
    let screen: ScreenRect

    init(pid: pid_t, screen: ScreenRect) {
        app = AXUIElementCreateApplication(pid)
        self.screen = screen
        AXUIElementSetMessagingTimeout(app, 0.5)
    }

    static let actionable: Set<String> = [
        "AXButton", "AXLink", "AXTextField", "AXTextArea", "AXSecureTextField", "AXCheckBox", "AXRadioButton",
        "AXPopUpButton", "AXMenuButton", "AXMenuItem", "AXComboBox", "AXSlider", "AXDisclosureTriangle",
        "AXSegmentedControl", "AXIncrementor", "AXTab", "AXSearchField",
    ]

    static func string(_ el: AXUIElement, _ attr: String) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return nil }
        return v as? String
    }

    static func bool(_ el: AXUIElement, _ attr: String) -> Bool? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return nil }
        return (v as? NSNumber)?.boolValue
    }

    static func element(_ el: AXUIElement, _ attr: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &value) == .success, let v = value,
              CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    static func children(_ el: AXUIElement) -> [AXUIElement] {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &v) == .success,
              let arr = v as? [AXUIElement] else { return [] }
        return arr
    }

    static func frame(_ el: AXUIElement) -> CGRect? {
        var position: CFTypeRef?
        var size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &size) == .success,
              let pv = position, let sv = size,
              CFGetTypeID(pv) == AXValueGetTypeID(), CFGetTypeID(sv) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        var s = CGSize.zero
        guard AXValueGetValue(pv as! AXValue, .cgPoint, &p), AXValueGetValue(sv as! AXValue, .cgSize, &s) else { return nil }
        return CGRect(origin: p, size: s)
    }

    static func name(_ el: AXUIElement, role: String) -> String {
        for attr in [kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue", kAXHelpAttribute] {
            if let s = string(el, attr), !s.trimmingCharacters(in: .whitespaces).isEmpty { return s }
        }
        // A secure field's value is the password: never read it.
        if role != "AXSecureTextField", let s = string(el, kAXValueAttribute), !s.isEmpty { return s }
        if let title = element(el, kAXTitleUIElementAttribute), let s = string(title, kAXValueAttribute) { return s }
        return ""
    }

    /// Roles whose value is worth listing next to the name (text in a field, a checkbox state, a slider level).
    static let valued: Set<String> = [
        "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXCheckBox", "AXRadioButton", "AXSlider",
        "AXPopUpButton", "AXIncrementor",
    ]

    /// An element's value as short text (strings and numbers only).
    static func valueText(_ el: AXUIElement) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXValueAttribute as CFString, &v) == .success, let v else { return nil }
        if let s = v as? String { return s.isEmpty ? nil : String(s.prefix(200)) }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    static func info(_ el: AXUIElement, id: Int, inDialog: Bool) -> ElementInfo? {
        guard let role = string(el, kAXRoleAttribute), let f = frame(el), f.width > 0, f.height > 0 else { return nil }
        let subrole = string(el, kAXSubroleAttribute)
        let secure = role == "AXSecureTextField" || subrole == "AXSecureTextField"
        // A secure field's value is the password: never read it.
        let value = !secure && valued.contains(role) ? valueText(el) : nil
        return ElementInfo(id: id, role: role, subrole: subrole, name: name(el, role: role),
                           centerX: Double(f.midX), centerY: Double(f.midY),
                           isSecure: secure,
                           inDialog: inDialog, isEnabled: bool(el, kAXEnabledAttribute) ?? true, value: value)
    }

    /// Text selected in the focused element; nothing from password fields.
    func selectedText() -> String? {
        guard let el = Self.element(app, kAXFocusedUIElementAttribute),
              let role = Self.string(el, kAXRoleAttribute), role != "AXSecureTextField",
              Self.string(el, kAXSubroleAttribute) != "AXSecureTextField",
              let text = Self.string(el, kAXSelectedTextAttribute),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return String(text.prefix(1000))
    }

    static let browsers: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome", "com.google.Chrome.canary",
        "com.microsoft.edgemac", "com.brave.Browser", "company.thebrowser.Browser", "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera", "org.chromium.Chromium", "org.mozilla.firefox",
    ]

    /// A URL attribute as text (AXURL is a CFURL; AXDocument is a string).
    static func urlText(_ el: AXUIElement, _ attr: String) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success, let v else { return nil }
        if let u = v as? NSURL { return u.absoluteString }
        if let s = v as? String, !s.isEmpty { return s }
        return nil
    }

    /// The page URL of a browser window (its web area's AXURL, else the address bar's text), or the
    /// focused window's AXDocument for other apps.
    func documentURL(bundleID: String?) -> String? {
        guard let window = Self.element(app, kAXFocusedWindowAttribute) ?? Self.element(app, kAXMainWindowAttribute) else {
            return nil
        }
        if let doc = Self.urlText(window, "AXDocument") { return doc }
        guard let bundleID, Self.browsers.contains(bundleID) else { return nil }
        var queue: [AXUIElement] = [window]
        var head = 0
        var addressBar: String?
        while head < queue.count, head < 800 {
            let el = queue[head]
            head += 1
            let role = Self.string(el, kAXRoleAttribute) ?? ""
            if role == "AXWebArea" {
                if let u = Self.urlText(el, "AXURL") { return u }
                continue  // the page itself holds no address bar
            }
            if addressBar == nil, role == "AXTextField" {
                let label = [Self.string(el, kAXDescriptionAttribute), Self.string(el, "AXIdentifier"),
                             Self.string(el, kAXTitleAttribute)].compactMap { $0 }.joined(separator: " ").lowercased()
                if label.contains("address") || label.contains("smart search") || label.contains("url") {
                    addressBar = Self.valueText(el)
                }
            }
            queue.append(contentsOf: Self.children(el))
        }
        return addressBar
    }

    /// Frame of the focused element when it is a password field.
    func focusedSecureFrame() -> CGRect? {
        guard let el = Self.element(app, kAXFocusedUIElementAttribute),
              let role = Self.string(el, kAXRoleAttribute) else { return nil }
        guard role == "AXSecureTextField" || Self.string(el, kAXSubroleAttribute) == "AXSecureTextField" else { return nil }
        return Self.frame(el)
    }

    /// Title of the focused (or main) window.
    func windowTitle() -> String? {
        guard let window = Self.element(app, kAXFocusedWindowAttribute) ?? Self.element(app, kAXMainWindowAttribute),
              let title = Self.string(window, kAXTitleAttribute),
              !title.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return title
    }

    func focusedElement() -> ElementInfo? {
        guard let el = Self.element(app, kAXFocusedUIElementAttribute) else { return nil }
        return Self.info(el, id: 0, inDialog: false)
    }

    /// Breadth-first walk of the focused window (and any open sheet), actionable on-screen elements only.
    func elements(limit: Int) -> ([ElementInfo], [Int: AXUIElement], Bool) {
        guard let window = Self.element(app, kAXFocusedWindowAttribute) ?? Self.element(app, kAXMainWindowAttribute) else {
            return ([], [:], false)
        }
        let windowIsDialog = ["AXDialog", "AXSystemDialog", "AXSheet"].contains(Self.string(window, kAXSubroleAttribute) ?? "")
        var queue: [(AXUIElement, Bool, Int)] = [(window, windowIsDialog, 0)]
        var out: [ElementInfo] = []
        var table: [Int: AXUIElement] = [:]
        // Readable text (labels, headings, page text) so questions about the window rarely need a screenshot.
        var texts: [(AXUIElement, ElementInfo)] = []
        let textBudget = min(40, limit / 3)
        var visited = 0
        var truncated = false
        var head = 0
        while head < queue.count {
            let (el, inDialog, depth) = queue[head]
            head += 1
            visited += 1
            if visited > 3000 || depth > 30 { truncated = true; break }
            let role = Self.string(el, kAXRoleAttribute) ?? ""
            let dialog = inDialog || role == "AXSheet" || Self.string(el, kAXSubroleAttribute) == "AXDialog"
            if Self.actionable.contains(role), let info = Self.info(el, id: out.count + 1, inDialog: dialog),
               screen.contains(x: info.centerX, y: info.centerY), info.isEnabled || role == "AXTextField" {
                if out.count >= limit { truncated = true; break }
                out.append(info)
                table[info.id] = el
            } else if role == "AXStaticText", texts.count < textBudget,
                      let info = Self.info(el, id: 0, inDialog: dialog),
                      !info.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      screen.contains(x: info.centerX, y: info.centerY) {
                texts.append((el, info))
            }
            for child in Self.children(el) { queue.append((child, dialog, depth + 1)) }
        }
        for (el, text) in texts where out.count < limit {
            var info = text
            info.id = out.count + 1
            out.append(info)
            table[info.id] = el
        }
        // Sheets and dialogs sit on top: list them first so the model prefers them.
        let ordered = out.filter(\.inDialog) + out.filter { !$0.inDialog }
        return (ordered, table, truncated)
    }

    /// The named element under a point (walking up a few parents for a button's label).
    static func element(atX x: Double, y: Double) -> ElementInfo? {
        let system = AXUIElementCreateSystemWide()
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(x), Float(y), &hit) == .success, var el = hit else { return nil }
        let first = Self.info(el, id: 0, inDialog: false)
        for _ in 0..<4 {
            if let found = Self.info(el, id: 0, inDialog: false), !found.name.isEmpty,
               actionable.contains(found.role) || found.role == "AXStaticText" || found.role == "AXImage" {
                return found
            }
            guard let parent = Self.element(el, kAXParentAttribute) else { break }
            el = parent
        }
        return first
    }

    static func press(_ el: AXUIElement) -> Bool {
        AXUIElementPerformAction(el, kAXPressAction as CFString) == .success
    }

    static func focus(_ el: AXUIElement) -> Bool {
        AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
    }
}
