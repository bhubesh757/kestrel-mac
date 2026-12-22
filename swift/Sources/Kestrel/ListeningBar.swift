import AppKit
import Combine
import SwiftUI

/// A small pill at the top centre of the screen (under the menu bar / notch) shown while Kestrel
/// is listening: push-to-talk or hands-free. It never takes clicks or focus.
@MainActor
final class ListeningBarController {
    static let width: CGFloat = 440
    static let height: CGFloat = 52

    private var panel: NSPanel?
    private var cancellables = Set<AnyCancellable>()
    private var visible = false

    /// Starts following the voice state. Call once.
    func attach(speech: SpeechInput, listener: HandsFreeListener, enabled: AnyPublisher<Bool, Never>) {
        cancellables.removeAll()
        Publishers.CombineLatest4(speech.$isListening, listener.$isEnabled, listener.$isHearing, enabled)
            .map { pushToTalk, handsFree, _, on in on && (pushToTalk || handsFree) }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self, weak speech, weak listener] show in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if show, let speech, let listener {
                        self.show(speech: speech, listener: listener)
                    } else {
                        self.hide()
                    }
                }
            }
            .store(in: &cancellables)
    }

    private func show(speech: SpeechInput, listener: HandsFreeListener) {
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: Self.height),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isFloatingPanel = true
            p.level = .statusBar
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.ignoresMouseEvents = true
            p.alphaValue = 0
            p.contentView = NSHostingView(rootView: ListeningBarView(speech: speech, listener: listener))
            panel = p
        }
        guard let p = panel else { return }
        place(p)
        let wasVisible = visible
        visible = true
        if !wasVisible { p.alphaValue = 0 }
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            p.animator().alphaValue = 1
        }
    }

    private func hide() {
        guard visible, let p = panel else { return }
        visible = false
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            p.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.visible else { return }
                self.panel?.orderOut(nil)
            }
        })
    }

    /// Centred horizontally on the main screen, its top just under the menu bar.
    private func place(_ p: NSPanel) {
        guard let screen = NSScreen.main else { return }
        let vf = screen.visibleFrame
        let x = screen.frame.midX - Self.width / 2
        let y = vf.maxY - Self.height - 6
        p.setFrame(NSRect(x: x, y: y, width: Self.width, height: Self.height), display: true)
    }
}

struct ListeningBarView: View {
    @ObservedObject var speech: SpeechInput
    @ObservedObject var listener: HandsFreeListener
    @State private var pulse = false

    private var pushToTalk: Bool { speech.isListening }

    private var label: String {
        let heard = (pushToTalk ? speech.transcript : listener.transcript)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !heard.isEmpty { return "\u{201C}\(heard)\u{201D}" }
        if pushToTalk || listener.isHearing { return "Listening\u{2026}" }
        return "Hands-free \u{00B7} say a task"
    }

    /// Red while capturing speech, green while hands-free waits for it.
    private var dotColor: Color { pushToTalk || listener.isHearing ? .red : .green }

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(dotColor.opacity(0.25))
                    .frame(width: 26, height: 26)
                    .scaleEffect(pulse ? 1.15 : 0.85)
                Image(systemName: "mic.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(dotColor)
            }
            .animation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: pulse)

            if !pushToTalk {
                LevelMeter(level: listener.level, active: listener.isHearing)
            }

            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.head)
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(.ultraThinMaterial, in: Capsule())
        .background(Capsule().fill(Color.black.opacity(0.35)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: ListeningBarController.width - 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 4)
        .onAppear { pulse = true }
    }
}
