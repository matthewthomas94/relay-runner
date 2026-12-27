# Architecture overview

Relay Runner is a native macOS app with local companion processes. The provider CLI remains the interactive coding-agent process; Relay Runner coordinates it rather than replacing it.

```text
┌──────────────────────────── Relay Runner.app ────────────────────────────┐
│ microphone / Parakeet  overlays  Settings  Workspace  embedded terminal │
│                   │             │                │                       │
│                   └──── local sockets, files, and app-hosted tools ──────┤
└──────────────────────────────────┬────────────────────────────────────────┘
                                   │
                 ┌─────────────────┼──────────────────┐
                 ▼                 ▼                  ▼
        Rust voice and       Codex or Claude     MCP helpers
        orchestrator services interactive CLI    Actions / Vision / board
                 │                 │                  │
                 └─────────────────┼──────────────────┘
                                   ▼
                    selected local Git repository
```

## App and provider session

Swift code under `Sources/relay-runner/` owns microphone capture, FluidAudio transcription, Kokoro playback coordination, onboarding, Settings, macOS permissions, overlays, the project registry UI, Workspace, and the SwiftTerm terminal.

**Start Session** validates the selected registered project, prepares the voice runtime and Relay integrations, then launches Codex or Claude in an app-owned pseudo-terminal. Both providers receive the same project-scope and Relay workflow contract. Provider-specific executable discovery, authentication, model resolution, flags, and hooks stay at the launch boundary.

Rust binaries built from `rust/` own the rest: `relay-rs` is the voice bridge (`relay-rs bridge`), the tool-free messenger, Relay Remote, the provider hook and reply helper, and the per-invocation CLIs behind `scripts/relay-*`; `relay-speech` is the speech service; `relay-orchestrator` is the daemon for ticket orchestration, worker lifecycle, program capture, and artifact services; `relay-lipread` is the lip-reading service, which the app starts for TrueWhisper and for voice input from both the microphone and the lips. The daemon listens only on loopback and stores durable local run state so a UI or provider turn does not have to stay alive to poll work. Nothing in the app runs Python (RR-487).

## Voice loop

The configured on-device model (Phonon 2 on macOS 15 or later, or Parakeet) converts captured audio to text on the Mac. Each current voice turn reaches the foreground provider session and a persistent tool-free messenger. The foreground orchestrator is authoritative for decisions and project work; the messenger sees only the user turn plus bounded public progress and produces concise spoken wording. Kokoro synthesizes that speech locally.

`STTModel` resolves the persisted `[stt] model` identifier and its macOS floor before any download or load. `STTModelPolicy` is the OS-aware default and one-time Phonon migration policy, mirrored in `rust/relay-artifacts/src/config.rs`. Its `phononDefaultActive` flag and the Rust `PHONON_DEFAULT_ACTIVE` are the single activation point for RR-416 and must agree. `STTPhononMigration` prepares and validates Phonon before `AppState` applies it at an idle boundary. `AppState` restarts command STT only after any in-flight recording and drops an idle cached Note Taker coordinator on a model change, so each recording keeps the model it started with.

Freshness identifiers prevent a superseded voice command from speaking or mutating as though it were current. Raw transcripts remain private coordination metadata and are not valid ticket content.

### Speech playback

The speech service `relay-speech` (`rust/relay-speech`) splits each reply into sentence chunks and synthesizes them with Kokoro (`worker.rs`, `kokoro.rs`), rendering the next chunk while the current one plays. It hands each chunk to its player (`player.rs`), which keeps one AudioToolbox output queue running for the whole reply. The worker, the player and the coordinator run in their own process, which the voice bridge starts and talks to over the protocol in [`docs/specs/speech-service-protocol.md`](specs/speech-service-protocol.md) (RR-480, RR-481). Chunks join one PCM stream, so sentence boundaries are gapless and CoreAudio starts the output device once per reply rather than once per sentence (RR-438). Before that change, a fresh `afplay` process per sentence restarted the device each time, and each restart risked an audible coreaudiod IO overload.

- The queue starts on its own thread, so a stop never waits for the device to spin up. It stops after 2 s of silence, or 15 s while the worker is still inside a reply.
- `[tts] rate` changes tempo without changing pitch, using the queue's Time Domain time-pitch processor, the algorithm `afplay -r` uses. Rate 1.0 bypasses it.
- Stop, pause, replace and cancel ramp the output volume to zero over 20 ms, then stop the queue: about 50–70 ms on a running device.
- The `afplay_started` speech event keeps its name for existing reports and harnesses; it now marks each chunk's hand-off to the player.
- The waiting chime still plays through `afplay`.
- Codex and Claude sessions share this path; nothing in it is provider-specific.

### Speech queue rules

The speech coordinator (`rust/relay-speech/src/coordinator.rs`) is the single gateway in front of the worker. It keeps one first-in, first-out queue for every session (RR-464). An item leaves the queue only when it has been played or skipped. A **reply** is a `final`, `fallback` or `clarification` intent; `handoff` and `progress` are status speech. `coordinator_tests.rs` and the speech contract suite in `tests/contract/` check the rules below.

| Rule | Event | Queue effect | Diagnostic |
| --- | --- | --- | --- |
| Q1 | A reply arrives from any session | It joins the tail of the queue. Order is arrival order and does not change with session or focus. | `accepted` |
| Q2 | The playing item finishes, or the phone acknowledges it `played: true` | It leaves the queue. The next item plays when auto-play is on, or waits for Play. | `played` |
| Q3 | A reply arrives for a command whose handoff or progress is still queued | Only that command's handoff or progress is replaced. | `replaced`, same `command_key` |
| Q4 | A command's real final arrives while its fallback is queued or playing (RR-460) | The real final replaces the fallback. | `replaced`, same `command_key` |
| Q5 | A newer voice command arrives while a reply plays | Playback stops and the reply returns to the head of the queue, unplayed. Queued replies from other commands stay where they are. | `interrupted` with `requeued` on the playing reply only |
| Q6 | A newer voice command arrives while items wait | Queued replies stay. Older handoff and progress items are retired unless their `freshness_scope` is `work`. | `interrupted` on retired status speech only |
| Q7 | Stop, pause, a wheel stop or a barge-in | The current item returns to the head of the queue, and the queue is held until Play or the next voice command. | `stopped` or `cancelled` with `requeued_as` |
| Q8 | Play | Play resumes the head of the queue. | `played` once it completes |
| Q9 | Skip or cancel | Only the current item is removed, and the next item comes forward. A focus switch changes nothing in the queue (RR-488): a reply playing or queued is still heard. | `interrupted`, reason `skip` |
| Q10 | Replay | Replay plays the last played item again. It never consumes the queue, and Play prefers queued items over replay. | `replayed` |
| Q11 | 50 items are already queued | The new item is rejected. Below the cap, nothing is dropped. | `queue_full` |
| Q12 | A Relay Remote device owns playback | Frames leave in arrival order, and each frame gets one ack. A newer command never sends a `speech_control` stop while an unacked reply would be dropped with it. When the device detaches, its unacked replies return to the Mac queue in seq order. | `remote_speech_sent`, `remote_returned` |
| Q13 | A note is being recorded, on the Mac or a phone (RR-673) | Nothing plays and Play is refused. Unheard replies are held outside the queue and do not time out. Afterwards they wait for Play, and only new replies play by themselves. | `speech_quiet`, `speech_quiet_ended`, `accepted` with `quiet` |

The bridge publishes the queue depth as a `speech_queue` state event whenever it changes. The notch stacks one card for each reply queued behind the current one. It shows at most three cards; `TranscriptionPill.queuedReplyCount` keeps the full count. RR-488: an unfocused session's final reply joins the same queue instead of an unread badge, so the Workspace and the session wheel show no per-session reply counts.

The notch is also the app's one hover descriptor. Resting the pointer on a control in the Workspace, the Settings window, the session wheel or the terminal strip names that control in the notch's label slot with one to three words (`notchHint`); longer copy is never shown, so a hint can only ever be a name, not a sentence. There are no tooltips beside the pointer. A hover descriptor takes the label slot over any state label while the pointer rests there, and the state's own label returns when it leaves; the glyph keeps showing the state throughout, so nothing is hidden for longer than a hover.

## Screen capabilities

`relay-desktop-mcp` exposes accessibility-tree observation and headless semantic actions through the bundled agent-desktop CLI, which Relay Runner.app runs as its own child. `relay-actions-mcp` exposes physical manipulation and window-introspection operations. `relay-vision-mcp` exposes screenshot observation separately. The helpers forward privileged work to Relay Runner.app so macOS attributes Accessibility and Screen Recording to the app. Successful calls pulse ActionGlow.

Current tool and permission details are in [Relay Desktop](specs/relay-desktop.md), [Relay Actions](specs/relay-actions.md), [Relay Vision](specs/relay-vision.md), and [Privacy](privacy.md).

## Projects, tickets, and workers

The application-support registry is a catalog, not a repository. A user explicitly selects a registered Git project before Relay Runner issues a scope token. Cwd, recent use, and a nearby repository can suggest a project but cannot authorize mutation.

Tickets use refined Markdown and YAML metadata. Ready work dispatches to isolated worktrees; implementation and review have distinct lifecycle states. A worker can finish as done only with the declared committed change and verification, or as verification-blocked when a named external condition prevents otherwise complete validation.

Repository-owned artifact mode stores Relay state on an orphan `relay/artifacts` ref and materializes `.orchestrator/` as a projection. Compatibility mode retains directly versioned `.orchestrator/` files. Rollout gates are per project and reversible; application state must not silently choose a project or rewrite source history.

Deeper references:

- [Explicit project scope](architecture/project-scope-v2.md)
- [Registry v2](architecture/registry-v2.md)
- [Orchestrator](orchestrator.md) and [ticket schema](specs/orchestrator-tickets.md)
- [Artifact store](architecture/artifact-store.md), [sync](architecture/artifact-sync.md), [retention](architecture/artifact-retention.md), [migration](architecture/artifact-migration.md), and [worker lifecycle](architecture/artifact-lifecycle.md)

## Distribution

Swift Package Manager resolves FluidAudio, TOMLKit, Sparkle, and SwiftTerm. `scripts/build-dmg.sh` builds the app, its MCP helpers and the Rust workspace in `rust/`, copies the launcher scripts and worker prompt templates, embeds Sparkle, includes license notices, signs the nested bundle, and creates a DMG plus Sparkle zip. The build fails if a Python file reaches the bundle.

Local builds are ad-hoc signed unless Developer ID and notary credentials are provided. Tagged GitHub Actions runs validate release secrets, sign, generate an EdDSA-signed appcast, and publish existing release paths; they notarize and staple only when dispatched with `notarize`. Details are in [Release updates](release-updates.md); normal project work never invokes that release path automatically.
