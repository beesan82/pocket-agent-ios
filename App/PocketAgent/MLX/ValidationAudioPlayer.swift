#if !targetEnvironment(simulator)
import IrodoriTTSV5

/// The validation screen plays through the same player as the app (ADR-067).
typealias ValidationAudioPlayer = SpeechAudioPlayer

extension SpeechAudioPlayer {
    /// Irodori's rate; chibi-tts passes its own (ChibiSpeaker.sampleRate).
    convenience init() {
        self.init(sampleRate: Double(IrodoriV5Audio.sampleRate))
    }
}
#endif
