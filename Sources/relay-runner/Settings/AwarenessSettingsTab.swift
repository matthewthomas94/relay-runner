import SwiftUI

struct AwarenessSettingsTab: View {
    @Binding var config: AwarenessConfig
    @Binding var stt: SttConfig
    @Binding var tts: TtsConfig
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        SettingsStack {
            if stt.input_mode == "push_to_talk" || stt.input_mode == "caps_lock_toggle" {
                SettingsSection("Activation", titleSpacing: ActivationRowLayout.headingSpacing) {
                    if stt.input_mode == "push_to_talk" {
                        SettingsControlRow("Push-to-talk Key") {
                            KeyCaptureView(label: "Push-to-talk Key", showsLabel: false, value: $stt.push_to_talk_key)
                        }
                        .transition(.relayReplacing(.element))
                    }

                    if stt.input_mode == "caps_lock_toggle" {
                        // RR-640: one key talks to agents, the other dictates.
                        // Changing either row flips both.
                        Group {
                            SettingsBottomAlignedControlRow(
                                "Talk",
                                description: Self.talkDescription(holdsToTalk: stt.holdsToTalk)
                            ) {
                                SettingsSegmentedPicker("Talk", selection: activationMode, options: Self.activationOptions)
                                    .notchHint("Choose talk keys")
                            }
                            SettingsDivider()
                            SettingsBottomAlignedControlRow(
                                "Dictate",
                                description: Self.dictateDescription(holdsToTalk: stt.holdsToTalk)
                            ) {
                                SettingsSegmentedPicker("Dictate", selection: dictationMode, options: Self.activationOptions)
                                    .notchHint("Choose dictation keys")
                            }
                        }
                        .transition(.relayReplacing(.element))
                    }
                }
                .transition(.relayElement)
            }

            SettingsSection("Playback") {
                SettingsControlRow("Playback Mode") {
                    SettingsSegmentedPicker("Playback Mode", selection: $tts.auto_play, options: [
                        (label: "Autoplay", value: true),
                        (label: "Queue", value: false),
                    ])
                }
                SettingsDivider()
                SettingsControlRow(
                    "Follow the agent that's speaking",
                    description: "When another agent's reply plays, you talk to that agent next."
                ) {
                    Toggle("Follow the agent that's speaking", isOn: $config.follow_speaking_agent)
                }
            }

            SettingsSection("Agents") {
                SettingsControlRow(
                    "Use the terminal instead of the chat",
                    description: "The Agents page shows each agent's terminal in the chat's place. The browser stays on the right."
                ) {
                    Toggle("Use the terminal instead of the chat", isOn: $config.terminal_instead_of_chat)
                }
            }

            SettingsSection("Overlay") {
                SettingsControlRow("Particle field") {
                    Toggle("Particle field", isOn: $config.screen_glow)
                }
                SettingsDivider()
                SettingsControlRow("Live transcription") {
                    Toggle("Live transcription", isOn: $config.live_transcription)
                }
                SettingsDivider()
                SettingsControlRow("Live captions during playback") {
                    Toggle("Live captions during playback", isOn: $config.live_captions)
                }
            }

            SettingsSection("Particle Field") {
                SettingsControlRow("Intensity") {
                    SettingsSlider(value: $config.glow_intensity, in: 0.1...1.0, step: 0.05,
                                   label: SessionWheelIntensity.percent)
                        .disabled(!config.screen_glow)
                        .accessibilityLabel("Particle field intensity")
                        .accessibilityValue(Self.particleIntensityAccessibilityValue(config.glow_intensity))
                        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: config.screen_glow)
                }
            }
        }
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: stt.input_mode)
    }

    static let activationOptions: [(label: String, value: String)] = [
        (label: "Hold ⌃ + ⌥", value: SttConfig.ActivationMode.hold),
        (label: "Caps Lock", value: SttConfig.ActivationMode.capsLock),
    ]

    /// The Talk row's description: how the key works, then where the words go.
    static func talkDescription(holdsToTalk: Bool) -> String {
        (holdsToTalk
            ? "Hold Control and Option, then release to send."
            : "Press Caps Lock to start, then again to send.")
            + "\nYour words go to the active agent."
    }

    /// The Dictate row's description. Dictation uses the key Talk does not.
    static func dictateDescription(holdsToTalk: Bool) -> String {
        (holdsToTalk
            ? "Press Caps Lock to start, then again to finish."
            : "Hold Control and Option, then release to finish.")
            + "\nYour words are typed at your cursor."
    }

    /// The dictation key is always the one Talk does not use.
    static func dictationMode(forActivationMode mode: String) -> String {
        mode == SttConfig.ActivationMode.hold ? SttConfig.ActivationMode.capsLock : SttConfig.ActivationMode.hold
    }

    static func talkMode(of stt: SttConfig) -> String {
        stt.holdsToTalk ? SttConfig.ActivationMode.hold : SttConfig.ActivationMode.capsLock
    }

    static func dictateMode(of stt: SttConfig) -> String {
        dictationMode(forActivationMode: talkMode(of: stt))
    }

    /// Choosing Caps Lock also clears a custom activation key saved by an
    /// earlier version, so the switch always means the key it names.
    static func setTalkMode(_ mode: String, in stt: inout SttConfig) {
        stt.activation_mode = mode
        if mode == SttConfig.ActivationMode.capsLock { stt.activation_key = "Caps Lock" }
    }

    /// Choosing a dictation key gives Talk the other one. Dictation is not
    /// stored: it is always derived from `activation_mode`.
    static func setDictateMode(_ mode: String, in stt: inout SttConfig) {
        setTalkMode(dictationMode(forActivationMode: mode), in: &stt)
    }

    private var activationMode: Binding<String> {
        Binding(
            get: { Self.talkMode(of: stt) },
            set: { Self.setTalkMode($0, in: &stt) }
        )
    }

    private var dictationMode: Binding<String> {
        Binding(
            get: { Self.dictateMode(of: stt) },
            set: { Self.setDictateMode($0, in: &stt) }
        )
    }

    static func particleIntensityAccessibilityValue(_ intensity: Double) -> String {
        "\(Int((intensity * 100).rounded())) percent"
    }
}
