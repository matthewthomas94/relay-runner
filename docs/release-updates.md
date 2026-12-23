# Release Updates

Relay Runner ships two release artifacts:

- `RelayRunner.dmg` is the first-install artifact for GitHub Releases.
- `RelayRunner.zip` is the Sparkle update archive for installed-app updates.

The app is configured with:

- `SUFeedURL`: `https://github.com/matthewthomas94/relay-runner-updates/releases/latest/download/appcast.xml`
- `SUPublicEDKey`: `a7hLtPfE0+/AM/igmohxiCV/GXonRJKUPuAzScAeXPo=`

`SPARKLE_ED_PRIVATE_KEY` must match the committed `SUPublicEDKey`. Before the first OTA release, generate the production key pair with Sparkle's `generate_keys`, commit the public key in `Info.plist`, and store the exported private key in GitHub Actions as `SPARKLE_ED_PRIVATE_KEY`.

## GitHub Secrets

Tagged releases fail early unless all release secrets are present:

- `SIGN_CERT_P12`: base64-encoded Developer ID Application certificate.
- `SIGN_CERT_PASSWORD`: password for the imported `.p12`.
- `KEYCHAIN_PASSWORD`: temporary CI keychain password.
- `SIGN_IDENTITY`: Developer ID Application identity used by `codesign`.
- `NOTARY_APPLE_ID`: Apple ID for `notarytool`.
- `NOTARY_TEAM_ID`: Apple Developer Team ID.
- `NOTARY_PASSWORD`: app-specific password for `notarytool`.
- `SPARKLE_ED_PRIVATE_KEY`: Sparkle EdDSA private key that matches `SUPublicEDKey`.
- `UPDATE_REPO_TOKEN`: GitHub token with permission to publish releases to `matthewthomas94/relay-runner-updates`.

Pull requests and normal `main` pushes do not require these secrets. CI explicitly allows isolated ad-hoc package artifacts when signing credentials are unavailable, but these builds do not generate or publish an appcast and cannot replace the installed app.

## Feed Hosting

The tag workflow attaches `RelayRunner.dmg`, `RelayRunner.zip`, and `appcast.xml` to the public source repository release and to the public update-only repository release. Installed apps read the feed through the update repository's stable latest-release asset URL:

```text
https://github.com/matthewthomas94/relay-runner-updates/releases/latest/download/appcast.xml
```

When generating a tagged release, CI sets `SPARKLE_DOWNLOAD_URL_PREFIX` to that tag's release download URL:

```text
https://github.com/matthewthomas94/relay-runner-updates/releases/download/<tag>/
```

That keeps old appcast entries stable even after a newer release becomes `latest`. Do not rename `RelayRunner.zip` after appcast generation because Sparkle signs the archive URL, length, and archive content into the feed.

If Relay Runner later moves to a branded update domain, change `SUFeedURL`, `SPARKLE_APPCAST_URL`, and `SPARKLE_DOWNLOAD_URL_PREFIX` together and keep the old feed URL live long enough for installed apps to cross the bridge.

`scripts/generate-appcast.sh` passes `--maximum-versions 0` to Sparkle's `generate_appcast`. Sparkle's default is to preserve only three versions per branch point, which can force users on older builds to install several sequential updates. Relay Runner keeps the full appcast history so a manual or automatic update can jump directly to the newest compatible release.

## Version Monotonicity

Sparkle compares `CFBundleVersion`, not `CFBundleShortVersionString`. Every public update must increase `CFBundleVersion` before tagging. Do not republish a different `RelayRunner.zip` for the same `CFBundleVersion`; bump the build number and regenerate the appcast instead.

`CFBundleShortVersionString` can follow product versioning, but it must not be used as the monotonic update key.

## Signing And Notarization

`scripts/build-dmg.sh` signs the nested Sparkle framework, helper binaries, main executable, and outer app bundle. When `SIGN_IDENTITY` and `NOTARY_PROFILE` are set, it also waits for app notarization and staples the app before creating `RelayRunner.zip`, then waits for DMG notarization and staples `RelayRunner.dmg` before publishing release assets.

Releases skip notarization by default: a pushed `v*` tag publishes with Developer ID signing only, and the notary secrets are not required. Sparkle updates install normally because the signing identity is unchanged and Sparkle clears quarantine. Fresh DMG downloads show a Gatekeeper warning. To notarize a release, cancel the tag push run and dispatch the workflow on the tag with `notarize` set; that run also requires `NOTARY_APPLE_ID`, `NOTARY_TEAM_ID` and `NOTARY_PASSWORD`:

```bash
gh workflow run build-dmg.yml --ref vX.Y.Z -f notarize=true
```

Without a local checkout, run the **Tag release** workflow on `main` with the version to tag (for example `v0.5.3`, matching `CFBundleShortVersionString`). It refuses a malformed, mismatched or existing tag, then creates the annotated tag at that commit and starts **Build DMG** on it. A tag pushed with the workflow token starts no other run, so the release builds once:

```bash
gh workflow run tag-release.yml --ref main -f tag=vX.Y.Z
```

Tags on commits before this default changed (v0.5.3 and earlier) still notarize on push; publish one of those without notarization by cancelling the tag push run and dispatching with `-f skip_notarization=true`.

### Rust helper

`scripts/build-dmg.sh` also builds the Cargo workspace in `rust/` with `cargo build --release --locked --target aarch64-apple-darwin`, copies `relay-rs` into `Contents/MacOS`, and signs it with the other helper binaries: hardened runtime, timestamp, no entitlements. The script checks the toolchain first. When `cargo` is missing, or `rustc` is not the version pinned in `rust/rust-toolchain.toml`, it stops before the Swift build and before anything in `/Applications` is replaced, and prints the rustup install command:

```bash
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh
```

rustup installs the pinned toolchain the first time `cargo` runs inside `rust/`. CI installs the same pinned toolchain with the runner's rustup, then runs `cargo fmt`, `cargo clippy`, `cargo test` and `scripts/rust-licenses --check` before packaging, so a tagged release cannot ship a crate whose license is outside the allow list.

`relay-rs --version` prints the `CFBundleShortVersionString` and `CFBundleVersion` it was compiled with, read from `Info.plist` at build time. `services/app_signing.py check-helper` runs the packaged binary and fails the build unless that output matches the bundle's `Info.plist`; a signed build also requires Relay Runner's Developer ID signature on it. It also starts the packaged `relay-lipread` in its test mode, which needs no model, and fails unless the service answers `ready`. That service's runtime, MLX, needs one file besides the binary, its shaders, which ship as `Contents/Resources/mlx.metallib` (RR-657). To move to a newer Rust release, change `channel` in `rust/rust-toolchain.toml` and run `scripts/rust-licenses`.

### Preserve permissions across updates

Local builds automatically select the Developer ID Application certificate for Relay Runner's release team (`QK9K4AQRNH`). Without that certificate, the build stops before replacing anything. `SIGN_IDENTITY` can select a certificate explicitly, but the resulting app must still satisfy the release identity check. Certificate renewal within that team is supported; an app version or executable hash is never part of the release requirement.

`services/app_signing.py` validates the signed app and its compatibility with the installed app's designated requirement before a build refresh or preserving reinstall. Tagged release packaging also checks the release identity before creating archives. These checks apply equally to Codex and Claude because the app owns their Relay permissions.

Ad-hoc builds require `RELAY_ALLOW_ADHOC_SIGNING=1` (and `SIGN_IDENTITY=-` to force one when a certificate is available). They are isolated test artifacts: the build skips `/Applications`, and the preserving installer rejects them. Replacing an earlier ad-hoc install with a Developer ID build may need one final macOS permission grant; subsequent signed updates retain the same identity.

macOS stores the app's designated requirement with a permission grant. A changing ad-hoc signature cannot preserve it. See [Apple's code signing requirements reference](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements).

For the old-version to new-version update checklist, service lifecycle checks, Codex/Claude active-session behavior, and TCC attribution checks, see `docs/verification/RR-68-ota-update-lifecycle.md`.

Before promoting a release broadly, confirm the tag workflow completed asset upload, and notarization when it was requested:

```bash
gh run list --workflow build-dmg.yml --limit 5
```

Notarized artifacts should pass Gatekeeper assessment:

```bash
spctl -a -vv -t exec '/Applications/Relay Runner.app'
```

## Sparkle Key Rotation

Rotate Sparkle keys as a two-release process:

1. Generate a new EdDSA key pair with Sparkle's `generate_keys`.
2. Ship a bridge release that updates `SUPublicEDKey` to the new public key, but sign that release with the old private key so installed apps can verify it.
3. After the bridge release is installed, update `SPARKLE_ED_PRIVATE_KEY` to the new private key and sign future appcasts with it.

Do not change `SUPublicEDKey` and sign the same update only with the new private key; already-installed apps still verify the update with the old public key. Do not move `SUFeedURL` in the same bridge release unless the old feed remains available long enough for installed apps to cross the bridge.

## Clean-VM Release Check

Before each release, install the DMG on clean macOS virtual machines and take it from the download to the first spoken reply. A clean VM is a base Mac: Apple silicon, no Xcode or Command Line Tools (so `/usr/bin/git` is Apple's stub, which opens the tools dialog), no Homebrew, Python tools, Claude Code or Codex, Gatekeeper on and no Git identity. The [base-Mac harness](testing/base-mac-harness.md) simulates that on every pull request; this check is the real one.

### Tooling

`scripts/release-vm` drives [Tart](https://github.com/openai/tart), a command-line front end to Apple's Virtualization framework. It downloads a pinned Tart release, checks its SHA-256 and its Developer ID signature, and keeps Tart's home, the VMs, restore images, SSH key and logs in `~/Library/Caches/relay-release-vm` (`RELAY_VM_HOME` moves it), so nothing touches `~/.tart`, this Mac's Relay state or the installed app.

- **Licences.** Tart 2.42.0 is under FSL-1.1-ALv2, which permits internal use such as testing our own app; it would not permit offering Tart as a service. Apple's macOS licence allows up to two extra copies of macOS in virtual machines on an Apple-branded Mac for development and testing. The Virtualization framework also runs at most two macOS VMs at once, so run one or two at a time.
- **Why not prebuilt images.** Cirrus Labs' "vanilla" Tart images aren't base Macs: the Sonoma image installs the Command Line Tools and the macOS 27 image turns Gatekeeper off. `release-vm image` builds each base image from Apple's own restore image instead, then fails if it finds the Command Line Tools, Xcode, Homebrew or Gatekeeper off.
- **UTM** (Apache-2.0) runs the same framework but has no command for first-boot provisioning or fast copy-on-write clones, so it would leave more steps by hand.

The base images:

| Name | macOS | How it's made |
|---|---|---|
| `14.0` | 14.0 (23A344), the oldest Relay supports | Apple's restore image at a pinned URL and SHA-256 (about 14 GB). Setup Assistant is done by hand once, following the script's prompt. |
| `current` | The newest macOS this Mac can run as a guest, from Apple's catalogue | Tart's `latest` restore image (about 26 GB). On a macOS 27 host, macOS creates the account and turns on Remote Login itself (guest provisioning), so there is no Setup Assistant. |

Each image has an admin account `relayadmin` and a standard account `relayuser`, both with the password `relay` (`RELAY_VM_PASSWORD` changes it), Remote Login on for the script, and sleep off. Those are the only differences from a new Mac.

### Commands

```bash
scripts/release-vm tools                       # pinned Tart, once
scripts/release-vm image current               # base image, once per macOS release
scripts/release-vm image 14.0
scripts/release-vm reset current               # fresh copy-on-write clone of the base image (seconds)
scripts/release-vm start current               # opens the VM window
scripts/release-vm start current --proxy-only  # only an HTTP proxy on the host reaches the internet
scripts/release-vm copy-dmg current RelayRunner.dmg --user standard  # into Downloads, quarantined like a browser download
scripts/release-vm install-app current         # scripted drag to /Applications (admin runs only)
scripts/release-vm open-app current
scripts/release-vm check current --user standard  # what setup left behind, and any tools dialog
scripts/release-vm fill-disk current 200       # leaves about 200 MB free on the disk
scripts/release-vm free-disk current
scripts/release-vm stop current
```

`--proxy-only` starts `scripts/release-vm-proxy.py` on Tart's NAT gateway, sets it as the VM's web and secure web proxy, and loads a VM firewall that blocks everything else except DNS. The proxy logs every host the VM asks for to `state/relay-run-current.proxy.log` under `RELAY_VM_HOME`; a download that ignores the system proxy fails instead of slipping past. `fill-disk` turns off automatic macOS update downloads and writes fill files to `/Users/Shared/relay-low-disk` until about that much space is left; `free-disk` removes them. Copy the DMG and install the app before filling the disk.

### Runs for each release

Reset the VM before each run. Get the DMG from the release (`gh release download vX.Y.Z --repo matthewthomas94/relay-runner-updates --pattern RelayRunner.dmg`).

| Run | macOS | Account | Network | Provider |
|---|---|---|---|---|
| 1 | current | admin | normal | Claude |
| 2 | current | standard | normal | Codex |
| 3 | 14.0 | admin | normal | Codex |
| 4 | 14.0 | standard | normal | Claude |
| 5 | current | admin | proxy-only | Claude, then Codex after a reset |
| 6 | current | admin | `fill-disk 200` after installing the app | Claude |

### Checklist for each run

Scripted steps are marked (script). Record each result as pass, fail with what you saw, or not run.

1. (script) `reset`, then `start` with the run's network option, then `copy-dmg --user <account>`.
2. For the standard account, log out of Relay Admin in the VM and log in as Relay User.
3. Open `RelayRunner.dmg` from Downloads and drag Relay Runner to Applications. A standard account is asked for an administrator's name and password: enter `relayadmin` and `relay`. Admin runs may use `install-app` instead, except run 1.
4. Open Relay Runner from Applications. A notarized build gets Gatekeeper's downloaded-app prompt. A build without notarization is refused ("Not Opened") on current macOS until you choose Open Anyway in System Settings > Privacy & Security and enter an administrator's password, which a non-technical user won't find alone. Note which happened. (`install-app --skip-gatekeeper` removes the quarantine flag for scripted checks; it skips this step, so never use it on run 1.)
5. No "Install Command Line Developer Tools" dialog appears at any point in the run. `check` reports it too.
6. Onboarding: choose the run's provider. Setup shows byte progress for the voice model and the provider install and finishes with everything ready. It never offers Claude when Codex was chosen.
7. Each permission prompt appears once, names Relay Runner, and the matching System Settings pane shows Relay Runner on: Microphone, Speech Recognition (if asked), Accessibility, Screen Recording, Input Monitoring if offered. Note any prompt that names another app.
8. Sign in when asked, with the release tester's own Claude or ChatGPT subscription: Relay runs `claude auth login` or `codex login` in its embedded terminal. Never use an API key. Sign out again at the end of the run, or reset the VM.
9. Start Session (choose an agent). The greeting is spoken only after the provider has started.
10. Speak a request with the activation key (see the next section for keys and the microphone in a VM). The notch shows the transcript and a spoken reply plays. This is the first spoken reply.
11. Open the Workspace: the general-tasks board loads without a Git dialog and without re-running setup.
12. (script) `check --user <account>`: the provider's CLI is in place (Claude Code in `~/.local/bin`, Codex under `~/Library/Application Support/relay-runner/harnesses/codex`), the other provider's isn't, the orchestrator answers and the Command Line Tools are still absent.
13. Proxy-only run: setup and the reply work, and the proxy log lists every host Relay used. Anything that failed instead is a bug.
14. Low-disk run: the voice download stops with "this Mac is out of disk space". `free-disk`, then Try again resumes and setup finishes.

### Microphone and Caps Lock in a VM

- **Microphone.** Tart gives the VM a virtual sound device whose input is this Mac's microphone (unless `--no-audio`); macOS in the VM lists it as "Apple Virtual Sound Device", the default input and output. macOS asks this Mac to allow the microphone for the app that started Tart, usually Terminal; allow it. Inside the VM, Relay asks for the microphone as usual. Speak normally near this Mac. If no audio arrives, check System Settings > Privacy & Security > Microphone on the host first. The VM has no Neural Engine (no ANE driver in its I/O Registry), so speech recognition runs on the CPU and GPU and is slower than on a real Mac: judge that it works, not how fast.
- **Caps Lock.** Caps Lock is a toggle the host keeps, and macOS VMs have long been reported not to receive it. Treat Caps Lock activation as unproven in a VM: if pressing it doesn't open the mic, use the default hold-Control-and-Option activation for the run, and check Caps Lock activation on a physical Mac before the release.

### What the VM can't prove

- The Neural Engine, real speech latency and the physical microphone and speakers.
- Caps Lock activation, if the VM doesn't pass it through.
- Intel Macs, which Relay doesn't support, and macOS releases older than 14.0.
- iCloud, Apple Account and Find My state, which the VM skips.
- FileVault, managed (MDM) Macs and their profiles, and a real company proxy with authentication or TLS inspection; the proxy here is an unauthenticated one on the host.
- Sparkle updates from an earlier install; [RR-68](verification/RR-68-ota-update-lifecycle.md) covers those.
- Relay Remote pairing with a phone, which needs the iPhone on the VM's network.
