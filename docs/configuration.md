# Configuration reference

Most settings belong in Relay Runner's Settings window. The app writes TOML to:

```text
~/Library/Application Support/relay-runner/config.toml
```

Prefer the UI: it validates provider/model combinations, permissions, audio devices, and project state. Manual edits should be made while Relay Runner is not rewriting Settings.

## General

- **LLM Provider** — Codex or Claude.
- **Orchestrator Model / Effort** — provider-specific choices described in [Provider setup](providers.md).
- **Sub-agent sizing** — let the orchestrator choose per ticket, or use the configured default policy.
- **Registered projects** — Add, Create, Locate/Regrant, or safely remove project registry entries. A project may live anywhere on the Mac.
- **Auto-start services on app launch** — start Relay background services with the app.
- **Keep Awake** — keep the Mac awake, including with the lid closed, until it is switched off or Relay Runner quits. It is also on the session wheel's Settings submenu. Turning it on asks for administrator approval. It applies immediately, is never saved, and starts off at every launch. The legacy `prevent_sleep_while_running` key is ignored. See [Session wheel](session-wheel.md#keep-awake).
- **Bypass agent permission prompts** — pass the selected provider's permission-bypass flag. Enabled by default.
- **Relay Skills** — install or refresh Codex and Claude bridge/stop skills and Relay MCP registration.

The legacy `working_directory` key can still be read for migration, but registry v2 uses an explicitly selected project for session mutation authority.

## Transcription (`[stt]`)

- **Model** — Phonon 2 (English, requires macOS 15 or later), Parakeet TDT v2 (English), or Parakeet TDT v3 (larger, multilingual). macOS 14 offers only the two Parakeet models; choose v3 for languages other than English.
- **Input device** — system default or a selected microphone.
- **Input mode** — toggle, push-to-talk, or always-on behavior exposed by the current UI.
- **Talk** (Settings > Interface > Activation) — the key that talks to the active agent, saved as `[stt] activation_mode`. `hold` (the default on a new install): hold Control and Option to record and release to send; pressing another key during the hold makes it a shortcut and drops the recording. `caps_lock`: press Caps Lock to open the mic and again to send. An install that predates the setting stays on Caps Lock until changed.
- **Dictate** — always the other key: Caps Lock when Talk holds Control and Option, and hold Control and Option when Talk is Caps Lock (or a legacy custom key). Dictated words are typed at the cursor of the focused text field in any app, through Accessibility or, if the field refuses, a paste that puts your clipboard back. They never reach an agent, need no running session, and press no Return. With no text field focused, or without Accessibility, the words are copied to the clipboard instead. Double-tap Control cancels a dictation. Changing either row flips both; nothing extra is saved.
- **VAD sensitivity** — Low, Medium, or High voice-activity sensitivity.
- **Voice input** (experimental; Settings > Transcription > TrueWhisper) — what a recording listens to. Choosing Lip reading or Both downloads the lip-reading model (1.01 GB, into `~/Library/Application Support/relay-runner/models/lipread`) when it is missing and asks for the camera when macOS has not yet; until both are there voice input stays as it was. The same three choices are on the session wheel's Settings submenu (RR-662). The camera is on only during a recording. Dictation at the cursor always uses the microphone.
  - **Voice** (the default) — the microphone. The camera stays off.
  - **Lip reading** — the lips, read through the camera: mouth the words without making a sound, and the text shows as it is read. The microphone and the speech model stay off. If lip reading fails, the recording ends with a message and nothing is sent.
  - **Both** (RR-663) — the microphone and the lips at once, so you can speak or mouth. Each phrase comes from one of the two, chosen by the rules in [Voice input from both](specs/voice-input-both.md). If one side fails, the recording goes on with the other and says so. Onboarding's **Use TrueWhisper** turns this on once its model is downloaded, onboarding is finished and the camera is allowed.
- The choice is saved as `true_whisper` (false for Voice) and `true_whisper_mode` (`sentences` for Lip reading, or `both`). A saved `commands`, the removed mode of four enrolled words, loads as Voice. A download that is cut short goes on at the next launch or with **Retry**; choosing Voice stops it. **Remove** deletes the model and goes back to Voice; it keeps the lip calibration. Relay App's `set_settings` cannot turn `true_whisper` on while the model is missing. The model loads with the first recording and is unloaded five minutes after the last one, when the session ends, or when voice input no longer uses it.
- **Lip calibration** (RR-665; Settings > Transcription > TrueWhisper) — teaches lip reading your lips. You mouth 28 sentences, one after another, and can stop and carry on later. Then a personal reader is trained in the background, once the model is there and while no lips are read, and is used only when it reads you better. The row shows the result, starts another round and deletes it all. It needs the camera. Onboarding offers it too, after **Use TrueWhisper** and the camera (RR-666). See [Lip calibration](specs/lipread-calibration.md#in-the-app).

Models download on first use and are cached locally by FluidAudio; switching models never deletes another model's cache. A model change applies from the next recording: a command still being captured, an active note, and a pending note recovery keep the model they started with.

`[stt] model` accepts `phonon-2`, `parakeet-tdt-v2`, or `parakeet-tdt-v3`. Legacy Whisper names load as Parakeet (`*.en` as v2, `large`/`large-v3` as v3). Any other name is reported as an error instead of being replaced, and Phonon 2 is refused on macOS 14 before anything is downloaded.

### Phonon 2 default and migration

Phonon 2 is planned to become the default on macOS 15 or later. Until that rollout is switched on (RR-416), fresh installs and existing users stay on Parakeet v2 and Phonon 2 is an explicit choice.

Once switched on, a user still on the implicit Parakeet v2 default is migrated once: Phonon 2 downloads, compiles, and passes a smoke test first, then becomes active only when no recording or note is in progress. Settings shows the download and preparation progress. If preparation fails or is cancelled, Parakeet v2 stays active and Settings offers **Retry**. Setup readiness reports the model only; it does not open the microphone.

The decision is recorded in `[stt] phonon_migration` (`completed`, `rolled_back`, or `explicit`) with the previous model in `phonon_migration_previous_model`. Choosing a model in Settings, including Parakeet v3, records it as explicit, and choosing Parakeet after the migration is a rollback. Neither is overridden by a relaunch or a later macOS upgrade.

## Speech (`[tts]`)

- **Voice** — installed Kokoro English voice.
- **Autoplay** — speak completed responses immediately, or show each one for as long as speaking it would take (at least 5 seconds) and then dismiss it. Double-tap Option plays the one showing, or replays the last. While you record a note nothing is spoken, whatever this is set to: replies are shown, and wait for Play once the note is saved or cancelled.
- **Rate** — playback speed.
- **Chime** — optional system sound before speech.
- **Notification** — optional macOS notification.

Kokoro model and voice files download during setup to `~/.local/share/kokoro/`.

## Interface (`[awareness]`)

- Screen glow and particle intensity
- Live transcription
- Response preview and captions
- On-screen session state

Relay Runner honors reduced-motion behavior where the relevant animation supports it. Visible state is informational; ActionGlow signals that a Relay Actions or Relay Vision tool succeeded and is not a confirmation prompt.

## Advanced keys

The `[general]` table also persists provider command paths, messenger enable/model/effort, sub-agent policy/model/effort, and compatibility values. Unknown or unsupported provider/model/effort combinations are normalized by the app. Do not copy a config between accounts and assume the same provider catalog is available.

Project registry, ticket, artifact, and daemon configuration have separate ownership. See [Registry v2](architecture/registry-v2.md), [Project scope](architecture/project-scope-v2.md), and [Orchestrator tickets](specs/orchestrator-tickets.md) before changing those files by hand.

Continuity recovery uses the configured foreground provider by default. Cross-provider fallback is disabled unless `[continuity]` explicitly provides all four values: `fallback_provider`, `fallback_command`, `fallback_model`, and `fallback_effort`. An incomplete policy fails closed on the original provider; Relay Runner never infers a different authentication, model, effort, or billing path.
