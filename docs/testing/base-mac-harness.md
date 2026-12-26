# Base-Mac setup harness

Relay Runner has to set itself up on a Mac with no developer tooling: Apple silicon, macOS 14 or later, no Xcode or Command Line Tools (so `/usr/bin/git` and friends are Apple's stubs, which open the tools-install dialog and exit non-zero), no Homebrew, Node or Python tools, no Claude Code or Codex, and the GUI PATH. The base-Mac harness (RR-575) runs onboarding's whole first-run setup for Claude and for Codex on a simulated Mac like that, and fails when the setup reaches for a developer tool, a failure message changes, or a download stops resuming.

## Run it

From the repository root, with the tools in [TESTING.md](../../TESTING.md) (Xcode 16 or later and the pinned Rust toolchain):

```bash
scripts/base-mac-harness
```

It builds the orchestrator daemon and `relay-rs` (`cargo build -p relay-orchestrator -p relay-rs`), runs the launcher checks in `tests/test_first_run_startup.py`, then runs `swift test --filter BaseMacSetupHarnessTests`. Any further arguments go to `swift test`, for example `--scratch-path "$TMPDIR/relay-build"` to keep the Swift build out of the checkout, or `--filter BaseMacSetupHarnessTests/testCodexSetsUpFromNothingAndInstallsNoClaude` for one case. `PYTHON` names a Python 3.10 or later for the launcher checks.

The **Base Mac harness** GitHub Actions workflow (`.github/workflows/base-mac-harness.yml`) runs the same command on `macos-15` for every push to `main` and every pull request that touches the app, the scripts, the Rust workspace or the tests.

Set `RELAY_BASE_MAC_KEEP=1` to keep each simulated Mac's folder; the test prints where it is. `orchestrator.err` holds the daemon's output and `tools.log`, `network.log`, `claude.log`, `codex.log` and `relay-rs.log` record every call the harness watches.

## What it simulates

Each test builds a fresh Mac in a folder under `$TMPDIR` and runs the app's own `RelaySetupInstaller`, the code onboarding runs: the voice model download, the chosen provider's install, then `relay-orchestrator --install`. Nothing is inherited from the shell that started it.

- **A fake HOME.** Every file setup writes (the voice model, Claude Code, Relay's Codex CLI, skills, MCP registrations, the LaunchAgent plist, the daemon's data) lands in the simulated home.
- **Apple's developer-tool stubs.** `git`, `python3`, `clang` and `make` come first on a GUI-style PATH (`/usr/bin:/bin:/usr/sbin:/sbin` after them). Each prints Apple's "No developer tools were found" note, exits 1 and appends the call to `tools.log`. The Git resolver sees what a base Mac shows it: `RELAY_GIT_SEARCH_PATH=/usr/bin`, an `xcode-select` that finds no developer folder (`RELAY_XCODE_SELECT`) and no Git of Relay's own (`RELAY_BUNDLED_GIT`).
- **No other tooling.** The launcher scripts run from a copy whose `/Applications/ChatGPT.app`, `/Applications/Codex.app`, `/opt/homebrew/bin/claude` and `/usr/local/bin/claude` lookups are hidden, so a developer's own installs never count. A `curl` on PATH passes loopback requests (the daemon's health check) to `/usr/bin/curl`, and logs and refuses anything else, so a script that downloads shows up in `network.log`.
- **Fault-injecting downloads.** Local servers (`LocalDownloadServer` from `RelayDownloaderTests.swift`) stand in for Hugging Face and Claude Code's release channel. A test gives each a plan: cut the connection after some bytes, stall, never answer, refuse, corrupt a byte (a wrong checksum) or answer with an HTTP status. The voice download always goes through an HTTP proxy, the voice server answering for `models.base-mac.invalid`. A third server hands out small stand-ins for TrueWhisper's models; the real ones are never fetched. A script stands in for `relay-lipread` in lip calibration, which never opens a camera.
- **Provider installers.** Claude Code's download is a fake CLI script, checksum-verified by the real downloader; only its `codesign` Developer ID check is skipped. Its `install` places `~/.local/bin/claude`, as Claude Code's installer does. Codex installs through a fake `relay-rs harness-update` that places a fake CLI in Relay's bin. Both fakes log their calls, answer `--version` and keep MCP registrations in the fake home.
- **The orchestrator off launchd.** The daemon is this checkout's `rust/target/debug/relay-orchestrator` under its own label and a free port, with launchd skipped, its port file and sockets in the simulated Mac's folder. Each test stops it.

## What it checks

| Case | Provider | Fault | Checks |
|---|---|---|---|
| `testClaudeSetsUpFromNothingThroughCutAndSlowDownloads` | Claude | voice download cut halfway, through the proxy; Claude download stalls | setup succeeds; both downloads resume from the byte they stopped at and no voice byte is fetched twice (RR-570); Claude Code is installed and no Codex (RR-572) |
| `testCodexSetsUpFromNothingAndInstallsNoClaude` | Codex | one corrupted voice download | the damaged file is fetched again; the Codex CLI is installed in Relay's bin; Claude's release channel is never asked and no Claude CLI is placed or run (RR-572) |
| `testLostNetworkNamesTheVoiceDownloadAndTryAgainResumes` | Claude | cut halfway, then the network stays down | exact message "The voice download stopped: no internet…" with the incident ID (RR-571); the partial file is kept; Try again resumes from it |
| `testChecksumThatNeverMatchesSaysSoAndTryAgainFetchesAFreshCopy` | Codex | every download corrupted | exact "arrived damaged" message; nothing unverified is placed; Try again succeeds |
| `testProxyThatBlocksTheClaudeDownloadNamesTheInstall` | Claude | HTTP 407 from the download | exact "The Claude install stopped: a proxy or firewall…" message; Try again doesn't fetch the voice model again |
| `testBackgroundServiceThatCantBeSavedNamesItAndTryAgainPicksUp` | Claude | `~/Library/LaunchAgents` not writable | the launcher's `RELAY_ERROR:orchestrator:permission_denied` becomes the exact "The Relay background service stopped…" message; Try again starts at the service without downloading or installing again |
| `testUsingTrueWhisperFetchesItsModelsLastAndTurnsItOnAfterOnboarding` | Claude | first TrueWhisper model cut halfway; camera denied | the onboarding controller goes from Use TrueWhisper to the end (RR-661): the models are fetched only after the voice model and Claude Code are in place, the setup step lists them, the cut one resumes, nothing waits for them, and voice input from both the microphone and the lips turns on only once onboarding is finished |
| `testSkippingLipCalibrationHoldsNothingUp` | Claude | as above; camera allowed | lip calibration is offered after the camera step (RR-666), before its model is there; **Skip** goes straight on to the agent choice, and everything after it is as above |

Every case also asserts that no developer-tool stub was called (RR-569) and no script used the network. A changed message fails the harness: the expected copy is spelled out in the test, not built from `SetupFailure`.

## Launcher overrides

The harness drives `scripts/relay-orchestrator` through these switches. They are unset in Relay Runner itself.

| Variable | Effect |
|---|---|
| `RELAY_ORCHESTRATOR_LAUNCHD_LABEL` | The LaunchAgent label and plist name, `com.relay.orchestrator` by default. `relay-bridge` checks the same plist. |
| `RELAY_ORCHESTRATOR_PORT` | The port the daemon asks for, over `[orchestrator] port`; `0` picks a free one. It is written into the plist with `RELAY_ORCHESTRATOR_PORT_FILE` when set. |
| `RELAY_ORCHESTRATOR_SKIP_LAUNCHD=1` | Never calls `launchctl`: the daemon runs as a background process tracked by `<label>.pid` in the orchestrator data folder, and `--stop` and `--uninstall` end it. |
| `RELAY_ORCHESTRATOR_PORT_FILE`, `RELAY_ORCHESTRATOR_RUNTIME_DIR`, `RELAY_ORCHESTRATOR_LOG_FILE`, `RELAY_ORCHESTRATOR_ERR_FILE`, `RELAY_ORCHESTRATOR_HEALTH_WAIT_ATTEMPTS` | Existing switches that keep the port file, sockets and logs out of the shared `/tmp`. |

## What it doesn't cover

- Codex is never run for real: the Codex facts come from the code and its public installer. Claude Code's real installer and signature check aren't run either.
- macOS dialogs, the GUI, sign-in and the speech models fetched by FluidAudio are out of scope; the harness exercises the setup code paths, not the onboarding screens. The two TrueWhisper cases drive the onboarding controller with a stand-in for its screens. Recording a calibration in onboarding, stopping half way and coming back to it are in `OnboardingLipCalibrationTests`.
- It runs on a Mac with Xcode installed and hides it. A clean macOS virtual machine remains the final check before a release: see [Clean-VM release check](../release-updates.md#clean-vm-release-check).
