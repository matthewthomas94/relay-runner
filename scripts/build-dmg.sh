#!/bin/bash
# build-dmg.sh — Build Relay Runner.app and package release archives.
#
# Usage:
#   ./scripts/build-dmg.sh              # Release build + DMG + Sparkle zip
#   ./scripts/build-dmg.sh --debug      # Debug build + DMG + Sparkle zip
#   ./scripts/build-dmg.sh --app-only   # Signed local app; no archives or install
#
# Signing uses Relay Runner's Developer ID certificate automatically so local
# updates keep the same macOS permission identity as distributed releases:
#
#   SIGN_IDENTITY    Developer ID Application identity (e.g. "Developer ID
#                    Application: Jane Doe (TEAMID)"). Unset → discover the
#                    Relay Runner team's Developer ID in the keychain.
#   RELAY_ALLOW_ADHOC_SIGNING  Set to 1 for isolated ad-hoc test artifacts
#                    when no identity is available. Never refreshes /Applications.
#
#   NOTARY_PROFILE   notarytool keychain profile name (created once with
#                    `xcrun notarytool store-credentials <name>`). When set
#                    together with SIGN_IDENTITY, the app is notarised and
#                    stapled before creating the Sparkle zip; the final DMG is
#                    notarised and stapled too.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$PROJECT_ROOT"

APP_NAME="Relay Runner"
BUNDLE_ID="com.relayrunner.app"
DMG_NAME="RelayRunner"
SPARKLE_ZIP_NAME="RelayRunner"

CONFIG="release"
APP_ONLY=false
for argument in "$@"; do
    case "$argument" in
        --debug) CONFIG="debug" ;;
        --app-only) APP_ONLY=true ;;
    esac
done

BUILD_DIR="$PROJECT_ROOT/.build/$CONFIG"
DIST_DIR="$PROJECT_ROOT/dist"
APP_DIR="$DIST_DIR/$APP_NAME.app"
INSTALLED="/Applications/$APP_NAME.app"

# Resolve before building. Never silently replace a stable TCC identity with
# an ad-hoc signature whose designated requirement changes on every rebuild.
SIGN_IDENTITY="$(python3 "$PROJECT_ROOT/services/app_signing.py" identity)"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"

# The Cargo workspace in rust/ builds the relay-rs helper with the toolchain
# pinned in rust/rust-toolchain.toml. Check for it before the Swift build, so a
# missing or different toolchain stops here with nothing built or replaced.
# rustup selects the pinned toolchain from the working directory, which is why
# every Rust command runs inside rust/.
RUST_DIR="$PROJECT_ROOT/rust"
RUST_TARGET="aarch64-apple-darwin"
RUST_PINNED="$(sed -n 's/^channel = "\(.*\)"$/\1/p' "$RUST_DIR/rust-toolchain.toml")"
RUSTUP_INSTALL="curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh"
if ! command -v cargo >/dev/null 2>&1 || ! command -v rustc >/dev/null 2>&1; then
    echo "error: Rust toolchain not found; cargo and rustc must be on PATH to build rust/." >&2
    echo "Install rustup, which then installs the pinned Rust $RUST_PINNED on first use:" >&2
    echo "    $RUSTUP_INSTALL" >&2
    exit 1
fi
RUST_FOUND="$(cd "$RUST_DIR" && rustc --version | awk '{print $2}')"
if [ "$RUST_FOUND" != "$RUST_PINNED" ]; then
    echo "error: rust/rust-toolchain.toml pins Rust $RUST_PINNED, but rustc on PATH is $RUST_FOUND." >&2
    echo "Install rustup and put ~/.cargo/bin ahead of other Rust installs on PATH; it selects the pinned toolchain:" >&2
    echo "    $RUSTUP_INSTALL" >&2
    exit 1
fi

remove_tree() {
    local path="$1"
    if [ -e "$path" ]; then
        chmod -R u+w "$path" 2>/dev/null || true
        rm -rf "$path"
    fi
}

submit_notarization() {
    local path="$1"
    local label="$2"
    local log_path="$DIST_DIR/notary-$label.log"
    local submit_failed=0
    rm -f "$log_path"

    if ! xcrun notarytool submit "$path" \
        --keychain-profile "$NOTARY_PROFILE" \
        --wait 2>&1 | tee "$log_path"; then
        submit_failed=1
    fi

    local submission_id=""
    submission_id="$(awk '/id:/ { print $2 }' "$log_path" | tail -n 1)"

    if [ "$submit_failed" -ne 0 ] || ! grep -q "status: Accepted" "$log_path"; then
        echo "error: notarisation failed for $path" >&2
        if [ -n "$submission_id" ]; then
            echo "==> Notary log for $submission_id" >&2
            xcrun notarytool log "$submission_id" \
                --keychain-profile "$NOTARY_PROFILE" || true
        fi
        exit 1
    fi
}

stapler_with_retry() {
    local attempt status
    for attempt in 1 2 3 4 5; do
        if xcrun stapler "$@"; then
            return 0
        else
            status=$?
        fi
        # After notarisation is accepted, Apple's ticket service can still
        # return EX_NOHOST (68) for a dropped connection or delayed ticket.
        if [ "$status" -ne 68 ] || [ "$attempt" -eq 5 ]; then
            return "$status"
        fi
        echo "==> Apple's ticket service is unavailable; retrying stapler in $((attempt * 5)) seconds..." >&2
        sleep "$((attempt * 5))"
    done
}

echo "==> Building ($CONFIG)..."
if [ "$CONFIG" = "release" ]; then
    swift build -c "$CONFIG" -Xswiftc -g
else
    swift build -c "$CONFIG"
fi

echo "==> Building Rust workspace (release, $RUST_TARGET)..."
(cd "$RUST_DIR" && cargo build --release --locked --target "$RUST_TARGET")

# Relay Desktop bundles the pinned vercel-labs/agent-desktop release. The fetch
# script verifies the archive and license against their pinned SHA-256 before
# anything is extracted.
echo "==> Fetching agent-desktop (Relay Desktop)..."
AGENT_DESKTOP_DIR="$("$SCRIPT_DIR/fetch-agent-desktop.sh")"

# RR-569: Relay ships its own Git, built from the pinned, checksum-verified
# source, so a Mac without Apple's command line developer tools never runs the
# /usr/bin/git launcher. The user's own Git still wins when they have one.
echo "==> Building Git (bundled for Macs without the developer tools)..."
GIT_BUILD_DIR="$("$SCRIPT_DIR/build-git.sh")"
GIT_SOURCE_TARBALL="$(find "$GIT_BUILD_DIR" -maxdepth 1 -name 'git-*.tar.xz' -print -quit)"

echo "==> Creating app bundle..."
remove_tree "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Frameworks"
mkdir -p "$APP_DIR/Contents/Resources"
mkdir -p "$APP_DIR/Contents/SharedSupport/services"
mkdir -p "$APP_DIR/Contents/SharedSupport/scripts"

# Binary
cp "$BUILD_DIR/relay-runner" "$APP_DIR/Contents/MacOS/relay-runner"

# Sparkle framework for in-app updates. SwiftPM keeps binary target artifacts
# outside the app bundle, so copy the resolved framework into the standard
# runtime location before signing the bundle.
SPARKLE_FRAMEWORK="$(find "$PROJECT_ROOT/.build/artifacts" "$BUILD_DIR" \
    -maxdepth 8 -type d -name "Sparkle.framework" -print -quit 2>/dev/null || true)"
if [ -z "$SPARKLE_FRAMEWORK" ]; then
    echo "error: Sparkle.framework not found after swift build" >&2
    exit 1
fi
ditto "$SPARKLE_FRAMEWORK" "$APP_DIR/Contents/Frameworks/Sparkle.framework"
if ! otool -l "$APP_DIR/Contents/MacOS/relay-runner" | grep -q "@executable_path/../Frameworks"; then
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP_DIR/Contents/MacOS/relay-runner"
fi

# Helper binary: Relay Actions MCP server. Spawned by the active agent session
# and registered by scripts/relay-bridge. It remains a protocol adapter; the
# Accessibility-gated input work is forwarded to the menu-bar app so TCC
# attribution belongs to Relay Runner.
cp "$BUILD_DIR/relay-actions-mcp" "$APP_DIR/Contents/MacOS/relay-actions-mcp"

# Helper binary: Relay Vision MCP server. The screenshot observation tool,
# split out of relay-actions in RR-10. It forwards ScreenCaptureKit work to
# the menu-bar app so Screen Recording prompts/checks target Relay Runner.
cp "$BUILD_DIR/relay-vision-mcp" "$APP_DIR/Contents/MacOS/relay-vision-mcp"

# Helper binary: Relay Desktop MCP server, plus the vercel-labs/agent-desktop
# CLI and its macOS helper it forwards to (Apache-2.0; see
# THIRD_PARTY_NOTICES.md). Relay Runner.app runs the CLI as its own child so
# Accessibility belongs to the app, and the helper must sit beside the CLI.
cp "$BUILD_DIR/relay-desktop-mcp" "$APP_DIR/Contents/MacOS/relay-desktop-mcp"
cp "$AGENT_DESKTOP_DIR/agent-desktop" "$APP_DIR/Contents/MacOS/agent-desktop"
cp "$AGENT_DESKTOP_DIR/agent-desktop-macos-helper" "$APP_DIR/Contents/MacOS/agent-desktop-macos-helper"
chmod 755 "$APP_DIR/Contents/MacOS/agent-desktop" "$APP_DIR/Contents/MacOS/agent-desktop-macos-helper"

# Helper binary: Relay App MCP server (RR-459). It forwards each command to the
# menu-bar app's owner-only command socket, which performs it.
cp "$BUILD_DIR/relay-app-mcp" "$APP_DIR/Contents/MacOS/relay-app-mcp"

# Helper binary: Relay Orchestrator MCP server, the Swift proxy registered with
# the provider CLIs. The daemon itself runs under launchd via
# scripts/relay-orchestrator.
cp "$BUILD_DIR/relay-orchestrator-mcp" "$APP_DIR/Contents/MacOS/relay-orchestrator-mcp"

# Helper binary: Relay Remote forced command. OpenSSH runs it (via the per-user
# shim) for a paired device's key; it copies NDJSON between the SSH channel and
# the bridge's local Unix socket.
cp "$BUILD_DIR/relay-remote-shell" "$APP_DIR/Contents/MacOS/relay-remote-shell"

# Helper binary: relay-rs, built above from the Cargo workspace in rust/
# (RR-475). It reports the bundle version it was compiled with, which
# app_signing.py check-helper compares with this bundle's Info.plist.
cp "$RUST_DIR/target/$RUST_TARGET/release/relay-rs" "$APP_DIR/Contents/MacOS/relay-rs"
# Speech service: relay-speech, from the same workspace (RR-481). It links ONNX
# Runtime statically, so there is no library beside it to bundle or sign. The
# bridge, the tutorial voice and the Settings preview run it.
cp "$RUST_DIR/target/$RUST_TARGET/release/relay-speech" "$APP_DIR/Contents/MacOS/relay-speech"
# Orchestrator daemon: relay-orchestrator, from the same workspace (RR-500).
# scripts/relay-orchestrator runs it under launchd.
cp "$RUST_DIR/target/$RUST_TARGET/release/relay-orchestrator" "$APP_DIR/Contents/MacOS/relay-orchestrator"
# Lip-reading service: relay-lipread, from the same workspace (RR-657). MLX and
# ONNX Runtime are linked statically. MLX's shaders are the one file it needs
# besides; they go in Resources, where the binary looks for them, because
# codesign takes every file in Contents/MacOS for code. The build puts them
# where MLX_RS_METAL_PATH in rust/.cargo/config.toml says. The model is not
# bundled.
cp "$RUST_DIR/target/$RUST_TARGET/release/relay-lipread" "$APP_DIR/Contents/MacOS/relay-lipread"
cp "$RUST_DIR/target/mlx/mlx.metallib" "$APP_DIR/Contents/Resources/mlx.metallib"

# Keep Awake power helper (RR-437). A root launchd daemon registered with
# SMAppService from Contents/Library/LaunchDaemons; its BundleProgram points at
# Contents/MacOS. The user allows it once in System Settings, then Keep Awake
# disables and restores sleep through its fixed XPC interface without prompts.
cp "$BUILD_DIR/relay-power-helper" "$APP_DIR/Contents/MacOS/relay-power-helper"
mkdir -p "$APP_DIR/Contents/Library/LaunchDaemons"
cp "$PROJECT_ROOT/scripts/LaunchDaemons/com.relayrunner.app.power-helper.plist" \
    "$APP_DIR/Contents/Library/LaunchDaemons/"

# Retain private symbols for every shipped Swift executable. The UUID check is
# the release contract: a dSYM is useful only when its DWARF UUID exactly
# matches the packaged Mach-O. Symbols are uploaded as a private CI artifact,
# never added to the public Sparkle release.
DSYM_DIR="$DIST_DIR/dSYMs"
remove_tree "$DSYM_DIR"
mkdir -p "$DSYM_DIR"
for binary in relay-runner relay-actions-mcp relay-vision-mcp relay-desktop-mcp relay-app-mcp relay-orchestrator-mcp relay-remote-shell relay-power-helper; do
    binary_path="$APP_DIR/Contents/MacOS/$binary"
    dsym_path="$DSYM_DIR/$binary.dSYM"
    xcrun dsymutil "$binary_path" -o "$dsym_path"
    binary_uuids="$(xcrun dwarfdump --uuid "$binary_path" | awk '{print $2}' | sort)"
    dsym_uuids="$(xcrun dwarfdump --uuid "$dsym_path" | awk '{print $2}' | sort)"
    if [ -z "$binary_uuids" ] || [ "$binary_uuids" != "$dsym_uuids" ]; then
        echo "error: dSYM UUID mismatch for $binary" >&2
        exit 1
    fi
done
rm -f "$DIST_DIR/RelayRunner-dSYMs.zip"
ditto -c -k --keepParent "$DSYM_DIR" "$DIST_DIR/RelayRunner-dSYMs.zip"

# App icon: compile AppIcon.iconset into AppIcon.icns via macOS iconutil.
ICONSET_SRC="$PROJECT_ROOT/assets/AppIcon.iconset"
if [ -d "$ICONSET_SRC" ]; then
    echo "==> Building AppIcon.icns..."
    iconutil -c icns "$ICONSET_SRC" -o "$APP_DIR/Contents/Resources/AppIcon.icns"
else
    echo "warning: $ICONSET_SRC not found; app will have no icon"
fi

# Info.plist
cp "$PROJECT_ROOT/Info.plist" "$APP_DIR/Contents/Info.plist"

# Add CFBundleExecutable if not present
if ! /usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$APP_DIR/Contents/Info.plist" 2>/dev/null; then
    /usr/libexec/PlistBuddy -c "Add :CFBundleExecutable string relay-runner" "$APP_DIR/Contents/Info.plist"
fi

# SPM resource bundle (contains asset catalog)
RESOURCE_BUNDLE="$BUILD_DIR/relay-runner_relay-runner.bundle"
if [ -d "$RESOURCE_BUNDLE" ]; then
    cp -R "$RESOURCE_BUNDLE" "$APP_DIR/Contents/Resources/"

    # SPM doesn't compile .xcassets — run actool so Image("TrayIcon") etc. resolve at runtime.
    COPIED_BUNDLE="$APP_DIR/Contents/Resources/relay-runner_relay-runner.bundle"
    XCASSETS="$COPIED_BUNDLE/Assets.xcassets"
    if [ -d "$XCASSETS" ]; then
        echo "==> Compiling Assets.xcassets..."
        xcrun actool "$XCASSETS" \
            --compile "$COPIED_BUNDLE" \
            --platform macosx \
            --minimum-deployment-target 13.0 \
            --output-partial-info-plist /tmp/relay-runner-actool.plist \
            > /dev/null
        rm -rf "$XCASSETS"
    fi
fi

# SwiftTerm ships its optional Metal shaders as an SPM resource bundle. The
# embedded terminal currently uses the Core Graphics renderer, but packaging
# the bundle keeps the dependency complete and allows a later renderer switch
# without a release-only resource failure.
SWIFTTERM_RESOURCE_BUNDLE="$BUILD_DIR/SwiftTerm_SwiftTerm.bundle"
if [ -d "$SWIFTTERM_RESOURCE_BUNDLE" ]; then
    cp -R "$SWIFTTERM_RESOURCE_BUNDLE" "$APP_DIR/Contents/Resources/"
else
    echo "error: SwiftTerm resource bundle not found after swift build" >&2
    exit 1
fi

# License and attribution files ship inside every app, including ad-hoc local
# packages. Copy the resolved Swift checkout licenses rather than maintaining
# partial copies that can drift from Package.resolved.
if [ ! -f "$PROJECT_ROOT/LICENSE" ] || [ ! -f "$PROJECT_ROOT/THIRD_PARTY_NOTICES.md" ]; then
    echo "error: project license or third-party notices are missing" >&2
    exit 1
fi
cp "$PROJECT_ROOT/LICENSE" "$APP_DIR/Contents/Resources/LICENSE.txt"
cp "$PROJECT_ROOT/THIRD_PARTY_NOTICES.md" \
    "$APP_DIR/Contents/Resources/THIRD_PARTY_NOTICES.md"

THIRD_PARTY_LICENSES_DIR="$APP_DIR/Contents/Resources/ThirdPartyLicenses"
mkdir -p "$THIRD_PARTY_LICENSES_DIR"
DEPENDENCY_LICENSE_COUNT=0
for DEPENDENCY_DIR in "$PROJECT_ROOT"/.build/checkouts/*; do
    [ -d "$DEPENDENCY_DIR" ] || continue
    DEPENDENCY_LICENSE="$(find "$DEPENDENCY_DIR" -maxdepth 2 -type f \
        \( -iname 'LICENSE*' -o -iname 'COPYING*' \) -print -quit)"
    if [ -z "$DEPENDENCY_LICENSE" ]; then
        echo "error: no license found for resolved dependency $(basename "$DEPENDENCY_DIR")" >&2
        exit 1
    fi
    cp "$DEPENDENCY_LICENSE" \
        "$THIRD_PARTY_LICENSES_DIR/$(basename "$DEPENDENCY_DIR").txt"
    DEPENDENCY_LICENSE_COUNT=$((DEPENDENCY_LICENSE_COUNT + 1))
    DEPENDENCY_NOTICE="$(find "$DEPENDENCY_DIR" -maxdepth 2 -type f \
        -iname 'NOTICE*' -print -quit)"
    if [ -n "$DEPENDENCY_NOTICE" ]; then
        cp "$DEPENDENCY_NOTICE" \
            "$THIRD_PARTY_LICENSES_DIR/$(basename "$DEPENDENCY_DIR")-NOTICE.txt"
    fi
done
if [ "$DEPENDENCY_LICENSE_COUNT" -eq 0 ]; then
    echo "error: no resolved dependency licenses were copied" >&2
    exit 1
fi
# agent-desktop is a downloaded release, not a SwiftPM checkout, so its
# verified LICENSE is copied from the fetch cache.
cp "$AGENT_DESKTOP_DIR/LICENSE" "$THIRD_PARTY_LICENSES_DIR/agent-desktop.txt"

# MLX and the C++ it compiles into relay-lipread are fetched by its build, so
# their licenses are copied from the sources that build used: the newest, when
# an earlier build of another version is still there. PocketFFT's is only in
# THIRD_PARTY_NOTICES.md, as it comes without a license file.
MLX_BUILD_DIR="$(ls -td "$RUST_DIR/target/$RUST_TARGET/release/build"/mlx-sys-*/out/build | sed -n 1p)"
MLX_C_DIR="$(sed -n 's/^CMAKE_HOME_DIRECTORY:INTERNAL=//p' "$MLX_BUILD_DIR/CMakeCache.txt")"
cp "$MLX_C_DIR/LICENSE" "$THIRD_PARTY_LICENSES_DIR/mlx-c.txt"
for MLX_SOURCE in mlx fmt json metal_cpp gguflib; do
    MLX_LICENSE="$(find "$MLX_BUILD_DIR/_deps/$MLX_SOURCE-src" -maxdepth 1 -type f -iname 'LICENSE*' -print -quit)"
    if [ -z "$MLX_LICENSE" ]; then
        echo "error: no license found for $MLX_SOURCE, which relay-lipread links" >&2
        exit 1
    fi
    cp "$MLX_LICENSE" "$THIRD_PARTY_LICENSES_DIR/$MLX_SOURCE.txt"
done

# Relay's Git (GPLv2, run as a separate program). The tree carries COPYING,
# LGPL-2.1 and SOURCE.txt with the source link; the exact source tarball goes
# beside the release archives so it is published with them.
ditto "$GIT_BUILD_DIR/git" "$APP_DIR/Contents/Resources/git"
cp "$GIT_BUILD_DIR/git/COPYING" "$THIRD_PARTY_LICENSES_DIR/git.txt"
rm -f "$DIST_DIR"/git-*.tar.xz
cp "$GIT_SOURCE_TARBALL" "$DIST_DIR/"

# Worker prompt templates the orchestrator daemon reads from
# SharedSupport/services. Since RR-487 the bundle ships no Python: every
# service is a Rust or Swift binary in Contents/MacOS.
for f in orchestrator_workflow.md orchestrator_artifact_workflow.md; do
    cp "$PROJECT_ROOT/services/$f" "$APP_DIR/Contents/SharedSupport/services/"
done
chmod -R a-w "$APP_DIR/Contents/SharedSupport/services"

# Scripts
cp "$PROJECT_ROOT/scripts/relay-bridge" "$APP_DIR/Contents/SharedSupport/scripts/"
chmod +x "$APP_DIR/Contents/SharedSupport/scripts/relay-bridge"
cp "$PROJECT_ROOT/scripts/relay-orchestrator" "$APP_DIR/Contents/SharedSupport/scripts/"
chmod +x "$APP_DIR/Contents/SharedSupport/scripts/relay-orchestrator"
cp "$PROJECT_ROOT/scripts/relay-artifact-migrate" "$APP_DIR/Contents/SharedSupport/scripts/"
chmod +x "$APP_DIR/Contents/SharedSupport/scripts/relay-artifact-migrate"
cp "$PROJECT_ROOT/scripts/relay-ticket-history" "$APP_DIR/Contents/SharedSupport/scripts/"
chmod +x "$APP_DIR/Contents/SharedSupport/scripts/relay-ticket-history"
cp "$PROJECT_ROOT/scripts/relay-work-style" "$APP_DIR/Contents/SharedSupport/scripts/"
chmod +x "$APP_DIR/Contents/SharedSupport/scripts/relay-work-style"
cp "$PROJECT_ROOT/scripts/relay-runner-fresh-install" "$APP_DIR/Contents/SharedSupport/scripts/"
chmod +x "$APP_DIR/Contents/SharedSupport/scripts/relay-runner-fresh-install"
cp "$PROJECT_ROOT/scripts/relay-artifact-verify" "$APP_DIR/Contents/SharedSupport/scripts/"
chmod +x "$APP_DIR/Contents/SharedSupport/scripts/relay-artifact-verify"
cp "$PROJECT_ROOT/scripts/relay-artifact-rollout" "$APP_DIR/Contents/SharedSupport/scripts/"
chmod +x "$APP_DIR/Contents/SharedSupport/scripts/relay-artifact-rollout"

# Acceptance for RR-487: nothing in the bundle needs Python.
BUNDLED_PYTHON="$(find "$APP_DIR" \( -name '*.py' -o -name '*.pyc' -o -name 'requirements*.txt' \) -print)"
if [ -n "$BUNDLED_PYTHON" ]; then
    echo "error: the app bundle must not contain Python files:" >&2
    printf '%s\n' "$BUNDLED_PYTHON" >&2
    exit 1
fi

echo "==> Code signing..."

ENTITLEMENTS="$PROJECT_ROOT/scripts/relay-runner.entitlements"

if [ -n "$SIGN_IDENTITY" ]; then
    if [ ! -f "$ENTITLEMENTS" ]; then
        echo "error: SIGN_IDENTITY set but $ENTITLEMENTS not found" >&2
        exit 1
    fi
    # Sign nested Mach-O content first (inside-out is required by codesign).
    # The shell scripts in SharedSupport need no signing; every Mach-O
    # executable, dylib and framework below does.
    echo "  identity: $SIGN_IDENTITY"
    # Any embedded frameworks / dylibs (FluidAudio ships .dylibs via SPM plugins).
    # Sparkle's framework also contains nested apps, XPC services, and helper
    # executables. Sign all nested code deepest-first so the enclosing bundle
    # seals are created after their children have Developer ID signatures.
    {
        find "$APP_DIR/Contents/Frameworks" \
            \( -name "*.app" -o -name "*.xpc" -o -name "*.framework" -o -name "*.dylib" \) \
            -print
        find "$APP_DIR/Contents/Frameworks" -type f -perm +111 -print | while IFS= read -r f; do
            if file "$f" | grep -q 'Mach-O'; then
                printf '%s\n' "$f"
            fi
        done
    } | awk '{ print length($0) "\t" $0 }' \
        | sort -rn \
        | cut -f2- \
        | awk '!seen[$0]++' \
        | while IFS= read -r f; do
            codesign --force --timestamp --options runtime \
                --sign "$SIGN_IDENTITY" "$f"
          done
    # Helper binaries (MCP servers). No entitlements — TCC permissions inherit
    # from the bundle's bundle-id at first prompt. Still needs hardened runtime
    # + timestamp for notarisation.
    codesign --force --timestamp --options runtime \
        --sign "$SIGN_IDENTITY" \
        "$APP_DIR/Contents/MacOS/relay-actions-mcp"
    codesign --force --timestamp --options runtime \
        --sign "$SIGN_IDENTITY" \
        "$APP_DIR/Contents/MacOS/relay-vision-mcp"
    codesign --force --timestamp --options runtime \
        --sign "$SIGN_IDENTITY" \
        "$APP_DIR/Contents/MacOS/relay-desktop-mcp"
    codesign --force --timestamp --options runtime \
        --sign "$SIGN_IDENTITY" \
        "$APP_DIR/Contents/MacOS/relay-app-mcp"
    # The agent-desktop release binaries arrive ad-hoc linker-signed; they are
    # re-signed with the same Developer ID and hardened runtime so the bundle
    # notarises and Gatekeeper accepts them as part of Relay Runner.
    codesign --force --timestamp --options runtime \
        --sign "$SIGN_IDENTITY" \
        "$APP_DIR/Contents/MacOS/agent-desktop"
    codesign --force --timestamp --options runtime \
        --sign "$SIGN_IDENTITY" \
        "$APP_DIR/Contents/MacOS/agent-desktop-macos-helper"
    # Relay's Git: each of its programs is signed with the same Developer ID
    # and hardened runtime, so it notarises with the app and Gatekeeper
    # accepts it. Its symlinks and scripts are sealed as resources.
    find "$APP_DIR/Contents/Resources/git" -type f -perm +111 -print | while IFS= read -r f; do
        if file "$f" | grep -q 'Mach-O'; then
            codesign --force --timestamp --options runtime \
                --sign "$SIGN_IDENTITY" "$f"
        fi
    done
    codesign --force --timestamp --options runtime \
        --sign "$SIGN_IDENTITY" \
        "$APP_DIR/Contents/MacOS/relay-orchestrator-mcp"
    codesign --force --timestamp --options runtime \
        --sign "$SIGN_IDENTITY" \
        "$APP_DIR/Contents/MacOS/relay-remote-shell"
    # relay-orchestrator, the daemon, is built from rust/ and signed like the
    # other Rust helpers below.
    codesign --force --timestamp --options runtime \
        --sign "$SIGN_IDENTITY" \
        "$APP_DIR/Contents/MacOS/relay-orchestrator"
    # relay-lipread is built here too. It needs no entitlement: Metal compiles
    # its shaders in a system process.
    codesign --force --timestamp --options runtime \
        --sign "$SIGN_IDENTITY" \
        "$APP_DIR/Contents/MacOS/relay-lipread"
    # relay-speech is built here too, and is signed the same way.
    codesign --force --timestamp --options runtime \
        --sign "$SIGN_IDENTITY" \
        "$APP_DIR/Contents/MacOS/relay-speech"
    # relay-rs is built here, not downloaded, and is signed like the other
    # helpers: hardened runtime, timestamp, no entitlements.
    codesign --force --timestamp --options runtime \
        --sign "$SIGN_IDENTITY" \
        "$APP_DIR/Contents/MacOS/relay-rs"
    # The power helper's identifier is part of the requirement the app checks
    # before trusting its replies, so it is set explicitly rather than taken
    # from the file name.
    codesign --force --timestamp --options runtime \
        --identifier com.relayrunner.app.power-helper \
        --sign "$SIGN_IDENTITY" \
        "$APP_DIR/Contents/MacOS/relay-power-helper"
    # Main executable last, with entitlements + hardened runtime.
    codesign --force --timestamp --options runtime \
        --entitlements "$ENTITLEMENTS" \
        --sign "$SIGN_IDENTITY" \
        "$APP_DIR/Contents/MacOS/relay-runner"
    # Outer bundle seal — must be signed after everything nested is signed.
    codesign --force --timestamp --options runtime \
        --entitlements "$ENTITLEMENTS" \
        --sign "$SIGN_IDENTITY" \
        "$APP_DIR"
else
    echo "  (explicit ad-hoc test artifact — permissions will not survive rebuilds;"
    echo "   the installed app will not be replaced)"
    codesign --force --deep --sign - "$APP_DIR"
fi
# Verify. `--deep --strict` catches unsigned nested components that
# would otherwise be rejected at notarisation / Gatekeeper time.
codesign --verify --deep --strict --verbose=2 "$APP_DIR"
# The helper's launchd metadata must match the identifiers compiled into the
# app and helper, relay-rs must run and report this bundle's version, and
# relay-lipread must start and answer in its test mode; a signed build also
# checks the helpers' Developer ID identities.
python3 "$PROJECT_ROOT/services/app_signing.py" check-helper "$APP_DIR"
if [ -n "$SIGN_IDENTITY" ]; then
    python3 "$PROJECT_ROOT/services/app_signing.py" verify "$APP_DIR"
fi

if [ "$APP_ONLY" = true ]; then
    echo "==> Local app ready: $APP_DIR"
    exit 0
fi

# Notarise and staple the app bundle before creating the Sparkle archive.
# Sparkle validates the downloaded app with Gatekeeper after extraction; if CI
# publishes before Apple's ticket is accepted, users can hit an update failure
# even though the EdDSA archive signature is correct.
if [ -n "$SIGN_IDENTITY" ] && [ -n "$NOTARY_PROFILE" ]; then
    APP_NOTARY_ZIP="$DIST_DIR/$SPARKLE_ZIP_NAME-app-notary.zip"
    rm -f "$APP_NOTARY_ZIP"
    echo "==> Creating app notarisation archive..."
    (cd "$DIST_DIR" && ditto -c -k --keepParent --sequesterRsrc --zlibCompressionLevel 9 \
        "$APP_NAME.app" "$(basename "$APP_NOTARY_ZIP")")

    echo "==> Submitting app for notarisation (profile: $NOTARY_PROFILE)..."
    submit_notarization "$APP_NOTARY_ZIP" "app"

    echo "==> Stapling app notarisation ticket..."
    stapler_with_retry staple "$APP_DIR"
    stapler_with_retry validate "$APP_DIR"
    spctl -a -vv -t exec "$APP_DIR"
    rm -f "$APP_NOTARY_ZIP"
elif [ -n "$SIGN_IDENTITY" ]; then
    echo "  (SIGN_IDENTITY set but NOTARY_PROFILE unset — skipping notarisation."
    echo "   The app, DMG, and Sparkle zip are signed but not notarised, so Gatekeeper will warn users.)"
fi

echo "==> Creating Sparkle update archive..."
SPARKLE_ZIP="$DIST_DIR/$SPARKLE_ZIP_NAME.zip"
rm -f "$SPARKLE_ZIP"
(cd "$DIST_DIR" && ditto -c -k --keepParent --sequesterRsrc --zlibCompressionLevel 9 \
    "$APP_NAME.app" "$SPARKLE_ZIP_NAME.zip")

ZIP_SIZE_BYTES=$(stat -f%z "$SPARKLE_ZIP")
if [ "$ZIP_SIZE_BYTES" -lt 1000000 ]; then
    echo "error: created Sparkle zip is unexpectedly small (${ZIP_SIZE_BYTES} bytes); packaging failed." >&2
    exit 1
fi

ZIP_CHECK_DIR="$DIST_DIR/.sparkle-zip-check"
remove_tree "$ZIP_CHECK_DIR"
mkdir -p "$ZIP_CHECK_DIR"
ditto -x -k "$SPARKLE_ZIP" "$ZIP_CHECK_DIR"
if [ ! -d "$ZIP_CHECK_DIR/$APP_NAME.app" ]; then
    echo "error: Sparkle zip does not contain $APP_NAME.app at the archive root." >&2
    exit 1
fi
remove_tree "$ZIP_CHECK_DIR"

echo "==> Creating DMG..."
rm -f "$DIST_DIR/$DMG_NAME.dmg"

DMG_BG_SRC="$PROJECT_ROOT/assets/dmg-background.tiff"
if [ ! -f "$DMG_BG_SRC" ]; then
    echo "==> Generating DMG background..."
    python3 "$PROJECT_ROOT/scripts/generate-dmg-background.py"
fi

# dmgbuild writes the styled .DS_Store layout (background, icon
# position, window dimensions) directly via
# the `ds_store` Python library — no Finder, no AppleScript, no Apple
# Events / TCC grants needed. Same output locally and on CI.
#
# Apple's Xcode-bundled `/usr/bin/python3` ships with a too-old pip
# that can't install dmgbuild, so users typically have it on a
# Homebrew or python.org interpreter. Probe common locations until we
# find one with the module importable.
DMGBUILD_PYTHON=""
for __py in python3 /opt/homebrew/bin/python3 /usr/local/bin/python3 python; do
    if command -v "$__py" >/dev/null 2>&1 && \
       "$__py" -c 'import dmgbuild' >/dev/null 2>&1; then
        DMGBUILD_PYTHON="$__py"
        break
    fi
done
if [ -z "$DMGBUILD_PYTHON" ]; then
    echo "error: dmgbuild not installed on any python found on PATH." >&2
    echo "Install it with one of:" >&2
    echo "    pip3 install --user --break-system-packages dmgbuild" >&2
    echo "    /opt/homebrew/bin/python3 -m pip install --user --break-system-packages dmgbuild" >&2
    echo "    brew install pipx && pipx install dmgbuild" >&2
    exit 1
fi

RELAY_PROJECT_ROOT="$PROJECT_ROOT" "$DMGBUILD_PYTHON" -m dmgbuild \
    -s "$PROJECT_ROOT/scripts/dmgbuild-settings.py" \
    "$APP_NAME" \
    "$DIST_DIR/$DMG_NAME.dmg"

DMG_SIZE_BYTES=$(stat -f%z "$DIST_DIR/$DMG_NAME.dmg")
if [ "$DMG_SIZE_BYTES" -lt 1000000 ]; then
    echo "error: created DMG is unexpectedly small (${DMG_SIZE_BYTES} bytes); packaging failed." >&2
    exit 1
fi

# Sign the DMG itself. Apple accepts unsigned DMGs into notarisation so this
# isn't strictly required, but a signed DMG passes Gatekeeper assessment
# directly (`spctl -a -t open --context context:primary-signature`) and
# survives renames + re-distribution without breaking the trust chain.
# Ad-hoc builds skip this — there's no identity to sign with.
if [ -n "$SIGN_IDENTITY" ]; then
    echo "==> Signing DMG..."
    codesign --force --timestamp \
        --sign "$SIGN_IDENTITY" \
        "$DIST_DIR/$DMG_NAME.dmg"
    codesign --verify --verbose=2 "$DIST_DIR/$DMG_NAME.dmg"
fi

# Notarisation: the app bundle was already notarised and stapled before the
# Sparkle zip was created. The DMG itself also needs a notarisation ticket so
# first-install downloads pass Gatekeeper without a slow online lookup.
if [ -n "$SIGN_IDENTITY" ] && [ -n "$NOTARY_PROFILE" ]; then
    echo "==> Submitting DMG for notarisation (profile: $NOTARY_PROFILE)..."
    submit_notarization "$DIST_DIR/$DMG_NAME.dmg" "dmg"
    echo "==> Stapling DMG notarisation ticket..."
    stapler_with_retry staple "$DIST_DIR/$DMG_NAME.dmg"
    stapler_with_retry validate "$DIST_DIR/$DMG_NAME.dmg"
elif [ -n "$SIGN_IDENTITY" ]; then
    echo "  (SIGN_IDENTITY set but NOTARY_PROFILE unset — skipping notarisation."
    echo "   The DMG and Sparkle zip are signed but not notarised, so Gatekeeper will warn users.)"
fi

# If the app is already installed under /Applications, refresh it so this
# rebuild is what Spotlight, the Dock and Cmd-Tab actually see.
if [ "${RELAY_SKIP_APPLICATIONS_REFRESH:-0}" = "1" ]; then
    echo "==> Skipping installed app refresh (RELAY_SKIP_APPLICATIONS_REFRESH=1)."
elif [ -z "$SIGN_IDENTITY" ]; then
    echo "==> Skipping installed app refresh for an ad-hoc test artifact."
elif [ -d "$INSTALLED" ]; then
    python3 "$PROJECT_ROOT/services/app_signing.py" verify "$APP_DIR" --installed "$INSTALLED"
    echo "==> Updating installed copy at $INSTALLED..."
    remove_tree "$INSTALLED"
    cp -R "$APP_DIR" "$INSTALLED"
    mdimport "$INSTALLED"
fi

echo ""
echo "==> Done!"
echo "    App:  $APP_DIR"
echo "    DMG:  $DIST_DIR/$DMG_NAME.dmg"
echo "    Zip:  $SPARKLE_ZIP"
echo ""
echo "    Size: $(du -sh "$DIST_DIR/$DMG_NAME.dmg" | cut -f1)"
echo "    Zip:  $(du -sh "$SPARKLE_ZIP" | cut -f1)"
