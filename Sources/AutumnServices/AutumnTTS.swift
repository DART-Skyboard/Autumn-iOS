import AVFoundation
import LEATRCore

public extension Notification.Name {
    static let autumnVisemePulse = Notification.Name("autumn.visemePulse")
}

/// AutumnTTS — Text-to-speech for Autumn iOS
/// Uses Apple's neural AVSpeechSynthesizer with best available voice
/// Falls back gracefully across iOS versions

/// N.A.T.E voice graph applied to Autumn TTS (nate.html APPLY TO AUTUMN).
public struct NateVoiceParams: Codable, Sendable, Equatable {
    public var pitch: Double
    public var speed: Double
    public var formant: Double
    public var resonance: Double
    public var warmth: Double
    public var clarity: Double
    public var vibrato: Double
    public var applied: Bool

    public init(pitch: Double, speed: Double, formant: Double, resonance: Double,
                warmth: Double, clarity: Double, vibrato: Double, applied: Bool) {
        self.pitch = pitch
        self.speed = speed
        self.formant = formant
        self.resonance = resonance
        self.warmth = warmth
        self.clarity = clarity
        self.vibrato = vibrato
        self.applied = applied
    }

    public static let baseline = NateVoiceParams(
        pitch: 1.0, speed: 1.0, formant: 1.0, resonance: 0.3,
        warmth: 0.5, clarity: 0.6, vibrato: 0.08, applied: false
    )

    public static func load() -> NateVoiceParams {
        guard let data = UserDefaults.standard.data(forKey: "nate_voice_params_v1"),
              let p = try? JSONDecoder().decode(NateVoiceParams.self, from: data) else {
            return .baseline
        }
        return p
    }

    public func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: "nate_voice_params_v1")
        }
    }
}

/// One selectable system voice, ranked for a calm conversational sound.
public struct AutumnVoiceOption: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let language: String
    public let qualityLabel: String   // Premium / Enhanced / Default
    public var displayName: String { "\(name) — \(qualityLabel) (\(language))" }
}

public final class AutumnTTS: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    public static let voiceDefaultsKey = "autumn.tts.voice.id.v1"

    /// English voices ranked premium > enhanced > default, calm female first.
    public static func rankedVoices() -> [AVSpeechSynthesisVoice] {
        let preferredNames = ["ava","zoe","samantha","allison","nicky","serena","joelle","evan","susan","karen","moira","tessa","fiona"]
        func score(_ v: AVSpeechSynthesisVoice) -> Int {
            var s = 0
            switch v.quality {
            case .premium: s += 300
            case .enhanced: s += 200
            default: s += 100
            }
            if v.identifier.lowercased().contains("premium") { s += 30 }
            if v.identifier.lowercased().contains("enhanced") { s += 20 }
            if v.gender == .female { s += 40 }
            if v.language == "en-US" { s += 20 } else if v.language.hasPrefix("en") { s += 8 }
            if let i = preferredNames.firstIndex(of: v.name.lowercased()) { s += (preferredNames.count - i) }
            return s
        }
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { v in
                guard v.language.hasPrefix("en") else { return false }
                if #available(iOS 17.0, *), v.voiceTraits.contains(.isNoveltyVoice) { return false }
                return true
            }
            .sorted { score($0) > score($1) }
    }

    public static func voiceOptions(limit: Int = 24) -> [AutumnVoiceOption] {
        rankedVoices().prefix(limit).map { v in
            AutumnVoiceOption(id: v.identifier, name: v.name, language: v.language,
                              qualityLabel: v.quality == .premium ? "Premium" : (v.quality == .enhanced ? "Enhanced" : "Default"))
        }
    }

    public var selectedVoiceIdentifier: String? {
        get { UserDefaults.standard.string(forKey: Self.voiceDefaultsKey) }
        set {
            if let newValue { UserDefaults.standard.set(newValue, forKey: Self.voiceDefaultsKey) }
            else { UserDefaults.standard.removeObject(forKey: Self.voiceDefaultsKey) }
        }
    }

    public var currentVoiceOption: AutumnVoiceOption? {
        guard let v = bestVoice(for: .neutral) else { return nil }
        return AutumnVoiceOption(id: v.identifier, name: v.name, language: v.language,
                                 qualityLabel: v.quality == .premium ? "Premium" : (v.quality == .enhanced ? "Enhanced" : "Default"))
    }

    public func previewVoice(identifier: String) {
        selectedVoiceIdentifier = identifier
        speak("Hello, I'm Autumn. This is how I'll sound when we talk.", emotion: .neutral)
    }

    /// Spoken text is the reply only: strip any behind-the-scenes metadata
    /// (sources/states/lookup labels) even if a caller passes it through.
    public static func spokenText(from text: String) -> String {
        var t = text
        for marker in ["\n\nSources used:", "Sources used:", "\n\n[Ash program]", "[Ash program]"] {
            if let r = t.range(of: marker) { t = String(t[..<r.lowerBound]) }
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static let shared = AutumnTTS()
    private let synthesizer  = AVSpeechSynthesizer()
    public var onSpeakingStart:  (() -> Void)?
    public var onSpeakingFinish: (() -> Void)?
    public var isSpeaking: Bool { synthesizer.isSpeaking }

    public override init() {
        super.init()
        synthesizer.delegate = self
        // Audio-ducking fix: NO session category/activation here. This init runs at
        // launch (ChatViewModel holds AutumnTTS.shared), and the old
        // `.playback + .duckOthers + setActive(true)` dimmed the user's music ~50%.
        synthesizer.usesApplicationAudioSession = true
        NotificationCenter.default.addObserver(
            forName: .autumnAudioShouldStop, object: nil, queue: .main
        ) { [weak self] _ in
            self?.synthesizer.stopSpeaking(at: .immediate)
        }
    }

    // MARK: - Speak
    public func speak(_ text: String, emotion: EmotionType) {
        let clean = Self.spokenText(from: text)
        guard !clean.isEmpty else { return }
        synthesizer.stopSpeaking(at: .immediate)
        let utterance        = AVSpeechUtterance(string: clean)
        utterance.voice      = bestVoice(for: emotion)
        let nate = NateVoiceParams.load()
        if nate.applied {
            let baseRate = rateFor(emotion: emotion)
            utterance.rate = Float(min(0.6, max(0.3, Double(baseRate) * nate.speed)))
            utterance.pitchMultiplier = Float(min(2.0, max(0.5, Double(pitchFor(emotion: emotion)) * nate.pitch * (0.85 + 0.15 * nate.formant))))
        } else {
            utterance.rate       = rateFor(emotion: emotion)
            utterance.pitchMultiplier = pitchFor(emotion: emotion)
        }
        utterance.volume     = 1.0
        utterance.postUtteranceDelay = 0.1
        // Session goes live only for the duration of speech (.playback + .mixWithOthers).
        AutumnAudioSession.begin(.speech)
        synthesizer.speak(utterance)
    }

    public func stop() {
        synthesizer.stopSpeaking(at: .word)
    }

    // MARK: - Voice Selection
    /// Selects the best available neural voice for the given emotion
    private func bestVoice(for emotion: EmotionType) -> AVSpeechSynthesisVoice? {
        if let id = selectedVoiceIdentifier,
           let chosen = AVSpeechSynthesisVoice.speechVoices().first(where: { $0.identifier == id }) {
            return chosen
        }
        return Self.rankedVoices().first ?? AVSpeechSynthesisVoice(language: "en-US")
    }

    private func rateFor(emotion: EmotionType) -> Float {
        switch emotion {
        case .excited:   return 0.50
        case .concerned: return 0.46
        default:         return 0.48
        }
    }

    private func pitchFor(emotion: EmotionType) -> Float {
        switch emotion {
        case .excited: return 1.03
        default:       return 1.0
        }
    }

    // MARK: - Delegate
    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
        didStart utterance: AVSpeechUtterance) { onSpeakingStart?() }
    /// Viseme-like pulse per spoken word: vowel openness drives orb
    /// deformation amplitude, synced to TTS word boundaries.
    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
        willSpeakRangeOfSpeechString characterRange: NSRange,
        utterance: AVSpeechUtterance) {
        let word = (utterance.speechString as NSString)
            .substring(with: characterRange).lowercased()
        let vowels = word.filter { "aeiou".contains($0) }.count
        let openness = word.isEmpty ? 0.3
            : min(1.0, Double(vowels) / Double(max(1, word.count)) * 2.2)
        NotificationCenter.default.post(
            name: .autumnVisemePulse, object: nil,
            userInfo: ["openness": openness, "word": word])
    }
    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
        didFinish utterance: AVSpeechUtterance) {
        endSessionIfIdle()
        onSpeakingFinish?()
    }
    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
        didCancel utterance: AVSpeechUtterance) {
        endSessionIfIdle()
    }

    /// Deactivate (notifyOthersOnDeactivation) once nothing is queued — `speak` stops the
    /// previous utterance first, so its didCancel must not tear down the new one.
    private func endSessionIfIdle() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.synthesizer.isSpeaking else { return }
            AutumnAudioSession.end(.speech)
        }
    }
}
