import Foundation

/// Events produced by `VoiceActivityDetector`.
public enum VoiceActivityEvent: Equatable, Sendable {
    /// Sustained speech began (already confirmed for at least `minSpeechSeconds`).
    case speechStarted
    /// The speaker went quiet for `silenceHangover` seconds. `duration` is the spoken length.
    case utteranceEnded(duration: TimeInterval)
    /// The utterance hit `maxUtteranceSeconds` and was cut off.
    case tooLong
}

/// A small endpointing state machine for hands-free voice. Feed it RMS levels (0...1) with
/// timestamps; it adapts to the room's noise floor and reports where speech starts and ends.
public struct VoiceActivityDetector: Sendable {
    /// Speech must be this many times louder than the noise floor.
    public var startRatio: Float
    /// Never trigger below this absolute RMS, however quiet the room is.
    public var minimumThreshold: Float
    /// Loudness must last this long before `.speechStarted` fires.
    public var minSpeechSeconds: TimeInterval
    /// Silence needed to end an utterance.
    public var silenceHangover: TimeInterval
    /// Hard cap on a single utterance.
    public var maxUtteranceSeconds: TimeInterval

    public private(set) var noiseFloor: Float
    public private(set) var isSpeaking = false

    private var candidateStart: TimeInterval?
    private var speechStart: TimeInterval = 0
    private var lastVoice: TimeInterval = 0
    private var activeThreshold: Float = 0
    /// After a cut-off, wait for a quiet moment so steady noise (music, a fan) can't loop forever.
    private var needsSilence = false

    public init(startRatio: Float = 3.0,
                minimumThreshold: Float = 0.01,
                minSpeechSeconds: TimeInterval = 0.25,
                silenceHangover: TimeInterval = 1.2,
                maxUtteranceSeconds: TimeInterval = 30,
                initialNoiseFloor: Float = 0.003) {
        self.startRatio = startRatio
        self.minimumThreshold = minimumThreshold
        self.minSpeechSeconds = minSpeechSeconds
        self.silenceHangover = silenceHangover
        self.maxUtteranceSeconds = maxUtteranceSeconds
        self.noiseFloor = initialNoiseFloor
    }

    /// The level above which a frame counts as speech while idle.
    public var startThreshold: Float { max(noiseFloor * startRatio, minimumThreshold) }

    public mutating func reset() {
        isSpeaking = false
        candidateStart = nil
        needsSilence = false
    }

    public mutating func process(level: Float, at time: TimeInterval) -> VoiceActivityEvent? {
        if isSpeaking {
            // Hysteresis: stay "in speech" a little below the start threshold.
            if level >= activeThreshold * 0.7 { lastVoice = time }
            if time - speechStart >= maxUtteranceSeconds {
                isSpeaking = false
                needsSilence = true
                return .tooLong
            }
            if time - lastVoice >= silenceHangover {
                isSpeaking = false
                return .utteranceEnded(duration: max(0, lastVoice - speechStart))
            }
            return nil
        }

        let threshold = startThreshold
        if level > threshold {
            if needsSilence { return nil }
            if candidateStart == nil { candidateStart = time }
            if let start = candidateStart, time - start >= minSpeechSeconds {
                isSpeaking = true
                speechStart = start
                lastVoice = time
                activeThreshold = threshold
                candidateStart = nil
                return .speechStarted
            }
        } else {
            candidateStart = nil
            needsSilence = false
            // Learn the room: rise slowly, fall quickly.
            let alpha: Float = level > noiseFloor ? 0.05 : 0.2
            noiseFloor += (level - noiseFloor) * alpha
            noiseFloor = min(max(noiseFloor, 0.0005), 0.1)
        }
        return nil
    }
}

/// Spoken-command helpers for the hands-free mode.
public enum VoiceCommandWords {
    private static let stopPhrases: Set<String> = [
        "stop", "cancel", "stop it", "stop that", "stop now", "never mind", "nevermind",
        "wait", "halt", "abort", "stop please", "cancel that", "cancel it", "stop talking",
    ]

    /// Lowercases and removes punctuation, collapsing spaces.
    static func normalize(_ s: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(.whitespaces)
        let cleaned = String(String.UnicodeScalarView(s.lowercased().unicodeScalars.map {
            allowed.contains($0) ? $0 : " "
        }))
        return cleaned.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// True when the whole utterance is a stop command ("stop", "never mind", "Kestrel, stop!").
    public static func isStop(_ transcript: String) -> Bool {
        stopPhrases.contains(withoutName(transcript))
    }

    private static let closePhrases: Set<String> = [
        "close", "close voice", "close listening", "close the mic", "close mic",
        "goodbye", "good bye", "bye", "bye bye", "thats all", "that s all", "that is all",
        "thank you thats all", "thank you that s all", "thanks thats all", "thanks that s all",
        "stop listening", "im done", "i m done", "i am done", "we re done", "were done",
        "go to sleep", "end conversation", "close conversation",
        "ok close", "okay close", "close please", "stop listening please", "bye for now",
        "thats all for now", "that s all for now", "that is all for now", "ok thats all", "okay thats all",
        "ok that s all", "okay that s all",
    ]

    /// Drops "hey kestrel"/"kestrel" in front and "kestrel" at the end.
    static func withoutName(_ transcript: String) -> String {
        var t = normalize(transcript)
        for prefix in ["hey kestrel ", "ok kestrel ", "okay kestrel ", "kestrel "] where t.hasPrefix(prefix) {
            t = String(t.dropFirst(prefix.count))
            break
        }
        if t.hasSuffix(" kestrel") { t = String(t.dropLast(" kestrel".count)) }
        return t
    }

    /// True when the whole utterance ends the voice conversation ("close", "goodbye",
    /// "that's all", "Kestrel, close"). "close Chrome" is a task, not this.
    public static func isClose(_ transcript: String) -> Bool {
        let t = normalize(transcript)
        if t == "close kestrel" || t == "bye kestrel" || t == "goodbye kestrel" { return true }
        return closePhrases.contains(withoutName(transcript))
    }

    private static let explicitClosePhrases: Set<String> = [
        "close", "close voice", "close listening", "close the mic", "close mic", "close conversation",
        "goodbye", "good bye", "bye", "bye bye", "stop listening", "end conversation",
    ]

    /// The unmistakable subset of `isClose`, used while Kestrel waits for an answer
    /// (where "I'm done" or "that's all" is more likely the answer itself).
    public static func isExplicitClose(_ transcript: String) -> Bool {
        let t = normalize(transcript)
        if t == "close kestrel" || t == "bye kestrel" || t == "goodbye kestrel" { return true }
        return explicitClosePhrases.contains(withoutName(transcript))
    }

    /// If the utterance starts with the wake word (optionally after "hey"/"ok"), returns what
    /// follows it (possibly empty). Otherwise nil.
    public static func stripWakeWord(_ s: String, wakeWord: String) -> String? {
        let wake = wakeWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wake.isEmpty else { return nil }
        let junk = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        var text = s.trimmingCharacters(in: junk)
        for greeting in ["hey", "okay", "ok", "hi"] {
            // "Hey Kestrel", "Hey, Kestrel", "Hey  Kestrel" — but not "Heyday".
            if let r = text.range(of: greeting, options: [.anchored, .caseInsensitive]),
               let next = text[r.upperBound...].first, !next.isLetter, !next.isNumber {
                text = String(text[r.upperBound...]).trimmingCharacters(in: junk)
                break
            }
        }
        guard let r = text.range(of: wake, options: [.anchored, .caseInsensitive]) else { return nil }
        let rest = text[r.upperBound...]
        // The wake word must end at a word boundary ("Kestrels" is not "Kestrel").
        if let first = rest.first, first.isLetter || first.isNumber { return nil }
        return String(rest).trimmingCharacters(in: junk)
    }
}
