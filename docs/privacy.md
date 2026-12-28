# Privacy and permissions

Relay Runner keeps speech processing and project coordination on the Mac, while using the selected Codex or Claude CLI for model work. “Local speech” does not mean the entire agent session is offline.

## Data flow

### Stays local by default

- Raw microphone audio is captured by the app and passed to local Parakeet speech recognition.
- When the user explicitly starts Note Taker, supported computer/meeting audio is also captured and transcribed locally. Bounded unfinished audio may be retained in app-owned recovery storage until RR-368 commits or discards it; raw audio is never written to project Git artifacts. Agents keep running during a note, but they do not hear it: nothing it records is sent to them, and the Mac's microphone cannot be used to talk to them until the note is saved or cancelled.
- A recording you start with Start Notetaker in the Relay Remote iPhone app and save is sent to your Mac as audio, only over the phone's paired SSH connection, and transcribed locally there. It is the only audio that goes from the phone to the Mac; what you say to an agent leaves the phone as text. See [Storage and deletion](#storage-and-deletion).
- Kokoro synthesizes response audio locally and writes temporary playback files.
- Provider session processes, the orchestrator daemon, and the messenger run as local processes.
- The project registry, permission state, local caches, and run databases live under `~/Library/Application Support/relay-runner/`.
- Relay tickets and eligible attachments live in the registered repository's Relay artifact boundary or its `.orchestrator/` compatibility projection.

Relay Runner does not provide a hosted speech, repository, or ticket service.

### Can leave the Mac

- Transcribed prompts are delivered as text to the active Codex or Claude session.
- The provider CLI can read source, terminal context, and tool output according to its working directory, configuration, and permissions.
- A Relay Vision screenshot is returned to the requesting agent. It can therefore be transmitted to that agent's provider.
- A Relay Desktop snapshot is the accessibility tree of the requested app, which can contain that app's text. It is returned to the requesting agent and can therefore be transmitted to that agent's provider. The bundled agent-desktop CLI also keeps recent snapshot ref maps locally under `~/.agent-desktop/` so refs resolve between calls; Relay Runner never uploads them.
- Relay Actions results, orchestrator summaries, and public worker progress can become provider context.
- Git content leaves the Mac when the user or an agent explicitly pushes or syncs it.
- Project-note transcripts are intentional Git-backed project content and can leave the Mac through the project's configured artifact sync. Starting capture does not itself start a provider or send transcript text to one.
- First-run setup downloads provider tools when missing, Kokoro files, and Parakeet models. TrueWhisper's lip-reading and punctuation models (about 1 GB) are downloaded only if you choose to use it. Sparkle checks the configured GitHub update feed.

OpenAI and Anthropic process data under their own product settings and terms. Relay Runner cannot change provider retention, training, organization, or regional settings.

## macOS permissions

| Permission | Why it is requested | If it is denied |
| --- | --- | --- |
| Microphone | Capture speech for local transcription. | Voice input is unavailable; other app surfaces can still open. |
| Accessibility | Host Relay Desktop accessibility-tree reads and headless actions, Relay Actions clicks, typing, keys, scrolling, window automation, and global shortcut observation. | Voice can still use the menu-bar control; Relay Desktop, Relay Actions and some shortcuts are unavailable. |
| Input Monitoring | Listen-only fallback for global shortcuts, including non-modifier activation keys and the Workspace hotkey when Accessibility is absent. | Caps Lock and menu controls still provide reduced voice operation; affected global shortcuts are unavailable. |
| Screen Recording | Capture the selected display when Relay Vision is explicitly invoked, or computer/meeting audio when the user explicitly starts Note Taker. | Relay Vision returns a permission error and Note Taker visibly reports that computer audio is unavailable; microphone capture, ordinary voice, and Relay Actions can continue independently. |
| Camera | Read your lips for voice input from Lip reading, or from the microphone and the lips at once (Both). Either is off until you turn it on. Onboarding asks for access whether or not you choose to use it, so that it can be turned on later. The camera is on only while you record with one of them, or while the lip calibration screen records you; the video is read on this Mac and is not stored. Lip calibration, which you start yourself in onboarding or in Settings > Transcription > TrueWhisper, keeps small grey pictures of your mouth and face on this Mac until you delete them; see [Storage and deletion](#storage-and-deletion). | TrueWhisper is unavailable; voice input keeps using the microphone. |

Accessibility and Screen Recording belong to Relay Runner.app because the app hosts the privileged operation. macOS may require the app to relaunch after a grant or revoke. Settings shows the current permission state and recovery routes.

Permissions are capability gates, not per-action confirmations. A successful Relay Desktop, Relay Actions or Relay Vision call pulses ActionGlow around the screen edge. For a consequential action, the foreground agent should ask in the normal conversation when intent is not already clear.

## Storage and deletion

The fixed application root is `~/Library/Application Support/relay-runner/`. It contains the app-owned project registry, local databases, voice runtime, caches, and recovery metadata. It must never be selected or inferred as a project.

Registered repositories can live anywhere on the Mac. Removing a project from Relay Runner removes the registry entry, bookmark, and rebuildable app caches; it does not delete the repository, Git refs, remote configuration, or repo-owned Relay artifact history.

Temporary voice coordination uses named pipes, sockets, and bounded state files under `/tmp`. Temporary audio is for local synthesis and playback. Diagnostic logs may contain filenames, provider errors, or status details; inspect and redact them before sharing.

A paired iPhone running Relay Remote keeps a copy of the agents' chats: the newest 200 rows of each, with your messages, the agents' full replies, command output, and the tool calls with the paths, commands and changed lines the Mac's chat lists. It is in the app's own storage, encrypted by iOS until the phone is first unlocked after a restart, and deleted with the app. Images, videos and snippets agents send are in the app's caches. The phone can also ask the Mac for your notes: it gets their titles and dates, and the summary, text, transcript or answers of a note only when it asks for that note. All of it travels only over the phone's SSH connection to your Mac.

A recording from the phone's Notetaker waits on the Mac in `remote-recordings` under the application root, readable by you only and left out of backups. Relay Runner deletes it as soon as its note is saved and keeps only its times, checksum and the note's identifier. If the note cannot be made, the audio stays there so that a retry can use it, and Relay Runner tries again the next time it opens. A recording that arrived only in part is deleted at launch after 7 days. The note is then like any other: its transcript can leave the Mac as described above. Audio and transcripts never appear in logs.

Lip calibration keeps, in `lip-calibration` under the application root and readable by you only, small grey pictures of your mouth and face (96×96 pixels) for each sentence you mouthed with its text, the scores of the last test, and the adapter trained from them. It keeps no full camera picture and no sound, and nothing of it leaves the Mac or appears in logs. The pictures stay until you delete them, so that a later round can use them. The trash button of **Lip calibration** in Settings > Transcription > TrueWhisper deletes all of it; removing the lip-reading model does not. See [Lip calibration](specs/lipread-calibration.md#storage).

For the shareable allowlisted journal, retention, exclusions, and support-bundle workflow, see [Local support diagnostics](support-diagnostics.md). Raw operational logs are not included in that bundle.

The repository's supported fresh-install/reset tool previews its scope unless `--execute` is explicitly supplied. Each reset profile also requires its exact `--confirm-profile` value and retains a recovery manifest. Review that preview before changing recoverable application state; see [fresh-install validation](fresh-install.md).

## Sensitive project content

Raw Relay transcripts, hidden model reasoning, credentials, and tool logs are not valid ticket or artifact content. Visible tickets must contain a refined task summary. The artifact store rejects known private transcript and secret markers, but that filter is a backstop rather than a guarantee. Review project content before committing or pushing it.

See [Security](../SECURITY.md) for private reporting and [Repository audit](repository-audit.md) for the public-tree review performed for this release-readiness pass.
