import AVFoundation
import SwiftUI

/// Reads text aloud with the best system voice installed for its language. Cards use it for a word without recorded
/// audio.
struct SpeechButton: View {
    let text: String
    let language: Locale.Language
    var size: AudioButtonStyle.Size = .regular

    @Environment(\.flashCard) private var configuration

    /// Shared, so starting one button stops another.
    private static let synthesizer = AVSpeechSynthesizer()

    @State private var speaking: Task<Void, Never>?

    var body: some View {
        Button("Speak", systemImage: "speaker.wave.2.fill") {
            speaking?.cancel()
            speaking = Task {
                let voice = await AVSpeechSynthesisVoice.best(for: language)
                guard !Task.isCancelled else { return }
                let utterance = AVSpeechUtterance(string: text)
                utterance.voice = voice
                // Deliberately not `prefersAssistiveTechnologySettings`: with VoiceOver or Spoken Content on, it swaps in
                // the user's voice for the system language, which spells a foreign word letter by letter.
                utterance.rate = configuration.speechRate
                Self.synthesizer.stopSpeaking(at: .immediate)
                Self.synthesizer.speak(utterance)
            }
        }
        .buttonStyle(AudioButtonStyle(size: size))
        .accessibilityHint("Uses a system voice")
        .onDisappear {
            speaking?.cancel()
            Self.synthesizer.stopSpeaking(at: .immediate)
        }
    }
}

extension AVSpeechSynthesisVoice {
    /// The highest-quality installed voice for `language`, preferring its region, then the system's choice.
    /// Premium and enhanced voices count only once the user downloads them in Settings.
    ///
    /// Off the main thread: the first lookup waits on the speech service synchronously, and on the main thread that
    /// wait froze the app for minutes.
    @concurrent nonisolated static func best(for language: Locale.Language) async -> AVSpeechSynthesisVoice? {
        let systemChoice = AVSpeechSynthesisVoice(language: language.minimalIdentifier)?.identifier
        func rank(_ voice: AVSpeechSynthesisVoice) -> (Int, Int, Int) {
            let voiceLanguage = Locale.Language(identifier: voice.language)
            return (
                voice.quality.rawValue,
                voiceLanguage.region != nil && voiceLanguage.region == language.region ? 1 : 0,
                voice.identifier == systemChoice ? 1 : 0
            )
        }
        return speechVoices()
            .filter {
                Locale.Language(identifier: $0.language).languageCode == language.languageCode
                    && !$0.voiceTraits.contains(.isNoveltyVoice)
                    && !$0.voiceTraits.contains(.isPersonalVoice)
            }
            .max { rank($0) < rank($1) }
    }
}

extension AVSpeechSynthesisVoiceQuality {
    /// The name Settings uses for this quality.
    var title: String {
        switch self {
        case .premium: String(localized: "Premium")
        case .enhanced: String(localized: "Enhanced")
        default: String(localized: "Default")
        }
    }
}

#Preview {
    SpeechButton(text: "γεια σου", language: .init(identifier: "el"))
}
