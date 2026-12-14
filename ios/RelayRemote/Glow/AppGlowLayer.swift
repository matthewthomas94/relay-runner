import SwiftUI

/// Which state glow shows behind the app. Listening wins over playback.
enum AppGlowState: Equatable {
    case none
    case listening
    case playing

    static func resolve(listening: Bool, playing: Bool) -> AppGlowState {
        if listening { return .listening }
        return playing ? .playing : .none
    }
}

/// The state glow behind the onboarding screens: the voice beam
/// (`VoiceBeam`) along the base of the screen, warm while the user talks and
/// blue while a reply plays, as in the app. One view at the app root, driven
/// by the voice state; in the app `MainTabView` draws its own.
struct AppGlowLayer: View {
    let model: AppModel
    /// Debug only: the glow `--sample-glow` shows (`LaunchOptions`).
    @State private var sample: AppGlowState?

    private var target: AppGlowState {
        if let sample { return sample }
        guard let voice = model.voice else { return .none }
        let listening = voice.isListening || voice.activity == .listening || voice.activity == .hearing
        return .resolve(listening: listening, playing: voice.isSpeaking)
    }

    var body: some View {
        VoiceBeam(state: target, cornerRadius: 0, fullView: true)
            .ignoresSafeArea()
        #if DEBUG
            .task { await playSample() }
        #endif
    }

    #if DEBUG
    /// `--sample-glow=listening|playing` holds that glow; `cycle` raises
    /// listening, sinks it, raises playback and sinks it, over and over.
    private func playSample() async {
        switch LaunchOptions.current.sampleGlow {
        case "listening": sample = .listening
        case "playing": sample = .playing
        case "cycle":
            sample = AppGlowState.none
            while !Task.isCancelled {
                for (state, hold) in [(AppGlowState.listening, 2.0), (.none, 1.5), (.playing, 2.0), (.none, 1.5)] {
                    sample = state
                    try? await Task.sleep(for: .seconds(hold))
                }
            }
        default: break
        }
    }
    #endif
}
