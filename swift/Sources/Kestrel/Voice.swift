import AVFoundation
import Carbon.HIToolbox
import Foundation
import KestrelCore
import Speech

/// Whether to ask for on-device recognition. macOS can report on-device support while its model is
/// still missing or uncompiled; the recognizer then hears nothing and the transcript never updates.
/// After one such failure Kestrel uses Apple's server recognizer until it quits.
@MainActor
enum RecognitionMode {
    static var onDeviceUnreliable = false

    static func onDevice(_ recognizer: SFSpeechRecognizer) -> Bool {
        recognizer.supportsOnDeviceRecognition && !onDeviceUnreliable
    }

    static func makeRequest(onDevice: Bool) -> SFSpeechAudioBufferRecognitionRequest {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = onDevice
        request.addsPunctuation = true
        return request
    }
}

/// The audio-thread side of push-to-talk: keeps the press's audio so a new recognition request
/// (after switching off on-device) can be given everything said so far.
final class SpeechTapBox: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var buffers: [AVAudioPCMBuffer] = []
    private var seconds: Double = 0
    private var peakLevel: Float = 0

    init(_ request: SFSpeechAudioBufferRecognitionRequest) { self.request = request }

    func append(_ buffer: AVAudioPCMBuffer) {
        let level = Self.rms(buffer)
        lock.lock()
        defer { lock.unlock() }
        peakLevel = max(peakLevel, level)
        request?.append(buffer)
        if seconds < 60, buffer.format.sampleRate > 0 {
            buffers.append(buffer)
            seconds += Double(buffer.frameLength) / buffer.format.sampleRate
        }
    }

    /// Loudest RMS heard so far: above ~0.02 someone spoke.
    var peak: Float {
        lock.lock()
        defer { lock.unlock() }
        return peakLevel
    }

    /// Feeds a new request with the audio so far; later audio goes to it.
    func replace(with newRequest: SFSpeechAudioBufferRecognitionRequest) {
        lock.lock()
        defer { lock.unlock() }
        request?.endAudio()
        for b in buffers { newRequest.append(b) }
        request = newRequest
    }

    /// Ends the audio. The buffers stay, in case a late on-device error needs a server retry.
    func end() {
        lock.lock()
        defer { lock.unlock() }
        request?.endAudio()
        request = nil
    }

    private static func rms(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return 0 }
        let n = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<n { sum += data[0][i] * data[0][i] }
        return (sum / Float(n)).squareRoot()
    }
}

/// Push-to-talk speech input with Apple's Speech framework (on-device when the Mac supports it).
@MainActor
final class SpeechInput: ObservableObject {
    @Published private(set) var isListening = false
    @Published private(set) var transcript = ""

    private let engine = AVAudioEngine()
    private var tapBox: SpeechTapBox?
    private var task: SFSpeechRecognitionTask?
    private var recognizer: SFSpeechRecognizer?
    private var recognizerLocale: String?
    private var session = 0
    private var usingOnDevice = false
    private var gotResult = false
    private var waitToken = 0
    /// Mic RMS above this means someone spoke.
    private static let speechLevel: Float = 0.012
    private var gotFinal = false
    private(set) var isStopping = false
    private var finalWaiter: CheckedContinuation<Void, Never>?
    /// The recognizer's last error, shown when nothing was heard.
    private(set) var lastError: String?
    private var startedAt: Date?

    /// Seconds since listening started (0 when not listening).
    var heldSeconds: TimeInterval { startedAt.map { Date().timeIntervalSince($0) } ?? 0 }

    /// Starts listening. Returns an error message if it can't.
    func start(localeID: String) -> String? {
        guard !isListening, !isStopping else { return nil }
        guard Permissions.hasUsageDescriptions else {
            return "Voice needs the built Kestrel.app (run scripts/build_app.sh), not a bare binary."
        }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            return "Allow Microphone and Speech Recognition in Kestrel's setup screen first."
        }
        let locale = localeID.isEmpty ? Locale.current : Locale(identifier: localeID)
        // Reused between presses: a fresh recognizer makes the first words slow to arrive.
        if recognizerLocale != localeID || recognizer == nil {
            recognizer = SFSpeechRecognizer(locale: locale)
            recognizerLocale = localeID
        }
        guard let recognizer, recognizer.isAvailable else {
            return "Speech recognition isn't available for \(locale.identifier) right now."
        }
        session += 1
        gotFinal = false
        gotResult = false
        lastError = nil
        usingOnDevice = RecognitionMode.onDevice(recognizer)
        let request = RecognitionMode.makeRequest(onDevice: usingOnDevice)
        let box = SpeechTapBox(request)
        tapBox = box
        transcript = ""

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            return "No microphone input is available right now."
        }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.makeTap(box))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            return "The microphone didn't start: \(error.localizedDescription)"
        }
        task = recognizer.recognitionTask(with: request, resultHandler: Self.makeHandler(self, session: session))
        startedAt = Date()
        isListening = true
        if usingOnDevice { watchOnDevice(session: session) }
        return nil
    }

    /// If the mic clearly heard speech but on-device recognition has produced no words after 2.5 s,
    /// switch this press (and later ones) to the server recognizer.
    private func watchOnDevice(session s: Int) {
        Task { @MainActor [weak self] in
            for _ in 0..<20 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self, self.session == s, self.isListening, self.usingOnDevice, !self.gotResult else { return }
                guard let started = self.startedAt, Date().timeIntervalSince(started) >= 2.5,
                      (self.tapBox?.peak ?? 0) > Self.speechLevel else { continue }
                self.switchToServer()
                return
            }
        }
    }

    /// Restarts recognition without on-device, replaying the audio heard so far.
    private func switchToServer() {
        guard usingOnDevice, let recognizer, let box = tapBox else { return }
        RecognitionMode.onDeviceUnreliable = true
        usingOnDevice = false
        task?.cancel()
        session += 1   // ignore the cancelled task's late results
        gotFinal = false
        let request = RecognitionMode.makeRequest(onDevice: false)
        box.replace(with: request)
        if !isListening { request.endAudio() }
        task = recognizer.recognitionTask(with: request, resultHandler: Self.makeHandler(self, session: session))
    }

    // Built outside the main actor: these blocks run on audio and recognition threads.
    nonisolated private static func makeTap(_ box: SpeechTapBox) -> AVAudioNodeTapBlock {
        { buffer, _ in box.append(buffer) }
    }

    nonisolated private static func makeHandler(_ owner: SpeechInput, session: Int)
        -> (SFSpeechRecognitionResult?, Error?) -> Void {
        { [weak owner] result, error in
            let text = result?.bestTranscription.formattedString
            let final = (result?.isFinal ?? false) || error != nil
            let message = error.map { ($0 as NSError).localizedDescription }
            Task { @MainActor [weak owner] in
                owner?.recognized(text, final: final, error: message, session: session)
            }
        }
    }

    private func recognized(_ text: String?, final: Bool, error: String?, session s: Int) {
        guard s == session else { return }   // a late result from an earlier press
        if let text, !text.isEmpty {   // never replace good words with nothing
            transcript = text
            gotResult = true
        }
        if let error {
            // On-device recognition failed before any words: retry this press on the server.
            if usingOnDevice, transcript.isEmpty, (tapBox?.peak ?? 0) > Self.speechLevel {
                switchToServer()
                return
            }
            lastError = error
        }
        if final {
            gotFinal = true
            finalWaiter?.resume()
            finalWaiter = nil
        }
    }

    /// Stops listening and waits (at most 2.5 s) for the recognizer's final text.
    func stop() async -> String {
        guard isListening else { return transcript }
        isListening = false
        isStopping = true
        defer { isStopping = false; startedAt = nil }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        // Words never came from on-device: give the server recognizer the whole press.
        if usingOnDevice, !gotResult, (tapBox?.peak ?? 0) > Self.speechLevel { switchToServer() }
        tapBox?.end()
        if !gotFinal {
            waitToken += 1
            let token = waitToken
            // The server recognizer needs a little longer for its final text.
            let wait: UInt64 = usingOnDevice ? 2_500_000_000 : 4_000_000_000
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                finalWaiter = c
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: wait)
                    guard let self, self.waitToken == token, let w = self.finalWaiter else { return }
                    self.finalWaiter = nil
                    w.resume()
                }
            }
        }
        task?.cancel()
        task = nil
        tapBox = nil
        return transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Always-on listener for hands-free voice: one mic tap feeds a voice-activity detector, and
/// speech recognition runs only while someone is talking. Never shares an engine with push-to-talk.
@MainActor
final class HandsFreeListener: ObservableObject {
    @Published private(set) var isEnabled = false
    @Published private(set) var isHearing = false
    @Published private(set) var level: Float = 0
    @Published private(set) var transcript = ""

    var onSpeechStarted: (() -> Void)?
    var onUtterance: ((String) -> Void)?

    private let engine = AVAudioEngine()
    private var pipe: HandsFreePipe?
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var generation = 0
    private var awaitingFinal = false
    private var engineRunning = false
    private var usingOnDevice = false
    /// True while the last utterance is being re-run on the server recognizer.
    private var retrying = false

    /// Turns hands-free on. Returns an error message if it can't.
    func enable(localeID: String) -> String? {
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
        isEnabled = true
        if let err = startEngine() {
            isEnabled = false
            return err
        }
        return nil
    }

    func disable() {
        isEnabled = false
        stopEngine()
    }

    /// Pauses the mic (while Kestrel speaks or push-to-talk is in use). Keeps `isEnabled`.
    func suspend() {
        guard isEnabled else { return }
        stopEngine()
    }

    func resume() {
        guard isEnabled, !engineRunning else { return }
        if let err = startEngine() { print("Hands-free resume failed: \(err)") }
    }

    private func startEngine() -> String? {
        guard !engineRunning else { return nil }
        let pipe = HandsFreePipe()
        pipe.onLevel = { [weak self] value in
            Task { @MainActor [weak self] in self?.level = value }
        }
        pipe.onEvent = { [weak self, weak pipe] event in
            Task { @MainActor [weak self, weak pipe] in
                guard let self, let pipe else { return }
                self.handle(event, from: pipe)
            }
        }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.makeTap(pipe))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            return "The microphone didn't start: \(error.localizedDescription)"
        }
        self.pipe = pipe
        engineRunning = true
        return nil
    }

    private func stopEngine() {
        if engineRunning {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            engineRunning = false
        }
        pipe = nil
        generation += 1   // ignore late results from the cancelled recognition
        task?.cancel()
        task = nil
        request?.endAudio()
        request = nil
        awaitingFinal = false
        isHearing = false
        level = 0
        transcript = ""
    }

    // Built outside the main actor: this block runs on the audio thread.
    nonisolated private static func makeTap(_ pipe: HandsFreePipe) -> AVAudioNodeTapBlock {
        { buffer, _ in pipe.process(buffer) }
    }

    nonisolated private static func makeHandler(_ owner: HandsFreeListener, generation: Int)
        -> (SFSpeechRecognitionResult?, Error?) -> Void {
        { [weak owner] result, error in
            let text = result?.bestTranscription.formattedString
            let final = (result?.isFinal ?? false) || error != nil
            Task { @MainActor [weak owner] in owner?.recognized(text, final: final, generation: generation) }
        }
    }

    private func handle(_ event: VoiceActivityEvent, from source: HandsFreePipe) {
        guard source === pipe else { return }
        switch event {
        case .speechStarted:
            if awaitingFinal { finishUtterance(allowRetry: false) }   // the user kept talking: flush the previous one
            guard let recognizer else { return }
            task?.cancel()
            generation += 1
            usingOnDevice = RecognitionMode.onDevice(recognizer)
            retrying = false
            let request = RecognitionMode.makeRequest(onDevice: usingOnDevice)
            self.request = request
            transcript = ""
            isHearing = true
            task = recognizer.recognitionTask(with: request, resultHandler: Self.makeHandler(self, generation: generation))
            source.attach(request)
            onSpeechStarted?()
        case .utteranceEnded, .tooLong:
            guard isHearing else { return }
            isHearing = false
            request = nil   // the pipe already called endAudio()
            awaitingFinal = true
            let gen = generation
            // Safety net if the recognizer never reports a final result.
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard let self, self.generation == gen, self.awaitingFinal else { return }
                self.finishUtterance()
            }
        }
    }

    /// On-device recognition gave no words for a whole utterance: run its audio through the
    /// server recognizer, and use the server from now on.
    private func retryOnServer() -> Bool {
        guard usingOnDevice, !retrying, let recognizer, let pipe else { return false }
        let audio = pipe.takeRecorded()
        guard !audio.isEmpty else { return false }
        RecognitionMode.onDeviceUnreliable = true
        usingOnDevice = false
        retrying = true
        task?.cancel()
        generation += 1
        let request = RecognitionMode.makeRequest(onDevice: false)
        for b in audio { request.append(b) }
        request.endAudio()
        awaitingFinal = true
        task = recognizer.recognitionTask(with: request, resultHandler: Self.makeHandler(self, generation: generation))
        let gen = generation
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let self, self.generation == gen, self.awaitingFinal else { return }
            self.finishUtterance()
        }
        return true
    }

    private func recognized(_ text: String?, final: Bool, generation gen: Int) {
        guard gen == generation else { return }
        if let text { transcript = text }
        if final, awaitingFinal { finishUtterance() }
    }

    private func finishUtterance(allowRetry: Bool = true) {
        guard awaitingFinal else { return }
        if allowRetry, transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, retryOnServer() { return }
        awaitingFinal = false
        retrying = false
        task?.cancel()
        task = nil
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        transcript = ""
        if !text.isEmpty { onUtterance?(text) }
    }
}

/// Audio-thread half of hands-free: computes levels, runs the VAD, buffers pre-roll audio and
/// feeds the active recognition request. All state is guarded by one lock.
final class HandsFreePipe: @unchecked Sendable {
    var onLevel: (@Sendable (Float) -> Void)?
    var onEvent: (@Sendable (VoiceActivityEvent) -> Void)?

    private let lock = NSLock()
    private var vad = VoiceActivityDetector()
    private var preRoll: [AVAudioPCMBuffer] = []
    private var preRollSeconds: Double = 0
    private var pending: [AVAudioPCMBuffer] = []
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var speaking = false
    /// The current utterance's audio (up to 30 s), for a server retry.
    private var recorded: [AVAudioPCMBuffer] = []
    private var recordedSeconds: Double = 0
    private var lastLevelSent: TimeInterval = 0
    private let maxPreRoll: Double = 0.6

    func process(_ buffer: AVAudioPCMBuffer) {
        let level = Self.rms(buffer)
        let now = ProcessInfo.processInfo.systemUptime
        let seconds = buffer.format.sampleRate > 0 ? Double(buffer.frameLength) / buffer.format.sampleRate : 0
        var event: VoiceActivityEvent?
        var sendLevel = false

        lock.lock()
        event = vad.process(level: level, at: now)
        switch event {
        case .speechStarted?:
            speaking = true
            recorded = preRoll + [buffer]
            recordedSeconds = preRollSeconds + seconds
            pending = preRoll + [buffer]
            preRoll = []
            preRollSeconds = 0
        case .utteranceEnded?, .tooLong?:
            recorded.append(buffer)
            request?.append(buffer)
            request?.endAudio()
            request = nil
            pending = []
            speaking = false
        case nil:
            if speaking {
                if recordedSeconds < 30 {
                    recorded.append(buffer)
                    recordedSeconds += seconds
                }
                if let request { request.append(buffer) } else { pending.append(buffer) }
            } else {
                preRoll.append(buffer)
                preRollSeconds += seconds
                while preRollSeconds > maxPreRoll, preRoll.count > 1 {
                    let first = preRoll.removeFirst()
                    preRollSeconds -= first.format.sampleRate > 0 ? Double(first.frameLength) / first.format.sampleRate : 0
                }
            }
        }
        if now - lastLevelSent > 0.05 { lastLevelSent = now; sendLevel = true }
        lock.unlock()

        if sendLevel { onLevel?(level) }
        if let event { onEvent?(event) }
    }

    /// The last utterance's audio, handed over once.
    func takeRecorded() -> [AVAudioPCMBuffer] {
        lock.lock()
        defer { lock.unlock() }
        let out = speaking ? [] : recorded
        if !speaking { recorded = []; recordedSeconds = 0 }
        return out
    }

    /// Hands over the recognition request for the current utterance, flushing buffered audio.
    func attach(_ request: SFSpeechAudioBufferRecognitionRequest) {
        lock.lock()
        defer { lock.unlock() }
        for b in pending { request.append(b) }
        pending = []
        if speaking {
            self.request = request
        } else {
            request.endAudio()   // the utterance already ended before the request existed
        }
    }

    private static func rms(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return 0 }
        let n = Int(buffer.frameLength)
        let samples = data[0]
        var sum: Float = 0
        for i in 0..<n { sum += samples[i] * samples[i] }
        return (sum / Float(n)).squareRoot()
    }
}

/// Reads replies aloud when "Speak replies" is on (or hands-free is on).
@MainActor
final class Speaker {
    private let synth = AVSpeechSynthesizer()
    private let delegate = SpeakerDelegate()
    private var pending = 0

    /// Called on the main actor when everything queued has finished or been stopped.
    var onFinished: (() -> Void)?
    var isSpeaking: Bool { pending > 0 }

    init() {
        synth.delegate = delegate
        delegate.onDone = Self.makeDone(self)
    }

    nonisolated private static func makeDone(_ owner: Speaker) -> @Sendable () -> Void {
        { [weak owner] in Task { @MainActor [weak owner] in owner?.utteranceDone() } }
    }

    private func utteranceDone() {
        guard pending > 0 else { return }
        pending -= 1
        if pending == 0 { onFinished?() }
    }

    /// Installed voices for the language of `localeID`, best quality first.
    nonisolated static func voices(localeID: String) -> [AVSpeechSynthesisVoice] {
        let code = languageCode(localeID)
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { languageCode($0.language) == code }
            .sorted { a, b in
                let qa = rank(a.quality), qb = rank(b.quality)
                return qa != qb ? qa > qb : a.name < b.name
            }
    }

    nonisolated static func label(_ voice: AVSpeechSynthesisVoice) -> String {
        let quality: String
        switch voice.quality {
        case .premium: quality = " (Premium)"
        case .enhanced: quality = " (Enhanced)"
        default: quality = ""
        }
        return "\(voice.name), \(voice.language)\(quality)"
    }

    nonisolated private static func rank(_ quality: AVSpeechSynthesisVoiceQuality) -> Int {
        switch quality {
        case .premium: return 2
        case .enhanced: return 1
        default: return 0
        }
    }

    nonisolated private static func languageCode(_ id: String) -> String {
        String(id.prefix { $0 != "-" && $0 != "_" }).lowercased()
    }

    /// The user's pick if it fits the language, else a premium or enhanced voice (own region first),
    /// else the system's default voice for the locale.
    nonisolated private static func voice(localeID: String, identifier: String) -> AVSpeechSynthesisVoice? {
        if !identifier.isEmpty, let picked = AVSpeechSynthesisVoice(identifier: identifier),
           localeID.isEmpty || languageCode(picked.language) == languageCode(localeID) {
            return picked
        }
        guard !localeID.isEmpty else { return nil }
        let tag = String(localeID.replacingOccurrences(of: "_", with: "-").prefix { $0 != "@" })
        let good = voices(localeID: tag).filter { rank($0.quality) > 0 }
        return good.first { $0.language.caseInsensitiveCompare(tag) == .orderedSame }
            ?? good.first
            ?? AVSpeechSynthesisVoice(language: tag)
    }

    func speak(_ text: String, localeID: String, voiceIdentifier: String = "",
               rate: Float = AVSpeechUtteranceDefaultSpeechRate) {
        let u = AVSpeechUtterance(string: text)
        u.voice = Self.voice(localeID: localeID, identifier: voiceIdentifier)
        u.rate = rate
        pending += 1
        synth.speak(u)
    }

    func stop() {
        let was = pending > 0
        pending = 0
        synth.stopSpeaking(at: .immediate)
        if was { onFinished?() }
    }
}

private final class SpeakerDelegate: NSObject, AVSpeechSynthesizerDelegate {
    var onDone: (@Sendable () -> Void)?

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { onDone?() }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { onDone?() }
}

/// System-wide hotkeys with Carbon (no extra permission needed):
/// hold ⌃⌥Space to talk, ⌃⌥Esc to stop the agent, ⌃Space to toggle hands-free voice.
final class Hotkeys {
    static let talkID: UInt32 = 1
    static let stopID: UInt32 = 2
    static let toggleHandsFreeID: UInt32 = 3
    static let commandBarID: UInt32 = 4     // ⌥Space, optional (see setOptional)
    static let textActionsID: UInt32 = 5    // ⌃⌥T, optional

    var onTalk: ((Bool) -> Void)?   // true = pressed, false = released
    var onStop: (() -> Void)?
    var onToggleHandsFree: (() -> Void)?
    var onCommandBar: (() -> Void)?
    var onTextActions: (() -> Void)?

    private var refs: [EventHotKeyRef?] = []
    private var handler: EventHandlerRef?
    /// Hotkeys the user can turn off in Settings, by id.
    private var optionalRefs: [UInt32: EventHotKeyRef] = [:]

    /// Turns ⌥Space (command bar) or ⌃⌥T (text actions) on or off. Call after `register()`.
    /// Off really unregisters, so ⌥Space types a non-breaking space again.
    func setOptional(_ id: UInt32, enabled: Bool) {
        if let ref = optionalRefs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        guard enabled else { return }
        let combo: (code: UInt32, modifiers: UInt32)
        switch id {
        case Hotkeys.commandBarID: combo = (UInt32(kVK_Space), UInt32(optionKey))
        case Hotkeys.textActionsID: combo = (UInt32(kVK_ANSI_T), UInt32(controlKey | optionKey))
        default: return
        }
        var ref: EventHotKeyRef?
        RegisterEventHotKey(combo.code, combo.modifiers, EventHotKeyID(signature: OSType(0x4B53_544C), id: id),
                            GetApplicationEventTarget(), 0, &ref)
        if let ref { optionalRefs[id] = ref }
    }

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
        let ctrl = UInt32(controlKey)
        let keys: [(UInt32, UInt32, UInt32)] = [
            (UInt32(kVK_Space), mods, Hotkeys.talkID),
            (UInt32(kVK_Escape), mods, Hotkeys.stopID),
            (UInt32(kVK_Space), ctrl, Hotkeys.toggleHandsFreeID),  // macOS may use ⌃Space for input sources
        ]
        for (code, modifiers, id) in keys {
            var ref: EventHotKeyRef?
            RegisterEventHotKey(code, modifiers, EventHotKeyID(signature: signature, id: id), GetApplicationEventTarget(), 0, &ref)
            refs.append(ref)
        }
    }

    private func handle(_ id: UInt32, pressed: Bool) {
        switch id {
        case Hotkeys.talkID: onTalk?(pressed)
        case Hotkeys.stopID: if pressed { onStop?() }
        case Hotkeys.toggleHandsFreeID: if pressed { onToggleHandsFree?() }
        case Hotkeys.commandBarID: if pressed { onCommandBar?() }
        case Hotkeys.textActionsID: if pressed { onTextActions?() }
        default: break
        }
    }

    deinit {
        refs.compactMap { $0 }.forEach { UnregisterEventHotKey($0) }
        optionalRefs.values.forEach { UnregisterEventHotKey($0) }
        if let handler { RemoveEventHandler(handler) }
    }
}
