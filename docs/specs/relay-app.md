# Relay App

**Status:** Implemented (RR-459, RR-609)

Relay App is Relay Runner's first-party MCP service for controlling Relay Runner itself. An agent can read the app's state, open and close its surfaces, change settings, pick a project, start, switch and stop agents, take notes, check for and install updates, export diagnostics, pair or unpair a Relay Remote phone and switch Keep Awake without a [Relay Vision](relay-vision.md) screenshot, a [Relay Desktop](relay-desktop.md) snapshot or a [Relay Actions](relay-actions.md) coordinate click.

RR-609 makes that the only way: agents never drive Relay Runner's UI. Relay Runner itself is operated only through `mcp__relay-app__*` and the orchestrator tools, never by screenshots, accessibility actions or clicks, and an agent that finds a control without a tool tells the user instead of falling back to the screen. A screenshot or recording of Relay Runner is only for judging how something looks, such as an animation or a layout.

## Capability

The `relay-app-mcp` server exposes these tools (namespace `mcp__relay-app__*`). Each forwards one command to the app and returns its result as JSON text.

| Tool | Arguments | What it does |
| --- | --- | --- |
| `app_status` | — | Version and build, the session (`none`, `starting`, `ready`, `failed`, with project), the four agents and `focused_agent`, the Notetaker phase (`notetaker`), the Workspace window (`workspace`: `closed`, `docked` or `detached`, and its tab), whether an update is known (`update`), Relay Remote (Remote mode and its label, paired device count, Remote Login, pairing phase), privacy permissions and Keep Awake. |
| `navigate` | `destination` (`workspace`, `notetaker`, `digests`, `terminal`, `settings`), `settings_page?` (`general`, `permissions`, `speech_to_text`, `text_to_speech`, `awareness`, `relay_remote`) | Shows the surface the way the session wheel does; a settings page is selected in the Settings view. The values keep their original identifiers: `speech_to_text` opens Transcription, `text_to_speech` opens Speech and `awareness` opens Interface. Without a page, Settings opens on General. |
| `get_settings` | — | The effective `AppConfig` (`stt`, `tts`, `general`, `awareness`) and the keys Relay Runner records itself. |
| `set_settings` | `settings` (sections mapping setting names to values) | Applies a partial update through `AppState.saveConfig`, the path every Settings control saves through, which writes `config.toml` and hot-reloads running services. |
| `list_projects` | — | Registered projects (id, name, availability) and the session state. |
| `select_project` | `project_id` | Opens the project's board as `activate_project` does; never starts, focuses or stops a session. |
| `start_session` | `project_id`, `agent` | `AppState.newSession(workingDirectory:agent:)`, the Workspace Start menu's path, through the RR-456 session handlers. `agent` is `puck`, `isabella`, `george` or `sky` (or the name); without it, or with an unknown one, the call is refused with the four agents and which run (RR-523). An agent already running in the project only reports it; another agent starts beside the running ones. |
| `end_session` | `confirm: true` | `AppState.endSession()`, through the RR-456 handlers. |
| `switch_agent` | `agent` | RR-609: the session wheel's "Switch to <agent>" (`SessionWheelAgentAction.switchTo`), which makes a running agent the one voice turns, replies and speech go to. Switching to the focused agent changes nothing; an agent that is not running is refused with the running ones. |
| `stop_agent` | `agent`, `confirm: true` | RR-609: the session wheel's "Stop <agent>" (`SessionWheelAgentAction.stop`). The other agents keep running and the stopped agent's conversation resumes when `start_session` starts it again. Reports `stopped: false` when it was not running. Settings has no per-agent on/off switch, so `start_session` and `stop_agent` are how an agent is turned on and off. |
| `notetaker` | `action` (`start`, `pause`, `resume`, `save`, `cancel`), `confirm?` | RR-609: the session wheel's Notetaker actions (`SessionWheelNoteAction`), the same path as the Workspace's Start Notetaker. Starting a note ends every running agent session, the caller's included, so `start` needs `confirm: true` while any agent runs; `cancel` discards the note and always needs it. A request matching the current phase (pausing a paused note, starting while one records, saving while it saves) changes nothing; one the phase does not allow is refused with the phase. Returns the phase. |
| `close_workspace` | — | RR-609: the toggle's close (`ProgramBoardOverlayController.hide()`): a detached window docks back under the notch, then closes. Never ends a session. Reports whether it was open. |
| `check_for_update` | — | RR-609: a quiet Sparkle `checkForUpdateInformation` that waits up to 30 seconds for the update cycle to finish, whether or not automatic checks are on. Returns the installed version and build, `update_available` and `available_version`. Refused outside the installed copy in Applications. |
| `install_update` | `confirm: true` | RR-609: the Workspace's Update button (`RelayUpdaterController.checkForUpdates()`). Sparkle's own update window opens and the user confirms Install there; Relay Runner then relaunches, which stops every session. Refused until `check_for_update` has found a release. |
| `export_diagnostics` | — | RR-609: the Workspace's diagnostics export without its save panel, written to `~/Library/Application Support/relay-runner/support-diagnostics/exports/Relay-Support-<incident>-<time>.zip`. Returns the path; nothing is uploaded. |
| `relay_remote_devices` | — | Paired phones (id, name, key fingerprint, network restriction) and Remote Login. |
| `relay_remote_unpair` | `device_id`, `confirm: true` | `RelayRemoteController.unpair`, as the Settings Unpair button. |
| `relay_remote_begin_pairing` | — | `RelayRemoteController.beginPairing`, then shows Settings > Relay Remote so the phone can scan the QR code. Returns the pairing id, user, hosts, port and expiry. |
| `relay_remote_pending_approval` | — | The phone waiting for approval (name, id, key fingerprint), or how the last attempt ended. |
| `relay_remote_approve` | `restrict_to_network` | Sets the "Only from my home network and Tailscale" option and allows the waiting phone, as the Settings Allow button; `true` writes a `from=` clause into its `authorized_keys` line. |
| `relay_remote_deny` | — | Declines the waiting phone, as the Settings Deny button. |
| `keep_awake` | `on` | `KeepAwakeController.toggle()` only when the request differs from the current state. |
| `set_working_on` | `description` | Saves the description the calling agent's card shows under its state line: three or four words naming the work, for example "Settings dropdown dividers", collapsed to one line. The card already shows "Currently working on" or "Last worked on" above it, so the description does not start with a verb such as "Working on". More than four words or more than 40 characters is refused with a message that tells the agent to call `set_working_on` again straight away with three or four words; the card keeps its previous description until one is accepted. One word is accepted. The agent is the session's own (`RELAY_SESSION_AGENT`), so the tool refuses outside an agent session. The state line is chosen by the app: "Currently working on" while the agent is running and set its description during that session, otherwise "Last worked on". Until an agent has set a description, its card shows "Last worked on" and its last project; a longer description saved by an earlier version is not shown, and the card falls back to the last project. |
| `relay_remote_send_media` | `path`, optional `caption`, optional `agent` | RR-588: checks one image, GIF or video, removes GPS from images, puts it in the Relay Remote media outbox and offers it to every connected phone, which shows it in `agent`'s conversation. `agent` defaults to the calling session's (`RELAY_SESSION_AGENT`). Answers `delivered`, `sending` or `queued`, or refuses an unsupported type, an oversized file, a folder or a path outside the home and temporary folders with the reason. See [Media from agents](relay-remote.md#media-from-agents). |
| `send_snippet` | `text`, optional `title`, `language`, `agent` | RR-617: text the user can copy, never spoken: a command, code, a path, an id. Shows it at once in the card under the notch with Copy, and sends it to `agent`'s Relay Remote conversation as a monospaced block with Copy through the media outbox. `text` is kept exactly, up to 64 KB; empty or oversized text is refused, by `relay-app-mcp` before it reaches the app. Answers `delivered`, `sending` or `queued`, with `spoken: false`. See [Snippets and link cards](relay-remote.md#snippets-and-link-cards). |

Every client also sees `get_relay_instructions`, which returns the full rules; it is read-only and never pulses ActionGlow.

## Rules

- **Idempotent or explicit.** Reads change nothing. `navigate` only opens or focuses. `set_settings` saves only when the result differs and returns the changed keys. `start_session` for the running project only reports it. `switch_agent`, `stop_agent`, `notetaker` and `close_workspace` report `changed`, `stopped` or `closed` and do nothing when the app is already in the requested state. `relay_remote_begin_pairing` returns the code already showing. `keep_awake` toggles only when the request differs, reports `enabling`, `disabling` and `awaiting_approval` instead of toggling twice, and refuses `on: true` while sleep still needs restoring. `relay_remote_approve` and `relay_remote_deny` act once, on the phone currently waiting.
- **Destructive tools need `confirm: true`.** `end_session`, `stop_agent`, `install_update` and `relay_remote_unpair` refuse without it, in the MCP server before anything is sent and again in the app. `notetaker` checks it in the app, because only some of its actions need it: `cancel`, and `start` while an agent runs.
- **Settings validation.** Unknown sections or keys, wrong JSON types, clearing a required value and the keys Relay Runner records itself (`stt.phonon_migration`, `stt.phonon_migration_previous_model`) are refused. Choosing `general.provider` first resets the provider's command, model and efforts as the Settings picker does; a model or effort the provider cannot use is refused with the value Relay Runner would use instead, never coerced silently. `AppConfig` holds no credentials. An open Settings page shows the saved values at once.
- **Pairing secrets stay in the QR code.** The pairing key and one-time token are rendered into the code on the Settings page and are never returned to the agent, logged or stored; the tool returns only the payload's non-secret fields. The phone still scans the code, and the agent approves it only after `relay_remote_pending_approval` names the device the user expects.
- **ActionGlow.** Every successful call except `get_relay_instructions` sends `tool_fired` to `/tmp/relay_actions-<uid>.sock`, like every other Relay server. Relay App tools never use the screen, so the app ignores it and ActionGlow does not show (RR-610).
- **App not running.** When nothing listens on the socket the tool fails with "Relay Runner is not running", and an app that predates Relay App never answers, so the call times out with a message suggesting an update.

## Coverage (RR-609)

Every user-facing control, and its headless route. "Orchestrator" means `mcp__relay-orchestrator__*` or the artifact ticket writer; "Relay Actions" means its app-socket tools (`toggle_board`, `activate_project`, `find_project`, `register_project`), which never touch the screen.

| Surface | Control | Headless route |
| --- | --- | --- |
| Session wheel | Workspace, Settings, Notetaker, Digests, Terminal slots | `navigate` |
| Session wheel | New digest, Open Digests (RR-629) | `navigate` (`digests`) |
| Session wheel | Play / Pause digest (RR-629) | No tool yet. |
| Session wheel | Start, Switch to an agent | `start_session`, `switch_agent` (the wheel no longer stops agents; `stop_agent` does) |
| Session wheel | Start Notetaker / Save note, Pause / Resume, Cancel | `notetaker` |
| Session wheel | Particles intensity, Autoplay | `set_settings` (`awareness.glow_intensity`, `tts.auto_play`) |
| Session wheel | Keep Awake | `keep_awake` |
| Session wheel | Close Workspace | `close_workspace` |
| Menu bar | End Session | `end_session` |
| Menu bar | Show Workspace, Workspace Settings | `navigate`, or `toggle_board` |
| Menu bar | Check for Updates | `check_for_update`, `install_update` |
| Menu bar | Show Status | `app_status`; the orchestrator's `program_status` for the board summary |
| Menu bar | Show Session Wheel | UI-only: the wheel is a pointer surface, and every control on it but Play / Pause digest has a tool. |
| Menu bar | Fix permission, Re-run Setup Walkthrough, Finish setup, Retry Setup | UI-only: macOS grants privacy permissions only to the user in System Settings, and setup is the user's own walkthrough. `app_status` reports permissions. Retry Setup has no tool yet. |
| Menu bar | Quit Relay Runner | UI-only, deliberately: an agent never quits the app it runs inside. |
| Workspace | Work, Terminal, Notes, Digests, Settings tabs | `navigate` |
| Workspace | Close, dock | `close_workspace` |
| Workspace | Start Session (agent menu), End Session | `start_session`, `end_session` |
| Workspace | Start / Stop Notetaker | `notetaker` |
| Workspace | Project picker | `select_project`, or `activate_project` |
| Workspace | Add existing project, Create project | `register_project`: the user still chooses the folder in the picker, by design. |
| Workspace | Create, edit, delete, drag tickets; spike follow-ups | Orchestrator (ticket writer, `dispatch_ticket`, `review_spike_followup`) |
| Workspace | Update available | `install_update` |
| Workspace | Create diagnostics | `export_diagnostics` |
| Workspace | Retry load | None needed: every tool reads the board fresh. |
| Workspace | Window drag, resize, detach | UI-only: window placement is the user's. |
| Notetaker | Note list, open note | Orchestrator `list_project_notes`, `read_project_note` |
| Notetaker | Delete note, retry note metadata, recover or resume an interrupted note | No tool yet; a follow-up. |
| Settings | Every setting value, agent work styles | `get_settings`, `set_settings` |
| Settings | Relay Remote Pair, Allow, Deny, Unpair | `relay_remote_*` |
| Settings | Relay Remote Tailscale, Login Items and Sharing buttons | UI-only: they open other apps or System Settings for the user. |
| Settings | Voice preview, Clear all takes | UI-only: an audible preview is for the user's ears; Clear all takes has no tool yet. |
| Settings | Personal file storage (GitHub sign-in, connect, approve and sync, disconnect) | UI-only: GitHub sign-in is the user's own browser authorization, and uploads need the user's approval. |
| Settings | Remove project | No tool yet; a follow-up. |

## Transport

Relay App reuses the RR-456 session-control socket, `/tmp/relay_session_control-<uid>.sock`, rather than opening another one. The app creates it mode 600 while it runs and checks every peer's uid with `getpeereid`.

- **Request.** `{"type":"app_command","id":"<uuid>","command":"<tool name>","arguments":{…}}` on one line. The MCP server opens one connection per call.
- **Reply.** `{"type":"app_result","id":"<uuid>","ok":true,"result":{…}}` or `{"type":"app_result","id":"<uuid>","ok":false,"error":"…"}`. The client skips any other line, such as a pushed `session_state`.
- **Roles.** A connection's first line decides its role. A connection that opens with `app_command` is a Relay App client and receives no `session_state` pushes. Any other first line, such as the `identify` every `relay-remote-shell` connection sends, makes it a phone connection, and an `app_command` on it is refused. The phone's `session_command` contract is unchanged.
- **Execution.** `RelayAppCommands` runs on the main actor with injected `AppState` closures and shares the `RelaySessionControl` instance and `RelayRemoteController.shared` with the phone and the Settings page, so the app has one source of truth for sessions and pairing. Pairing steps wait up to 10 seconds for the controller to settle.

## Provider parity

`scripts/relay-bridge` registers the bundled `relay-app-mcp` binary with every available supported provider, Claude and Codex, beside Relay Actions, Relay Vision and Relay Desktop, and `scripts/build-dmg.sh` embeds, signs and archives its symbols. Both providers get the same tools. Codex and other clients receive the full rules as `initialize` instructions; `claude-code` receives the compact payload in `services/instructions/compact/relay-app.md` and fetches the rest with `get_relay_instructions`. The shared rule chunk `services/instructions/relay-app-first.md` is also baked into Relay Actions, Relay Desktop, `CLAUDE.md` and `AGENTS.md`, and the app-session prompt points both providers at `mcp__relay-app__*` for Relay Runner itself.
