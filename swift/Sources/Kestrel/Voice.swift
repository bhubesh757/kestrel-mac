import AVFoundation
import Carbon.HIToolbox
import Foundation
import Speech

/// Push-to-talk speech input with Apple's Speech framework (on-device when the Mac supports it).
@MainActor
final class SpeechInput: ObservableObject {
    @Published private(set) var isListening = false
    @Published private(set) var transcript = ""

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var recognizer: SFSpeechRecognizer?

    /// Starts listening. Returns an error message if it can't.
    func start(localeID: String) -> String? {
        guard !isListening else { return nil }
        guard Permissions.hasUsageDescriptions else {
            return "Voice needs the built Kestrel.app (run scripts/build_app.sh), not a bare binary."
        }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            return "Allow Microphone and Speech Recognition in Kestrel's setup screen first."
        }
        let locale = localeID.isEmpty ? Locale.current : Locale(identifier: localeID)
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            return "Speech recognition isn't available for \(locale.identifier) right now."
        }
        self.recognizer = recognizer
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        request.addsPunctuation = true
        self.request = request
        transcript = ""

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.makeTap(request))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            return "The microphone didn't start: \(error.localizedDescription)"
        }
        task = recognizer.recognitionTask(with: request, resultHandler: Self.makeHandler(self))
        isListening = true
        return nil
    }

    // Built outside the main actor: these blocks run on audio and recognition threads.
    nonisolated private static func makeTap(_ request: SFSpeechAudioBufferRecognitionRequest) -> AVAudioNodeTapBlock {
        { buffer, _ in request.append(buffer) }
    }

    nonisolated private static func makeHandler(_ owner: SpeechInput) -> (SFSpeechRecognitionResult?, Error?) -> Void {
        { [weak owner] result, _ in
            guard let text = result?.bestTranscription.formattedString else { return }
            Task { @MainActor [weak owner] in owner?.transcript = text }
        }
    }

    /// Stops listening and returns the final text after a short grace period for the last words.
    func stop() async -> String {
        guard isListening else { return transcript }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        try? await Task.sleep(nanoseconds: 600_000_000)
        task?.cancel()
        task = nil
        request = nil
        isListening = false
        return transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Reads replies aloud when "Speak replies" is on.
@MainActor
final class Speaker {
    private let synth = AVSpeechSynthesizer()

    func speak(_ text: String, localeID: String) {
        let u = AVSpeechUtterance(string: text)
        if !localeID.isEmpty { u.voice = AVSpeechSynthesisVoice(language: localeID.replacingOccurrences(of: "_", with: "-")) }
        synth.speak(u)
    }

    func stop() { synth.stopSpeaking(at: .immediate) }
}

/// System-wide hotkeys with Carbon (no extra permission needed):
/// hold ⌃⌥Space to talk, ⌃⌥Esc to stop the agent.
final class Hotkeys {
    static let talkID: UInt32 = 1
    static let stopID: UInt32 = 2

    var onTalk: ((Bool) -> Void)?   // true = pressed, false = released
    var onStop: (() -> Void)?

    private var refs: [EventHotKeyRef?] = []
    private var handler: EventHandlerRef?

    func register() {
        var types = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData -> OSStatus in
            guard let event, let userData else { return noErr }
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            let me = Unmanaged<Hotkeys>.fromOpaque(userData).takeUnretainedValue()
            let hotKey = id.id  // a let copy: the main-queue block must not capture the `var`
            DispatchQueue.main.async { me.handle(hotKey, pressed: pressed) }
            return noErr
        }, 2, &types, selfPtr, &handler)

        let signature = OSType(0x4B53_544C) // 'KSTL'
        let mods = UInt32(controlKey | optionKey)
        for (code, id) in [(UInt32(kVK_Space), Hotkeys.talkID), (UInt32(kVK_Escape), Hotkeys.stopID)] {
            var ref: EventHotKeyRef?
            RegisterEventHotKey(code, mods, EventHotKeyID(signature: signature, id: id), GetApplicationEventTarget(), 0, &ref)
            refs.append(ref)
        }
    }

    private func handle(_ id: UInt32, pressed: Bool) {
        switch id {
        case Hotkeys.talkID: onTalk?(pressed)
        case Hotkeys.stopID: if pressed { onStop?() }
        default: break
        }
    }

    deinit {
        refs.compactMap { $0 }.forEach { UnregisterEventHotKey($0) }
        if let handler { RemoveEventHandler(handler) }
    }
}
