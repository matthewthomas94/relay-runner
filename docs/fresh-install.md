# Fresh-install and clean-user validation

## Preserving app replacement

For a normal update, build with Relay Runner's Developer ID certificate, then
preview and execute the replacement:

```bash
RELAY_SKIP_APPLICATIONS_REFRESH=1 ./scripts/build-dmg.sh
scripts/relay-runner-fresh-install --app 'dist/Relay Runner.app'
scripts/relay-runner-fresh-install --app 'dist/Relay Runner.app' --execute
```

Quit the app and stop idle bundled services before replacement. Preflight checks
the new app's signature against the release identity and the installed app's
designated requirement. Incompatible or ad-hoc updates are rejected before any
replacement; normal installs preserve Relay state and repositories and retain
the old app in Trash for rollback. See [permission identity details](release-updates.md#preserve-permissions-across-updates).

## Reset Relay Runner (a true first install)

**Settings › General › Reset › Reset…** removes everything Relay Runner has
written for this user, so the next launch starts onboarding at the welcome
screen (RR-618). It keeps the Claude and Codex CLIs and their sign-ins, and
never touches registered repositories. There is no relay-app MCP tool for it:
only the person at the Mac can start it.

The button opens a confirmation that lists what is removed and what is kept,
and offers to move the app to the Trash too. Confirming:

1. stops sessions, the voice bridge, the orchestrator and the bundled helpers,
   as before an update relaunch;
2. unregisters the Keep Awake power helper (SMAppService, so only the app can);
3. starts the reset job, which waits for the app to exit and then runs the
   `all` profile below, including the per-user TCC reset;
4. moves the app to the Trash when that was chosen. Only this step can ask
   for an administrator password, and only when the account cannot write to
   the app's folder (a standard user's `/Applications`). The sheet says so;
5. quits.

The reset runs after the app has quit because a running Relay Runner writes
its settings, onboarding progress and Application Support folder back as they
are removed. If the job cannot finish, for example because a worker is still
running, it shows an alert; its output is in `$TMPDIR/rr-reset.log`.

The same reset from Terminal, with no source checkout, after quitting the app:

```bash
reset="/Applications/Relay Runner.app/Contents/SharedSupport/scripts/relay-runner-fresh-install"
"$reset" --reset-profile all            # read-only inventory
"$reset" --reset-profile all --execute --confirm-daemon-stopped --confirm-profile all
```

The Terminal form cannot unregister the power helper. Turn Keep Awake off
before resetting, or remove the helper in System Settings › General › Login
Items & Extensions.

### Why a hand-written uninstall resumed at "Finish setup"

Onboarding's first-launch decision (`OnboardingController.showIfNeeded`) reads
only:

- the flags in `~/Library/Application Support/relay-runner`:
  `.onboarded`, `.onboarding-architecture-version`, `.onboarding-started`,
  `.agent-choice-v1`, `.onboarding-manual-redo`, plus `config.toml`'s provider;
- the `com.relayrunner.app` defaults `com.relayrunner.onboarding.resume.*`
  (step, provider, permissions skipped, True Whisper answer, microphone or
  camera prompt after relaunch);
- live state: TCC status, and the setup readiness probes (`SetupReadiness`:
  Git, the Kokoro voice model, the FluidAudio speech model, the provider CLI
  plus Relay skills, the provider sign-in, and the orchestrator launch agent).
  True Whisper's model is listed there too when it was chosen, but nothing
  waits for it (RR-661).

With `.onboarded` present the launch shows nothing. The menu bar shows Finish
setup while any readiness item is unfinished, and it opens setup at that item:
for a provider whose sign-in is not verified yet, the sign-in step. Without the
flags, any resume defaults are discarded and the cinematic welcome plays. So the reinstall resumed at Finish setup because
`~/Library/Application Support/relay-runner` existed again with its flags
when the app next launched. The likeliest cause is that the second command
line ran after Relay Runner had been relaunched. That line does not remove
Application Support, and the running app had written its folder and its
defaults again. The launch agent and orchestrator also write into Application
Support while they run. Removing `/tmp/relay-sessions`, or killing `cfprefsd`,
does not change the decision. The reset removes the flags only after the app
and its services have stopped, which closes this gap. The fresh-launch tests
in `OnboardingIntroTests` cover both halves.

### Inventory

What Relay Runner, its helpers and relay-rs write for one user, and what the
`all` profile does with each. **Trash** items are moved to
`~/.Trash/relay-runner-all-<time>-<id>/`, with `reset-recovery.json`, and come
back with `--restore-profile`. **Delete** items are removed. **Edit** removes
only Relay's part of a shared file and keeps a copy of the original beside the
recovery journal.

| Item | Location | `all` |
| --- | --- | --- |
| Relay state: settings (`config.toml`), onboarding flags, project registry, general-tasks, notes, run ledger and orchestrator databases, worker worktrees, artifacts, Codex harness, Relay Remote device names and shim, Keep Awake lease | `~/Library/Application Support/relay-runner` | Trash |
| Defaults: onboarding resume keys, permission memory, `onboardedParents`, Sparkle and window state | `com.relayrunner.app` domain | exported to `defaults.plist` in the Trash folder, then `defaults delete` through cfprefsd; the plist file goes to Trash if it remains |
| Caches | `~/Library/Caches/com.relayrunner.app` | Trash |
| Orchestrator launch agent | `~/Library/LaunchAgents/com.relay.orchestrator.plist`, job `gui/<uid>/com.relay.orchestrator` | `launchctl bootout`, then plist to Trash |
| Voice bridge job | `com.relay.voicebridge` (`launchctl submit`) | `launchctl remove` |
| Keep Awake power helper | SMAppService daemon `com.relayrunner.app.power-helper` | unregistered by the app; listed as not reset from Terminal |
| Kokoro voice model | `~/.local/share/kokoro/kokoro-v1.0.onnx`, `voices-v1.0.bin` | Trash |
| Kokoro partial downloads | `~/.local/share/kokoro/*.download` | Delete; the folder too once empty |
| Speech recognition models (FluidAudio, Phonon) | `~/Library/Application Support/FluidAudio` | Delete |
| URL session and web data | `~/Library/HTTPStorages/com.relayrunner.app` (and `.binarycookies`), `~/Library/WebKit/com.relayrunner.app`, `~/Library/Saved Application State/com.relayrunner.app.savedState` | Delete |
| Relay skills | `~/.claude/skills/relay-{bridge,stop,dispatch,workflow}`, `~/.codex/skills/relay-{bridge,stop,dispatch,workflow}` | Trash |
| Legacy Claude commands | `~/.claude/commands/relay-{bridge,stop,dispatch,workflow}.md` | Trash |
| Older legacy Claude commands | `~/.claude/commands/relay-link-project.md`, `relay-orchestrate.md` | Delete |
| Claude MCP servers and folder trust | `~/.claude.json`: user-scope `mcpServers` `relay-actions`, `relay-vision`, `relay-desktop`, `relay-app`, `relay-orchestrator`; `projects` entries inside Relay's state folder | Edit |
| Codex MCP servers | `~/.codex/config.toml`: `[mcp_servers.relay-*]` tables for the same five servers, with their sub-tables | Edit |
| Relay Remote devices and pairing codes | `~/.ssh/authorized_keys` lines whose comment starts `relay-remote:` or `relay-remote-pair:` | Edit |
| Temporary files | this account's `/tmp/relay_*`, `/tmp/voice_*`, `/tmp/tts_*` (sockets, FIFOs, ports, spools, logs) and `/tmp/relay-sessions` | the `relay-owned` profile's named files go to Trash, except sockets and FIFOs; everything else is deleted |
| Privacy permissions | TCC entries for `com.relayrunner.app` | `tccutil reset All com.relayrunner.app` (no administrator needed) |
| Keychain | Relay Runner stores no Keychain items; Claude's sign-in item and Codex's `~/.codex/auth.json` belong to the providers | kept |
| Claude and Codex CLIs, sign-ins, other settings, conversation history | `~/.local/bin/claude`, `~/.claude`, `~/.codex` outside the items above | kept |
| Registered repositories and their `.orchestrator` boards | wherever they are | kept, and checked unchanged |

Outside the user's account, and so outside any reset: notification
authorization, Gatekeeper and quarantine decisions, and Remote Login or
Tailscale settings Relay Remote asked for.

## Deliberate state resets

`scripts/relay-runner-fresh-install` has three deliberately narrow reset
profiles, and the full `all` profile above. Running a profile without `--execute` is a read-only inventory. An
execution needs both `--confirm-daemon-stopped` and the exact profile repeated
in `--confirm-profile`; every moved item is retained in a timestamped Trash
directory with `reset-recovery.json` for recovery.

| Profile | What it can reset | What it deliberately leaves alone |
| --- | --- | --- |
| `relay-owned` | Relay Application Support, Relay preferences/cache, its orchestrator launch agent, and the named Relay temporary artifacts | Repositories, developer build state, credentials, provider directories, and non-Relay temporary files |
| `voice-models` | Only the two Kokoro model files Relay downloads | The containing directory, Hugging Face cache, Python environments, and other models |
| `provider-integrations` | Named Relay bridge/stop/dispatch/workflow entries for both Codex and Claude | `~/.codex`, `~/.claude`, credentials, global configuration, caches, and repositories |
| `all` | Everything in the [inventory](#inventory), including the three profiles above, defaults, MCP entries, Relay Remote keys and TCC | Claude and Codex CLIs and sign-ins, and repositories |

For example, preview and then execute only the Relay-owned profile:

```bash
scripts/relay-runner-fresh-install --reset-profile relay-owned
scripts/relay-runner-fresh-install --reset-profile relay-owned --execute \
  --confirm-daemon-stopped --confirm-profile relay-owned
```

Restore a completed profile only while Relay writers remain stopped:

```bash
scripts/relay-runner-fresh-install --restore-profile \
  "$HOME/.Trash/relay-runner-relay-owned-.../reset-recovery.json" --execute \
  --confirm-daemon-stopped --confirm-profile relay-owned
```

These profiles cannot recreate a new macOS user. TCC permissions, Keychain
entries, notification authorization, Gatekeeper/quarantine decisions, and
shared machine dependency caches must be assessed in a clean user or VM.

## Evidence capture

After an install and first launch, record only installation metadata and an
optional checksum of an already-created incident/support bundle; it never reads
or embeds source content:

```bash
scripts/relay-runner-fresh-install --capture-evidence /tmp/relay-first-run.json \
  --app "/Volumes/Relay Runner/Relay Runner.app" \
  --installer-context "DMG mounted" --startup-outcome "onboarding shown" \
  --incident-bundle /tmp/relay-support.zip
```

The report includes the app identifier/version/manifest digest, the `relay-rs`
version that wrote it, the startup outcome, and the support bundle's
filename/size/checksum. Inspect the
support bundle before sharing it.

## Second-Mac clean-user procedure

1. Keep an untouched administrator account for recovery; do not run the test
   from it. Create a disposable standard macOS user and sign into that user.
2. Install the reviewed DMG in the disposable account. Record installer context
   and app version, then complete onboarding and the first Workspace setup.
3. Check the requested system prompts and first-run behavior. Test both Codex
   and Claude setup states independently: absent/unconfigured, then the
   account-specific sign-in or CLI state needed by that provider. Do not copy
   credentials from the administrator account.
4. Create any incident/support bundle, run the evidence capture command, and
   retain the report outside the disposable home if it is needed for review.
5. Sign out, return to the administrator account, and remove the disposable
   user **with its home folder** through System Settings. Confirm the retained
   administrator account still opens normally.

A VM snapshot taken before step 1 is an equivalent, faster reset path. Revert
the snapshot for another first-run pass, but still record physical-Mac checks
when Gatekeeper, device permissions, or hardware audio behavior are in scope.

## Runtime

Relay Runner runs no Python (RR-487). Every service is a native binary the app
bundle ships in `Contents/MacOS`, for Claude and Codex sessions alike, so a Mac
needs neither Python nor the Xcode Command Line Tools for Relay Runner itself.
Project and worker features still run `git`; on a Mac without the Command Line
Tools, macOS offers to install them the first time `git` runs.

| Binary | Runs |
| --- | --- |
| `relay-rs` | The voice bridge (`relay-rs bridge`), the messenger, Relay Remote, the provider hook and reply helper, the Claude subscription gate, Codex model resolution, the harness updater, and the CLIs behind `scripts/relay-ticket-history`, `relay-artifact-*`, `relay-runner-fresh-install` and `relay-work-style` |
| `relay-speech` | Speech: the voice bridge and the onboarding tutorial voice start it (RR-481) |
| `relay-orchestrator` | The orchestrator daemon, run by the `com.relay.orchestrator` LaunchAgent (RR-500) |
| `relay-lipread` | Lip reading for voice input from True Whisper or Both (RR-658, RR-663); its model is not in the app, which downloads it when the user chooses one of them (RR-659) |

First-run setup in the app (onboarding, or Start Session's Finish setup)
downloads the two Kokoro model files to `~/.local/share/kokoro` itself (RR-570):
pinned to one Hugging Face revision, through the proxy set in System Settings,
resuming from where a dropped download stopped, after a free-space check, and
renamed into place only once each file matches its SHA-256. It then runs
`scripts/relay-orchestrator --install`, which installs the Relay skills and MCP
registrations and the orchestrator LaunchAgent; `scripts/relay-bridge
--setup-only` downloads nothing. Setup creates no virtual environment and
installs no packages. `scripts/build-dmg.sh` refuses to
package a bundle that contains a `.py` file.

The one-release rollback switches `RELAY_HOOK_RUNTIME`, `RELAY_SPEECH_RUNTIME`,
`RELAY_BRIDGE_RUNTIME`, `RELAY_MESSENGER_RUNTIME`, `RELAY_REMOTE_RUNTIME` and
`RELAY_ORCHESTRATOR_RUNTIME` are retired and no longer read. If one was set
with `launchctl setenv`, clear it with `launchctl unsetenv <name>`.

## Upgrading from a release with Python services

Releases before RR-487 created a Python virtual environment and could download
a Python interpreter. On an upgraded Mac, the first setup run of the new
release (onboarding, the next Start Session, or `relay-orchestrator --install`)
removes only these Relay-owned folders, and only once no process still runs
from them:

- `~/Library/Application Support/relay-runner/services/.venv` (and the
  `services` folder if it is then empty)
- `~/Library/Application Support/relay-runner/python` and any leftover
  `python.old` or `.python-stage.*` from an interrupted download

Everything else is kept and read unchanged by the Rust services: settings
(`config.toml`), the project registry, tickets (in each project's
`.orchestrator/` and `relay/artifacts` ref), the run ledger and other
orchestrator databases, notes, Relay Remote paired devices, installed skills,
and the Kokoro model cache in `~/.local/share/kokoro`, which `relay-speech`
uses as is. Homebrew, system or other Python installations are never touched.

A Python voice bridge or daemon left running by the previous release is
stopped by the normal session start and by the LaunchAgent restart that setup
performs, so the new binaries take over without a reboot.
