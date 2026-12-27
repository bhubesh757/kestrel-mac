import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import KestrelCore
import SwiftUI

/// ⌃⌥T: actions on the text selected in any app (summarize, explain, translate, fix grammar, shorten,
/// draft a reply). One text-only model call per action: no screenshot, no agent loop.
@MainActor
final class TextActionsController {
    static let width: CGFloat = 380
    static let height: CGFloat = 340

    final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
    }

    private let model = TextActionsModel()
    private var panel: Panel?
    private weak var state: AppState?
    private var task: Task<Void, Never>?
    private var sourceApp: NSRunningApplication?
    private var clickMonitor: Any?
    private var keyMonitor: Any?
    private var reading = false

    /// Reads the selection in the frontmost app and shows the actions next to the mouse.
    func show(state: AppState) {
        self.state = state
        guard !reading else { return }
        reading = true
        let front = NSWorkspace.shared.frontmostApplication
        sourceApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        let mouse = NSEvent.mouseLocation
        Task { [weak self] in
            let selection = await SelectionReader.read()
            guard let self else { return }
            self.reading = false
            self.task?.cancel()
            self.model.result = ""
            self.model.copied = false
            switch selection {
            case .secure:
                self.model.selected = ""
                self.model.phase = .message("Kestrel doesn't read password fields.")
            case .empty:
                self.model.selected = ""
                self.model.phase = .message("Select some text in any app, then press ⌃⌥T.")
            case .text(let text):
                self.model.selected = text
                self.model.phase = .choose
            }
            self.present(at: mouse)
        }
    }

    func hide() {
        task?.cancel()
        task = nil
        removeMonitors()
        panel?.orderOut(nil)
    }

    // MARK: Actions

    private func run(_ action: TextAction) {
        guard let state else { return }
        guard let planner = state.makeTextPlanner() else {
            model.phase = .failed("Add your \(state.provider.serviceName) API key in Settings (⌘,) first.")
            return
        }
        let text = model.selected
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        task?.cancel()
        model.result = ""
        model.copied = false
        model.phase = .working(action)
        let system = TextActionPrompts.system(for: action)
        let turns = [ChatTurn(role: .user, text: TextActionPrompts.userMessage(action, text: text))]
        task = Task { [weak self] in
            do {
                for try await chunk in planner.stream(system: system, turns: turns) {
                    guard let self else { return }
                    self.model.result += chunk
                }
                guard let self, !Task.isCancelled else { return }
                self.model.result = TextActionPrompts.cleanResult(self.model.result)
                self.model.phase = self.model.result.isEmpty ? .failed("The model sent an empty reply. Try again.") : .done(action)
            } catch {
                guard let self, !Task.isCancelled, !(error is CancellationError) else { return }
                self.model.phase = .failed(error.localizedDescription)
            }
        }
    }

    private func copyResult() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(model.result, forType: .string)
        model.copied = true
    }

    /// Pastes the result over the selection in the app it came from, then puts the clipboard back.
    private func replaceSelection() {
        let text = model.result
        guard !text.isEmpty else { return }
        let app = sourceApp
        hide()
        Task {
            if let app, !app.isTerminated, NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier {
                app.activate()
                try? await Task.sleep(nanoseconds: 250_000_000)
            } else {
                try? await Task.sleep(nanoseconds: 80_000_000)
            }
            let saved = ClipboardSnapshot.take()
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
            SelectionReader.postCommandKey(kVK_ANSI_V)
            // Give the app time to read the clipboard before restoring it.
            try? await Task.sleep(nanoseconds: 500_000_000)
            saved.restore()
        }
    }

    /// Puts the text and the result into the chat box so the user can ask more.
    private func askFollowUp() {
        guard let state, case .done(let action) = model.phase else { return }
        state.draft = TextActionPrompts.followUp(action, text: model.selected, result: model.result)
        hide()
        NSApp.activate(ignoringOtherApps: true)
        state.mainWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: Panel

    private func present(at mouse: NSPoint) {
        if panel == nil {
            let p = Panel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: Self.height),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isFloatingPanel = true
            p.level = .floating
            p.hidesOnDeactivate = false
            // Clicking a button must not take the keyboard from the app whose text is selected.
            p.becomesKeyOnlyIfNeeded = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            let view = TextActionsView(model: model,
                                       onAction: { [weak self] in self?.run($0) },
                                       onCopy: { [weak self] in self?.copyResult() },
                                       onReplace: { [weak self] in self?.replaceSelection() },
                                       onFollowUp: { [weak self] in self?.askFollowUp() },
                                       onBack: { [weak self] in
                                           self?.task?.cancel()
                                           self?.model.phase = .choose
                                       },
                                       onClose: { [weak self] in self?.hide() })
            let hosting = NSHostingView(rootView: view)
            hosting.sizingOptions = []
            p.contentView = hosting
            panel = p
        }
        guard let p = panel else { return }
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var x = mouse.x + 12
        var y = mouse.y - Self.height - 12
        x = min(max(x, vf.minX + 8), vf.maxX - Self.width - 8)
        if y < vf.minY + 8 { y = min(mouse.y + 12, vf.maxY - Self.height - 8) }
        p.setFrame(NSRect(x: x, y: y, width: Self.width, height: Self.height), display: true)
        p.orderFrontRegardless()
        installMonitors()
    }

    private func installMonitors() {
        removeMonitors()
        // A click in another app closes the panel; clicks on the panel itself don't reach a global monitor.
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
        // Esc closes it (the panel usually isn't key, so watch globally).
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == UInt16(kVK_Escape) else { return }
            MainActor.assumeIsolated { self?.hide() }
        }
    }

    private func removeMonitors() {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        clickMonitor = nil
        keyMonitor = nil
    }

    deinit {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }
}

@MainActor
final class TextActionsModel: ObservableObject {
    enum Phase: Equatable {
        case choose
        case working(TextAction)
        case done(TextAction)
        case failed(String)
        case message(String)
    }

    @Published var phase: Phase = .choose
    @Published var selected = ""
    @Published var result = ""
    @Published var copied = false
}

// MARK: - Reading the selection

enum SelectionReader {
    enum Selection: Sendable {
        case text(String)
        case secure
        case empty
    }

    /// The selected text: through Accessibility first, else a synthetic ⌘C (the clipboard is put back).
    /// Never reads a password field.
    @MainActor
    static func read() async -> Selection {
        let element = focusedElement()
        if let element, isSecure(element) { return .secure }
        if let element, let text = string(element, kAXSelectedTextAttribute),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .text(text)
        }
        // The hotkey's ⌃⌥ may still be held; a ⌘C mixed with them would not copy.
        for _ in 0..<12 {
            let flags = CGEventSource.flagsState(.hidSystemState)
            if !flags.contains(.maskControl) && !flags.contains(.maskAlternate) { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        let pb = NSPasteboard.general
        let saved = ClipboardSnapshot.take()
        let before = pb.changeCount
        postCommandKey(kVK_ANSI_C)
        var copied: String?
        for _ in 0..<12 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            if pb.changeCount != before {
                copied = pb.string(forType: .string)
                break
            }
        }
        if pb.changeCount != before { saved.restore() }
        guard let copied, !copied.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .empty }
        return .text(copied)
    }

    static func focusedElement() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.5)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    static func isSecure(_ element: AXUIElement) -> Bool {
        let secure = kAXSecureTextFieldSubrole as String  // "AXSecureTextField"
        return string(element, kAXRoleAttribute) == secure || string(element, kAXSubroleAttribute) == secure
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    /// Presses ⌘ plus a key, tagged as Kestrel's own event (see `TakeoverMonitor.syntheticTag`).
    static func postCommandKey(_ keyCode: Int) {
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: down)
            event?.flags = .maskCommand
            event?.setIntegerValueField(.eventSourceUserData, value: TakeoverMonitor.syntheticTag)
            event?.post(tap: .cghidEventTap)
        }
    }
}

/// Everything on the clipboard (every item, every type), so it can be put back.
struct ClipboardSnapshot {
    private let items: [[(NSPasteboard.PasteboardType, Data)]]

    static func take() -> ClipboardSnapshot {
        let items = (NSPasteboard.general.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
        return ClipboardSnapshot(items: items)
    }

    func restore() {
        let pb = NSPasteboard.general
        pb.clearContents()
        let objects: [NSPasteboardItem] = items.map { pairs in
            let item = NSPasteboardItem()
            for (type, data) in pairs { item.setData(data, forType: type) }
            return item
        }
        if !objects.isEmpty { pb.writeObjects(objects) }
    }
}

// MARK: - View

struct TextActionsView: View {
    @ObservedObject var model: TextActionsModel
    let onAction: (TextAction) -> Void
    let onCopy: () -> Void
    let onReplace: () -> Void
    let onFollowUp: () -> Void
    let onBack: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            switch model.phase {
            case .choose:
                choose
            case .working(let action), .done(let action):
                resultView(action)
            case .failed(let message):
                note(message, systemImage: "exclamationmark.triangle.fill", tint: .orange, back: !model.selected.isEmpty)
            case .message(let message):
                note(message, systemImage: "text.cursor", tint: .secondary, back: false)
            }
        }
        .padding(14)
        .frame(width: TextActionsController.width, height: TextActionsController.height, alignment: .topLeading)
        .glassCard(radius: KTheme.radiusLarge, material: .regularMaterial, shadow: false)
    }

    private var header: some View {
        HStack(spacing: 8) {
            KestrelAvatar(size: 20)
            Text("Text actions").font(.headline)
            Spacer()
            Button(action: onClose) { Image(systemName: "xmark") }
                .buttonStyle(CircleIconButtonStyle(size: 22, tint: .secondary))
                .help("Close (Esc)")
        }
    }

    private var choose: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.selected.trimmingCharacters(in: .whitespacesAndNewlines))
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: KTheme.radiusSmall).fill(Color.primary.opacity(0.05)))
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(TextAction.allCases) { action in
                    Button { onAction(action) } label: {
                        Label(action.title, systemImage: action.systemImage)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(PillButtonStyle(tint: .primary))
                }
            }
        }
    }

    private func resultView(_ action: TextAction) -> some View {
        let working: Bool
        if case .working = model.phase { working = true } else { working = false }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Chip(text: action.title, systemImage: action.systemImage, tint: KTheme.pink)
                if working { ThinkingDots(size: 5) }
                Spacer()
            }
            ScrollView {
                Text(model.result.isEmpty ? " " : model.result)
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
            HStack(spacing: 8) {
                Button("Back", action: onBack).buttonStyle(PillButtonStyle(tint: .secondary))
                Spacer()
                Button(model.copied ? "Copied" : "Copy", action: onCopy)
                    .buttonStyle(PillButtonStyle(tint: .primary))
                    .disabled(working)
                Button("Ask follow-up", action: onFollowUp)
                    .buttonStyle(PillButtonStyle(tint: .primary))
                    .disabled(working)
                Button("Replace", action: onReplace)
                    .buttonStyle(PillButtonStyle(tint: KTheme.pink, prominent: true))
                    .disabled(working)
                    .help("Paste over the selected text")
            }
        }
    }

    private func note(_ text: String, systemImage: String, tint: Color, back: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(text, systemImage: systemImage)
                .foregroundStyle(tint)
                .fixedSize(horizontal: false, vertical: true)
            if back {
                Button("Back", action: onBack).buttonStyle(PillButtonStyle(tint: .secondary))
            }
            Spacer()
        }
    }
}
