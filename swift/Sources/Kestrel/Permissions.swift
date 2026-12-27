import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import Speech

/// The four macOS permissions Kestrel uses, with first-run prompts. Checks only preflight
/// (AXIsProcessTrusted, CGPreflightScreenCaptureAccess): nothing here captures the screen or shows an indicator.
@MainActor
final class Permissions: ObservableObject {
    enum Kind: String, CaseIterable, Identifiable {
        case accessibility = "Accessibility"
        case screen = "Screen Recording"
        case microphone = "Microphone"
        case speech = "Speech Recognition"
        var id: String { rawValue }

        var why: String {
            switch self {
            case .accessibility: return "Click, type and read buttons in other apps."
            case .screen: return "Optional: a screenshot when the element list isn't enough."
            case .microphone: return "Hear you while you hold ⌃⌥Space."
            case .speech: return "Turn your voice into text on this Mac."
            }
        }

        var settingsURL: URL? {
            let anchor: String
            switch self {
            case .accessibility: anchor = "Privacy_Accessibility"
            case .screen: anchor = "Privacy_ScreenCapture"
            case .microphone: anchor = "Privacy_Microphone"
            case .speech: anchor = "Privacy_SpeechRecognition"
            }
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")
        }

        /// Screen Recording is optional: Kestrel reads the screen through Accessibility and captures only on
        /// demand, falling back to the element list when it can't.
        var required: Bool { self == .accessibility }
    }

    @Published private(set) var granted: [Kind: Bool] = [:]

    static var hasUsageDescriptions: Bool {
        Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil
            && Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil
    }

    var allRequiredGranted: Bool { Kind.allCases.filter(\.required).allSatisfy { granted[$0] == true } }

    func refresh() {
        granted[.accessibility] = AXIsProcessTrusted()
        granted[.screen] = CGPreflightScreenCaptureAccess()
        granted[.microphone] = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        granted[.speech] = SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    func request(_ kind: Kind) {
        switch kind {
        case .accessibility:
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            if !AXIsProcessTrustedWithOptions(opts), let url = kind.settingsURL { NSWorkspace.shared.open(url) }
        case .screen:
            if !CGRequestScreenCaptureAccess(), let url = kind.settingsURL { NSWorkspace.shared.open(url) }
        case .microphone:
            guard Self.hasUsageDescriptions else { return }
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                Task {
                    _ = await AVCaptureDevice.requestAccess(for: .audio)
                    refresh()
                }
            } else if let url = kind.settingsURL {
                NSWorkspace.shared.open(url)
            }
        case .speech:
            guard Self.hasUsageDescriptions else { return }
            if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
                Task {
                    _ = await Self.requestSpeech()
                    refresh()
                }
            } else if let url = kind.settingsURL {
                NSWorkspace.shared.open(url)
            }
        }
        refresh()
    }

    nonisolated private static func requestSpeech() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0) }
        }
    }
}
