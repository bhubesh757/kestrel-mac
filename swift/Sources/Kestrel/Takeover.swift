import AppKit
import CoreGraphics
import Foundation

/// Esc handling: once clears Kestrel's drawings, twice within a second stops the agent.
@MainActor
final class EscapeMonitor {
    var onSingle: (() -> Void)?
    var onDouble: (() -> Void)?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var last: Date?

    func install() {
        guard globalMonitor == nil else { return }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return }
            Task { @MainActor [weak self] in self?.pressed() }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                Task { @MainActor [weak self] in self?.pressed() }
            }
            return event
        }
    }

    func pressed() {
        let now = Date()
        onSingle?()
        if let l = last, now.timeIntervalSince(l) <= 1.0 {
            last = nil
            onDouble?()
        } else {
            last = now
        }
    }
}

/// Detects the user grabbing the mouse or keyboard while the agent runs. Kestrel's own synthetic events carry
/// `syntheticTag` in their source user data (set in Input.swift) and are ignored. Needs the Input Monitoring
/// permission; without it `start()` returns false and takeover detection is simply off.
final class TakeoverMonitor: @unchecked Sendable {
    static let syntheticTag: Int64 = 0x4B53544C

    /// Physical pointer travel (points) that counts as taking over.
    private let threshold = 8.0
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var moved = 0.0
    private var lastMove = Date.distantPast
    private var fired = false
    private let onTakeover: @Sendable () -> Void
    /// Set while Kestrel shows its own confirmation dialog, where the user's clicks are expected.
    var suspended = false

    init(onTakeover: @escaping @Sendable () -> Void) {
        self.onTakeover = onTakeover
    }

    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        let types: [CGEventType] = [.mouseMoved, .leftMouseDragged, .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
        var mask: CGEventMask = 0
        for t in types { mask |= (CGEventMask(1) << CGEventMask(t.rawValue)) }
        let callback: CGEventTapCallBack = { _, type, event, info in
            if let info {
                Unmanaged<TakeoverMonitor>.fromOpaque(info).takeUnretainedValue().handle(type, event)
            }
            return Unmanaged.passUnretained(event)
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                           eventsOfInterest: mask, callback: callback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        tap = port
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        source = src
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        moved = 0
        fired = false
        return true
    }

    /// Watch again after a takeover was reported (the user resumed the task).
    func rearm() {
        moved = 0
        lastMove = .distantPast
        fired = false
    }

    func stop() {
        if let src = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes) }
        if let port = tap {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        tap = nil
        source = nil
    }

    // Runs on the main run loop.
    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port = tap { CGEvent.tapEnable(tap: port, enable: true) }
            return
        }
        if suspended || fired { return }
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticTag { return }
        switch type {
        case .mouseMoved, .leftMouseDragged:
            let now = Date()
            if now.timeIntervalSince(lastMove) > 0.5 { moved = 0 }  // idle jitter doesn't add up
            lastMove = now
            moved += hypot(event.getDoubleValueField(.mouseEventDeltaX), event.getDoubleValueField(.mouseEventDeltaY))
            if moved > threshold { fire() }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            // A click on Kestrel's own HUD (its Stop button) is not a takeover.
            let onOwnWindow = MainActor.assumeIsolated {
                let p = NSEvent.mouseLocation
                return NSApp.windows.contains { $0.isVisible && !$0.ignoresMouseEvents && $0.frame.contains(p) }
            }
            if !onOwnWindow { fire() }
        case .keyDown:
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            if code == 53 { return }  // Esc has its own meaning
            if code == 49, event.flags.contains(.maskControl) { return }  // the Kestrel hotkeys
            fire()
        default:
            break
        }
    }

    private func fire() {
        fired = true
        onTakeover()
    }
}
