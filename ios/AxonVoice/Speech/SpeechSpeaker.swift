import AVFoundation
import NaturalLanguage

/// Speaks replies aloud.
@MainActor
protocol SpeechSpeaking: AnyObject {
    /// Speaks `text` and returns when it finishes or is stopped.
    func speak(_ text: String, preferredLanguage: String) async
    func stop()
}

/// AVSpeechSynthesizer with the best installed voice (premium, then enhanced, then
/// default) for the reply's language.
@MainActor
final class SystemSpeechSpeaker: NSObject, SpeechSpeaking, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var continuation: CheckedContinuation<Void, Never>?
    private var current: ObjectIdentifier?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String, preferredLanguage: String) async {
        stop()
        try? AudioSessionController.activateForSpeaking()
        let utterance = AVSpeechUtterance(string: text)
        let language = Self.language(of: text, fallback: preferredLanguage)
        utterance.voice = Self.bestVoice(for: language)
        utterance.prefersAssistiveTechnologySettings = true
        current = ObjectIdentifier(utterance)
        await withCheckedContinuation { cont in
            continuation = cont
            synthesizer.speak(utterance)
        }
        // The caller deactivates the session once nothing else needs audio.
    }

    func stop() {
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        finish()
    }

    private func finish(_ utterance: ObjectIdentifier? = nil) {
        // Late callbacks for an earlier, stopped utterance must not end the current one.
        if let utterance, utterance != current { return }
        current = nil
        continuation?.resume()
        continuation = nil
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.finish(id) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.finish(id) }
    }

    /// "es-ES" for Spanish text, otherwise the preferred language (English by default).
    static func language(of text: String, fallback: String) -> String {
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = [.english, .spanish]
        recognizer.processString(text)
        switch recognizer.dominantLanguage {
        case .spanish?: return fallback.hasPrefix("es") ? fallback : "es-ES"
        case .english?: return fallback.hasPrefix("en") ? fallback : "en-US"
        default: return fallback
        }
    }

    static func bestVoice(for language: String) -> AVSpeechSynthesisVoice? {
        let prefix = String(language.prefix(2))
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(prefix) }
        func rank(_ voice: AVSpeechSynthesisVoice) -> Int {
            var score = 0
            switch voice.quality {
            case .premium: score += 200
            case .enhanced: score += 100
            default: break
            }
            if voice.language == language { score += 50 }
            if voice.voiceTraits.contains(.isNoveltyVoice) { score -= 1000 }
            return score
        }
        return voices.max { rank($0) < rank($1) } ?? AVSpeechSynthesisVoice(language: language)
    }
}
