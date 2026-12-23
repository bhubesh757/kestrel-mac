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

/// A Dynamic Island–style black capsule: mic, live waveform and the transcript, growing when words arrive.
struct ListeningBarView: View {
    @ObservedObject var speech: SpeechInput
    @ObservedObject var listener: HandsFreeListener

    private var pushToTalk: Bool { speech.isListening }

    private var heard: String {
        (pushToTalk ? speech.transcript : listener.transcript).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True while speech is being captured (not just waiting for it).
    private var capturing: Bool { pushToTalk || listener.isHearing }

    private var label: String {
        if !heard.isEmpty { return "\u{201C}\(heard)\u{201D}" }
        if capturing { return "Listening\u{2026}" }
        return "Hands-free \u{00B7} say a task"
    }

    /// Red while capturing speech, green while hands-free waits for it.
    private var dotColor: Color { capturing ? .red : .green }

    private var expanded: Bool { !heard.isEmpty }

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                if capturing { PulseRing(color: dotColor) }
                Circle().fill(dotColor.opacity(0.22))
                Image(systemName: "mic.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(dotColor)
            }
            .frame(width: 22, height: 22)

            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.white.opacity(expanded ? 1 : 0.85))
                .lineLimit(1)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentTransition(.opacity)

            WaveformBars(level: pushToTalk ? 0.05 : listener.level, active: capturing, bars: 6,
                         color: capturing ? Color(red: 1, green: 0.42, blue: 0.42) : Color.green, maxHeight: 16)
        }
        .padding(.horizontal, 12)
        .frame(width: expanded ? ListeningBarController.width - 20 : 270, height: 36)
        .background(Capsule().fill(Color.black))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
        .animation(.spring(response: 0.42, dampingFraction: 0.72), value: expanded)
        .animation(.easeOut(duration: 0.2), value: capturing)
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 4)
    }
}
