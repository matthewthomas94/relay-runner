# Testing Relay Runner

Run tests from the repository root on macOS 14 or later. Xcode 16 or later is required because the resolved FluidAudio package uses Swift 6 tooling.

## Fast checks

```bash
git diff --check
scripts/build-instructions --check
swift test
(cd rust && cargo build)
python3 -m unittest discover -s tests
python3 -m unittest discover -s tests/contract
```

Use a Python 3.10–3.13 interpreter for the Python tests and build tooling. The app itself runs no Python (RR-487). Contributor tests should not mutate the installed app or the user's Relay Runner Application Support state.

The black-box contract suites in `tests/contract/` run the Rust binaries a `cargo build` leaves in `rust/target/debug` (`relay-rs`, `relay-speech`, `relay-orchestrator`, `relay-lipread`). `RELAY_RUST_BIN_DIR` names another folder, such as an installed app's `Contents/MacOS`; a case whose binary is missing skips with a note. `RELAY_HOOK_CMD`, `RELAY_REPLY_CMD`, `RELAY_VOICE_BRIDGE_CMD`, `RELAY_SPEECH_SERVICE_CMD`, `RELAY_ORCHESTRATOR_CMD` and `RELAY_ARTIFACT_MIGRATION_CMD` still replace one command each.

`tests/contract/test_orchestrator_contract_base_mac_git.py` runs the daemon as if on a Mac without Apple's command line developer tools: the `git` on its PATH stands in for Apple's launcher and records every call, `RELAY_GIT_SEARCH_PATH` and `RELAY_XCODE_SELECT` hide the developer tools from the Git resolver, and `RELAY_BUNDLED_GIT` names Relay's own Git. It needs that Git built once with `scripts/build-git.sh` (cached in `.build/git/`), or a build named by `RELAY_TEST_GIT`, and skips without one.

`scripts/base-mac-harness` runs onboarding's whole first-run setup for Claude and for Codex on a simulated Mac without developer tools: a fake HOME, Apple's developer-tool stubs on PATH, fault-injecting download servers and the orchestrator off launchd. CI runs it on every pull request that touches the app; [docs/testing/base-mac-harness.md](docs/testing/base-mac-harness.md) describes it.

Run one Python file while iterating with:

```bash
python3 -m unittest tests.test_first_run_startup
```

### Python in the repository

Python remains only where it never ships:

- build and release tooling: `services/app_signing.py` (signing identity and bundle checks in `scripts/build-dmg.sh`), `scripts/build-instructions`, `scripts/rust-licenses`, the DMG tooling (`scripts/dmgbuild-settings.py`, `scripts/generate-dmg-background.py`, `scripts/generate-icon.py`) and other maintenance scripts in `scripts/`;
- the tests in `tests/` and `tests/contract/`;
- the artifact-store reference modules in `services/` (`artifact_store`, `artifact_sync`, `artifact_retention`, `artifact_lifecycle`, `artifact_migration`, `artifact_catalog`, `program_artifacts`, `graphify_core`, `graphify_ingest`, `project_notes`, `note_contract`, `tickets`, `toml_compat`). Nothing runs them at runtime; they back the white-box tests that the RR-270 source matrix in `rust/relay-artifacts/src/verification.rs` names (`tests/test_artifact_*.py`). Replace those tests with Rust ones before deleting the modules.

`scripts/build-dmg.sh` fails if a `.py` file reaches the app bundle.

Run one Swift test class or method with Swift Package Manager's `--filter` option.

## Clean build

```bash
swift package resolve
swift build
swift test
```

The Swift suite uses disposable fixtures for permission, registry, terminal, and orchestration behavior. Tests must not depend on an installed proprietary font; the app falls back to system typography when optional PP font faces are unavailable.

## Rust workspace

The Cargo workspace in `rust/` builds `relay-rs`, the Rust helper shipped in the app bundle. `rust/rust-toolchain.toml` pins the toolchain. Install [rustup](https://rustup.rs), which reads that file and installs the pinned toolchain the first time `cargo` runs inside `rust/`:

```bash
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh
```

A Rust install from another source, such as Homebrew's `rust`, ignores the pin; it works only while its `rustc --version` equals the pinned channel. Run the same checks as CI from inside `rust/`, then the license check from the repository root:

```bash
cd rust
cargo fmt --all --check
cargo clippy --workspace --all-targets --locked -- -D warnings
cargo test --workspace --locked
cd ..
scripts/rust-licenses --check
```

The workspace also holds `relay-intents`, the library crate for the intent inbox, the provider-turn broker and the intent model that `relay-rs hook` is built on (RR-489).

`relay-store` is the library crate for the orchestrator daemon's SQLite stores (RR-496): the eight databases under the data root, the General task ledger and the personal-storage catalog, opened in place with the schemas the earlier Python stores created, so an upgraded install's databases are read unchanged. `tests/release_databases.rs` opens the RR-485 release fixtures (`tests/contract/fixtures/orchestrator/<release>/`) and checks the `release/runs.response` golden.

`relay-services` is the library crate for the daemon's services (RR-499): notes and personal storage, Program capture, status and graph ingest, the continuity lane, General work, and the command actions, authorization ledger and provider gates (Claude subscription readiness, the Codex model catalogue) that the voice bridge in `relay-rs` shares with the daemon. Its integration tests replay the RR-485 cases for those areas at library level. `cargo test` also builds `rust/target/debug/examples/notes_driver`, which `tests/contract/test_orchestrator_contract_notes_crate.py` drives against the notes goldens; without it that case skips.

`relay-lipread` is the lip-reading model on Apple MLX (RR-654), a library and a binary; see [the pipeline note](docs/specs/lipread-pipeline.md). Its first build compiles MLX's C++, which takes several minutes, once per profile, and once more when you build with `-p` instead of the whole workspace. `rust/.cargo/config.toml` points that build at `rust/relay-lipread/native/cmake`, which downloads a pinned CMake to `~/Library/Caches/relay-runner/cmake` and pins the sources MLX fetches, so run `cargo` inside `rust/`. It needs network access and, with Xcode 26 or later, Apple's Metal toolchain (`xcodebuild -downloadComponent MetalToolchain`). To work on another crate without it, name that crate, for example `cargo test --locked -p relay-rs`. The parity test compares the model with the Python reference and skips when the model or the fixtures are missing:

```bash
cargo test --release --locked -p relay-lipread --test parity -- --nocapture
```

`relay-lipread serve` is the live service (RR-656), described in [its protocol](docs/specs/lipread-service-protocol.md). `tests/contract/test_lipread_contract.py` checks the protocol against `rust/target/debug/relay-lipread` in a test mode that needs no model, and skips when that binary is not built. So does `STTTrueWhisperSentencesTests.testEndToEndWithTheRealServiceInTestMode` in `swift test`, which sends frames through the app's own client; `RELAY_RUST_BIN_DIR` names another folder for both. The `live` test compares the service with Speechless's live engine on real clips, and skips like the parity test:

```bash
cargo test --release --locked -p relay-lipread --test live -- --nocapture
```

Lip calibration (RR-664) is in the same crate, described in [its specification](docs/specs/lipread-calibration.md). `tests/contract/test_lipread_calibration.py` checks recording without a model and training in test mode against the same binary. The unit test `gradients_match_finite_differences` needs the model and skips without it. To run the recorder and the comparison on recorded speech instead of a camera:

```bash
python3 scripts/lipread/calibration-clips.py
export RELAY_LIPREAD_CALIBRATION_DIR=/tmp/lip-calibration-clips
RELAY_LIPREAD_CLIPS=~/Library/Caches/relay-runner/lipread-reference/calibration-clips/clips.json scripts/lipread/calibrate record
scripts/lipread/calibrate compare
```

The app's side of it (RR-665) is tested by `LipCalibrationTests`, which runs the same binary in test mode with a folder of its own and synthetic frames, and skips without the binary (`RELAY_RUST_BIN_DIR` names another folder for it). `LipCalibrationRenderTests` draws the screen and the Settings row in every state; it runs only when asked:

```bash
RELAY_LIP_CALIBRATION_RENDER_DIR=/tmp/lip-calibration swift test --filter LipCalibrationRenderTests
```

With the same variable `OnboardingLipCalibrationTests/testDrawsTheStep` draws the step in onboarding (RR-666); that class needs no binary, and tests who is offered the calibration and every way on from it.

With `RELAY_LIP_CALIBRATION_CLIP` set to a video of a face it also writes the frames of the drawn person following it, which takes several minutes in a debug build.

After adding, removing or updating a crate, commit `rust/Cargo.lock` and run `scripts/rust-licenses` to regenerate the Rust section of `THIRD_PARTY_NOTICES.md`. It refuses a crate whose license is outside the allow list at the top of that script; GPL-family licenses must not be added to it.

## Package the app

Install the Rust toolchain as described under [Rust workspace](#rust-workspace); the packaging script stops before building anything when `cargo` is missing or `rustc` is not the pinned version. Install `dmgbuild` into a Python interpreter the script can discover:

```bash
python3 -m pip install --user --break-system-packages dmgbuild
RELAY_SKIP_APPLICATIONS_REFRESH=1 ./scripts/build-dmg.sh
```

The packaging command must produce:

- `dist/Relay Runner.app`
- `dist/RelayRunner.dmg`
- `dist/RelayRunner.zip`

It verifies the app's nested code signatures and archive shape. Without `SIGN_IDENTITY` and `NOTARY_PROFILE`, the result is an ad-hoc-signed local artifact and does not prove Developer ID or notarization behavior. Maintainers verify public artifacts through the tag workflow and the checklist in [Release updates](docs/release-updates.md).

## Relay Remote (iOS)

The iPhone app and its transport package live under `ios/`. See [ios/README.md](ios/README.md) for the simulator test command, the macOS `swift test` run of `ios/RelayRemoteKit` (including the end-to-end SSH tests against a temporary per-user `sshd`), and the physical-device checks.

## Installed and permission-dependent checks

Unit tests and a source build cannot prove macOS TCC or mounted UI behavior. Changes involving Microphone, Accessibility, Input Monitoring, Screen Recording, hotkeys, audio playback, the embedded terminal, onboarding, Sparkle, or the mounted Workspace need an installed-app check.

Record the exact evidence obtained. For audio, a queued or accepted event is not audible proof; playback must reach its terminal played state. If Screen Recording or another external permission is unavailable, preserve the blocker instead of claiming the visual check passed.

Codex and Claude should receive equivalent checks for shared session, scope, voice, MCP, and worker behavior. Provider-specific model names, authentication, launch flags, and account limitations should be verified separately and documented.
