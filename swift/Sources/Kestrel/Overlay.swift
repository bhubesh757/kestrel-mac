import AppKit
import Foundation

/// One thing Kestrel has drawn on the screen. Coordinates are global screen points, origin top-left.
struct OverlayMark: Equatable {
    enum Kind: Equatable {
        case point(CGPoint)
        case box(CGRect)
        case arrow(CGPoint, CGPoint)
    }
    var kind: Kind
    var label: String
}

/// The transparent, click-through layer that shows Kestrel's cursor and its drawings.
@MainActor
final class OverlayController {
    static let shared = OverlayController()

    /// Base length of the cursor glide before an action (scaled by distance). Set from the action-speed setting.
    var glideSeconds: Double = 0.5

    private var window: NSWindow?
    private var view: OverlayView?
    private var runActive = false

    private init() {}

    private func ensureWindow() -> OverlayView? {
        guard let screen = NSScreen.screens.first ?? NSScreen.main else { return nil }
        if window == nil {
            let w = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.ignoresMouseEvents = true
            w.level = .screenSaver
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            let v = OverlayView(frame: NSRect(origin: .zero, size: screen.frame.size))
            v.autoresizingMask = [.width, .height]
            w.contentView = v
            window = w
            view = v
        }
        // The primary display can change (docking, resolution); follow it.
        if let w = window, w.frame != screen.frame {
            w.setFrame(screen.frame, display: false)
        }
        return view
    }

    private func show() {
        guard ensureWindow() != nil else { return }
        window?.orderFrontRegardless()
    }

    private func hideIfIdle() {
        guard let v = view, !runActive, v.marks.isEmpty else { return }
        v.cursor = nil
        window?.orderOut(nil)
    }

    /// A task started: forget old drawings and show Kestrel's cursor where the real pointer is.
    func beginRun(cursor: CGPoint?) {
        guard let v = ensureWindow() else { return }
        runActive = true
        v.marks = []
        v.cursor = cursor
        v.needsDisplay = true
        show()
    }

    /// The task ended: the cursor goes away, drawings stay until Esc or `clear`.
    func endRun() {
        runActive = false
        view?.cursor = nil
        view?.needsDisplay = true
        hideIfIdle()
    }

    func clear() {
        guard let v = view else { return }
        v.marks = []
        v.needsDisplay = true
        hideIfIdle()
    }

    func add(_ mark: OverlayMark) {
        guard let v = ensureWindow() else { return }
        v.marks.append(mark)
        if v.marks.count > 24 { v.marks.removeFirst(v.marks.count - 24) }
        v.needsDisplay = true
        show()
    }

    /// Moves Kestrel's cursor to a screen point with an eased glide. `from` seeds the start when the cursor isn't shown yet.
    func glide(to target: CGPoint, from: CGPoint? = nil) async {
        guard let v = ensureWindow() else { return }
        if !runActive || window?.isVisible != true { show() }
        let start = v.cursor ?? from ?? target
        v.cursor = start
        let distance = hypot(target.x - start.x, target.y - start.y)
        let duration = glideSeconds * min(1.0, max(0.35, distance / 800.0))
        guard duration > 0.02, distance > 1 else {
            v.cursor = target
            v.needsDisplay = true
            return
        }
        let began = Date()
        while !Task.isCancelled {
            let t = min(1.0, Date().timeIntervalSince(began) / duration)
            let e = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2  // ease in-out quad
            v.cursor = CGPoint(x: start.x + (target.x - start.x) * e, y: start.y + (target.y - start.y) * e)
            v.needsDisplay = true
            if t >= 1 { break }
            try? await Task.sleep(nanoseconds: 16_000_000)
        }
        v.cursor = target
        v.needsDisplay = true
    }
}

/// Draws the cursor, boxes, arrows and labels. Flipped so view coordinates equal screen points.
final class OverlayView: NSView {
    var cursor: CGPoint?
    var marks: [OverlayMark] = []

    // Kestrel pink, matching the app theme (KTheme.pink).
    private let accent = NSColor(calibratedRed: 0.96, green: 0.27, blue: 0.52, alpha: 1)
    private let guideColor = NSColor(calibratedRed: 1.0, green: 0.62, blue: 0.10, alpha: 1)

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        for mark in marks { draw(mark) }
        if let c = cursor { drawCursor(at: c) }
    }

    private func draw(_ mark: OverlayMark) {
        switch mark.kind {
        case .point(let p):
            glow(guideColor, radius: 14) {
                guideColor.withAlphaComponent(0.25).setFill()
                NSBezierPath(ovalIn: NSRect(x: p.x - 20, y: p.y - 20, width: 40, height: 40)).fill()
                guideColor.setStroke()
                let ring = NSBezierPath(ovalIn: NSRect(x: p.x - 20, y: p.y - 20, width: 40, height: 40))
                ring.lineWidth = 3
                ring.stroke()
                guideColor.setFill()
                NSBezierPath(ovalIn: NSRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)).fill()
            }
            label(mark.label, near: CGPoint(x: p.x + 26, y: p.y - 10), color: guideColor)
        case .box(let r):
            glow(guideColor, radius: 10) {
                let path = NSBezierPath(roundedRect: r.insetBy(dx: -3, dy: -3), xRadius: 6, yRadius: 6)
                path.lineWidth = 3
                guideColor.setStroke()
                path.stroke()
            }
            let above = r.minY > 34
            label(mark.label, near: CGPoint(x: r.minX, y: above ? r.minY - 30 : r.maxY + 6), color: guideColor)
        case .arrow(let a, let b):
            glow(guideColor, radius: 10) {
                let angle = atan2(b.y - a.y, b.x - a.x)
                let head: CGFloat = 16
                let line = NSBezierPath()
                line.move(to: a)
                line.line(to: CGPoint(x: b.x - cos(angle) * head * 0.6, y: b.y - sin(angle) * head * 0.6))
                line.lineWidth = 4
                line.lineCapStyle = .round
                guideColor.setStroke()
                line.stroke()
                let tri = NSBezierPath()
                tri.move(to: b)
                tri.line(to: CGPoint(x: b.x - cos(angle - 0.45) * head, y: b.y - sin(angle - 0.45) * head))
                tri.line(to: CGPoint(x: b.x - cos(angle + 0.45) * head, y: b.y - sin(angle + 0.45) * head))
                tri.close()
                guideColor.setFill()
                tri.fill()
            }
            label(mark.label, near: CGPoint(x: a.x + 8, y: a.y - 30), color: guideColor)
        }
    }

    /// Kestrel's own pointer: a blue arrow with a white edge and a soft glow, unlike the system cursor.
    private func drawCursor(at p: CGPoint) {
        glow(accent, radius: 16) {
            let path = NSBezierPath()
            path.move(to: p)
            path.line(to: CGPoint(x: p.x, y: p.y + 20))
            path.line(to: CGPoint(x: p.x + 5, y: p.y + 15))
            path.line(to: CGPoint(x: p.x + 9, y: p.y + 23))
            path.line(to: CGPoint(x: p.x + 12.5, y: p.y + 21.5))
            path.line(to: CGPoint(x: p.x + 8.5, y: p.y + 14))
            path.line(to: CGPoint(x: p.x + 15, y: p.y + 14))
            path.close()
            accent.setFill()
            path.fill()
            NSColor.white.setStroke()
            path.lineWidth = 1.6
            path.lineJoinStyle = .round
            path.stroke()
        }
    }

    private func glow(_ color: NSColor, radius: CGFloat, _ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = color.withAlphaComponent(0.85)
        shadow.shadowBlurRadius = radius
        shadow.shadowOffset = .zero
        shadow.set()
        body()
        NSGraphicsContext.restoreGraphicsState()
    }

    private func label(_ text: String, near origin: CGPoint, color: NSColor) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let str = NSAttributedString(string: clean, attributes: attrs)
        let size = str.size()
        var rect = NSRect(x: origin.x, y: origin.y, width: size.width + 18, height: size.height + 8)
        rect.origin.x = max(6, min(rect.origin.x, bounds.width - rect.width - 6))
        rect.origin.y = max(6, min(rect.origin.y, bounds.height - rect.height - 6))
        color.withAlphaComponent(0.95).setFill()
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
        str.draw(at: NSPoint(x: rect.minX + 9, y: rect.minY + 4))
    }
}
