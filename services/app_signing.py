"""Keep Relay Runner's macOS permission identity stable across replacements."""

from __future__ import annotations

import argparse
import json
import os
import plistlib
import re
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path


SIGNING_TEAM = "QK9K4AQRNH"
# Apple's default Developer ID requirement, independent of version, cdhash,
# and certificate renewal. TCC stores this requirement when access is granted.
def developer_id_requirement(identifier: str) -> str:
    return (
        f'identifier "{identifier}" and anchor apple generic '
        'and certificate 1[field.1.2.840.113635.100.6.2.6] '
        'and certificate leaf[field.1.2.840.113635.100.6.1.13] '
        f'and certificate leaf[subject.OU] = "{SIGNING_TEAM}"'
    )


APP_IDENTIFIER = "com.relayrunner.app"
RELEASE_REQUIREMENT = developer_id_requirement(APP_IDENTIFIER)

# Keep Awake's power helper. These must match RelayPowerHelperIdentity in
# Sources/RelayPowerHelperProtocol: the helper accepts only RELEASE_REQUIREMENT
# and the app accepts replies only from POWER_HELPER_REQUIREMENT.
POWER_HELPER_LABEL = "com.relayrunner.app.power-helper"
POWER_HELPER_EXECUTABLE = "relay-power-helper"
POWER_HELPER_PROGRAM = f"Contents/MacOS/{POWER_HELPER_EXECUTABLE}"
POWER_HELPER_PLIST = f"Contents/Library/LaunchDaemons/{POWER_HELPER_LABEL}.plist"
POWER_HELPER_REQUIREMENT = developer_id_requirement(POWER_HELPER_LABEL)

# relay-rs, the helper built from the Cargo workspace in rust/. Its
# `--version` output is compiled in from Info.plist, so a binary left over from
# another version cannot be packaged. codesign names it after its file.
RUST_HELPER_EXECUTABLE = "relay-rs"
RUST_HELPER_PROGRAM = f"Contents/MacOS/{RUST_HELPER_EXECUTABLE}"
RUST_HELPER_REQUIREMENT = developer_id_requirement(RUST_HELPER_EXECUTABLE)
# relay-speech, the speech service from the same workspace (RR-481). Without
# it the bridge falls back to the Python service, whose packages first-run
# setup no longer installs, so a bundle without it would be silent.
SPEECH_HELPER_EXECUTABLE = "relay-speech"
SPEECH_HELPER_PROGRAM = f"Contents/MacOS/{SPEECH_HELPER_EXECUTABLE}"
SPEECH_HELPER_REQUIREMENT = developer_id_requirement(SPEECH_HELPER_EXECUTABLE)
# relay-orchestrator, the orchestrator daemon from the same workspace (RR-500).
# Without it scripts/relay-orchestrator quietly runs the Python daemon, so a
# bundle missing it would ship the rollback as the default.
ORCHESTRATOR_HELPER_EXECUTABLE = "relay-orchestrator"
ORCHESTRATOR_HELPER_PROGRAM = f"Contents/MacOS/{ORCHESTRATOR_HELPER_EXECUTABLE}"
ORCHESTRATOR_HELPER_REQUIREMENT = developer_id_requirement(ORCHESTRATOR_HELPER_EXECUTABLE)
# relay-lipread, the lip-reading service from the same workspace (RR-657), and
# the shaders its runtime, MLX, cannot work without.
LIPREAD_HELPER_EXECUTABLE = "relay-lipread"
LIPREAD_HELPER_PROGRAM = f"Contents/MacOS/{LIPREAD_HELPER_EXECUTABLE}"
LIPREAD_HELPER_REQUIREMENT = developer_id_requirement(LIPREAD_HELPER_EXECUTABLE)
LIPREAD_SHADERS = "Contents/Resources/mlx.metallib"
# Starting takes well under a second; a busy build machine may need longer.
LIPREAD_START_SECONDS = 30.0
# Relay's own Git (RR-569), for Macs without Apple's command line developer
# tools. It is GPLv2, so its licence and source note ship with it. codesign
# names each program after its file, so only the team is required.
BUNDLED_GIT_ROOT = "Contents/Resources/git"
BUNDLED_GIT_PROGRAM = f"{BUNDLED_GIT_ROOT}/bin/git"
BUNDLED_GIT_NOTICES = ("COPYING", "LGPL-2.1", "SOURCE.txt")
BUNDLED_GIT_REQUIREMENT = (
    'anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] '
    'and certificate leaf[field.1.2.840.113635.100.6.1.13] '
    f'and certificate leaf[subject.OU] = "{SIGNING_TEAM}"'
)
# codesign's flag for the hardened runtime, which notarisation requires.
HARDENED_RUNTIME_FLAG = 0x10000


class AppSigningError(RuntimeError):
    pass


def resolve_signing_identity(explicit: str = "", *, allow_adhoc: bool = False) -> str:
    if explicit and explicit != "-":
        return explicit
    if explicit != "-":
        result = subprocess.run(
            ["/usr/bin/security", "find-identity", "-v", "-p", "codesigning"],
            capture_output=True, text=True,
        )
        if result.returncode == 0:
            match = re.search(
                rf'\b([0-9A-Fa-f]{{40}}) "Developer ID Application: [^"\n]+ \({SIGNING_TEAM}\)"',
                result.stdout,
            )
            if match:
                return match.group(1)
    if allow_adhoc:
        return ""
    raise AppSigningError(
        f"No Developer ID signing identity for Relay Runner team {SIGNING_TEAM}. "
        "Unlock/import that certificate or set SIGN_IDENTITY. "
        "For an isolated test artifact only, set RELAY_ALLOW_ADHOC_SIGNING=1; "
        "ad-hoc rebuilds cannot preserve macOS permissions."
    )


def verify_update_identity(source: Path, installed: Path | None = None) -> None:
    result = subprocess.run(
        ["/usr/bin/codesign", "--verify", "--deep", "--strict",
         "--test-requirement", "=" + RELEASE_REQUIREMENT, str(source)],
        capture_output=True, text=True,
    )
    if result.returncode:
        raise AppSigningError(
            "App does not have Relay Runner's valid Developer ID signature; "
            "replacing the installed app would risk losing macOS permissions. "
            + result.stderr.strip()
        )
    if installed is None or not installed.exists():
        return
    previous = subprocess.run(
        ["/usr/bin/codesign", "--display", "--requirements", "-", "--verbose=2", str(installed)],
        capture_output=True, text=True,
    )
    details = previous.stdout + "\n" + previous.stderr
    if previous.returncode:
        raise AppSigningError("Cannot read the installed app's signing identity; keeping it in place.")
    if "Signature=adhoc" in details:
        # Moving from an old ad-hoc build to Developer ID is a one-time repair.
        # Its hash-based grants cannot transfer, but subsequent builds are stable.
        print("Previous app was ad-hoc signed; macOS may require one final permission grant.", file=sys.stderr)
        return
    requirement = next(
        (line.removeprefix("designated => ") for line in details.splitlines()
         if line.startswith("designated => ")),
        "",
    )
    if not requirement:
        raise AppSigningError("Installed app has no designated requirement; keeping it in place.")
    compatible = subprocess.run(
        ["/usr/bin/codesign", "--verify", "--strict", "--test-requirement", "=" + requirement, str(source)],
        capture_output=True, text=True,
    )
    if compatible.returncode:
        raise AppSigningError("Update changes the installed app's permission identity; keeping it in place.")


def check_power_helper(app: Path, *, signed: bool = False) -> None:
    """Checks the packaged helper's launchd metadata, and its signature when signed."""
    plist_path = app / POWER_HELPER_PLIST
    helper = app / POWER_HELPER_PROGRAM
    try:
        with plist_path.open("rb") as handle:
            job = plistlib.load(handle)
    except (OSError, plistlib.InvalidFileException) as error:
        raise AppSigningError(f"Keep Awake's power helper plist is missing or unreadable: {error}") from error
    expected = {
        "Label": POWER_HELPER_LABEL,
        "BundleProgram": POWER_HELPER_PROGRAM,
        "MachServices": {POWER_HELPER_LABEL: True},
        "AssociatedBundleIdentifiers": [APP_IDENTIFIER],
        "RunAtLoad": True,
    }
    if job != expected:
        raise AppSigningError(
            "Keep Awake's power helper plist does not match the helper's identifiers; "
            f"expected exactly {sorted(expected)} with Relay Runner's values."
        )
    if not helper.is_file() or not os.access(helper, os.X_OK):
        raise AppSigningError(f"Keep Awake's power helper is missing from {POWER_HELPER_PROGRAM}.")
    if not signed:
        return
    result = subprocess.run(
        ["/usr/bin/codesign", "--verify", "--strict",
         "--test-requirement", "=" + POWER_HELPER_REQUIREMENT, str(helper)],
        capture_output=True, text=True,
    )
    if result.returncode:
        raise AppSigningError(
            "Keep Awake's power helper is not signed as com.relayrunner.app.power-helper by "
            "Relay Runner's Developer ID; the app would refuse it. " + result.stderr.strip()
        )


def check_rust_helper(app: Path, *, signed: bool = False) -> None:
    """Checks that relay-rs is packaged, runs and reports the bundle's version, and its signature when signed."""
    helper = app / RUST_HELPER_PROGRAM
    if not helper.is_file() or not os.access(helper, os.X_OK):
        raise AppSigningError(f"The Rust helper is missing from {RUST_HELPER_PROGRAM}.")
    try:
        with (app / "Contents/Info.plist").open("rb") as handle:
            info = plistlib.load(handle)
        expected = (
            f'{RUST_HELPER_EXECUTABLE} {info["CFBundleShortVersionString"]} ({info["CFBundleVersion"]})'
        )
    except (OSError, plistlib.InvalidFileException, KeyError) as error:
        raise AppSigningError(f"Cannot read the bundle version from Info.plist: {error}") from error
    try:
        version = subprocess.run([str(helper), "--version"], capture_output=True, text=True)
    except OSError as error:
        raise AppSigningError(f"The Rust helper cannot run: {error}") from error
    reported = version.stdout.strip()
    if version.returncode or reported != expected:
        raise AppSigningError(
            f"The Rust helper reports {reported!r}, not the bundle's {expected!r}; "
            "rebuild the rust/ workspace with this Info.plist. " + version.stderr.strip()
        )
    if not signed:
        return
    result = subprocess.run(
        ["/usr/bin/codesign", "--verify", "--strict",
         "--test-requirement", "=" + RUST_HELPER_REQUIREMENT, str(helper)],
        capture_output=True, text=True,
    )
    if result.returncode:
        raise AppSigningError(
            "The Rust helper is not signed as relay-rs by Relay Runner's Developer ID. "
            + result.stderr.strip()
        )


def check_speech_helper(app: Path, *, signed: bool = False) -> None:
    """Checks that relay-speech is packaged, and its signature when signed."""
    helper = app / SPEECH_HELPER_PROGRAM
    if not helper.is_file() or not os.access(helper, os.X_OK):
        raise AppSigningError(f"The speech service is missing from {SPEECH_HELPER_PROGRAM}.")
    if not signed:
        return
    result = subprocess.run(
        ["/usr/bin/codesign", "--verify", "--strict",
         "--test-requirement", "=" + SPEECH_HELPER_REQUIREMENT, str(helper)],
        capture_output=True, text=True,
    )
    if result.returncode:
        raise AppSigningError(
            "The speech service is not signed as relay-speech by Relay Runner's Developer ID. "
            + result.stderr.strip()
        )


def check_orchestrator_helper(app: Path, *, signed: bool = False) -> None:
    """Checks that relay-orchestrator is packaged, and its signature when signed."""
    helper = app / ORCHESTRATOR_HELPER_PROGRAM
    if not helper.is_file() or not os.access(helper, os.X_OK):
        raise AppSigningError(f"The orchestrator daemon is missing from {ORCHESTRATOR_HELPER_PROGRAM}.")
    if not signed:
        return
    result = subprocess.run(
        ["/usr/bin/codesign", "--verify", "--strict",
         "--test-requirement", "=" + ORCHESTRATOR_HELPER_REQUIREMENT, str(helper)],
        capture_output=True, text=True,
    )
    if result.returncode:
        raise AppSigningError(
            "The orchestrator daemon is not signed as relay-orchestrator by Relay Runner's Developer ID. "
            + result.stderr.strip()
        )


def _start_lipread(helper: Path) -> None:
    """Starts the service in its test mode, which needs no model, and waits for `ready` on its
    socket. See docs/specs/lipread-service-protocol.md."""
    # In /tmp because a Unix socket path holds at most 104 bytes.
    with tempfile.TemporaryDirectory(prefix="relay-lipread-", dir="/tmp") as directory:
        path = Path(directory) / "lipread.sock"
        log = Path(directory) / "stderr.log"
        with log.open("wb") as stderr:
            try:
                process = subprocess.Popen(
                    [str(helper), "serve", "--socket", str(path)],
                    env={"PATH": "/usr/bin:/bin", "HOME": directory, "RELAY_LIPREAD_TEST_MODE": "1"},
                    stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=stderr,
                )
            except OSError as error:
                raise AppSigningError(f"The lip-reading service cannot run: {error}") from error
        try:
            deadline = time.monotonic() + LIPREAD_START_SECONDS
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
                client.settimeout(LIPREAD_START_SECONDS)
                while True:
                    try:
                        client.connect(str(path))
                        break
                    except OSError:
                        if process.poll() is not None or time.monotonic() > deadline:
                            raise
                        time.sleep(0.05)
                with client.makefile("rb") as events:
                    event = json.loads(events.readline() or "null")
            if not isinstance(event, dict) or event.get("event") != "ready":
                raise ValueError(f"it answered {event!r}")
        except (OSError, ValueError) as error:
            raise AppSigningError(
                f"The lip-reading service does not start in its test mode: {error}. "
                + log.read_text(errors="replace").strip()
            ) from error
        finally:
            process.kill()
            process.wait()


def check_lipread_helper(app: Path, *, signed: bool = False) -> None:
    """Checks that relay-lipread is packaged with its shaders and starts, and its signature when signed."""
    helper = app / LIPREAD_HELPER_PROGRAM
    if not helper.is_file() or not os.access(helper, os.X_OK):
        raise AppSigningError(f"The lip-reading service is missing from {LIPREAD_HELPER_PROGRAM}.")
    if not (app / LIPREAD_SHADERS).is_file():
        raise AppSigningError(f"The lip-reading service's shaders are missing from {LIPREAD_SHADERS}.")
    if not signed:
        _start_lipread(helper)
        return
    result = subprocess.run(
        ["/usr/bin/codesign", "--verify", "--strict",
         "--test-requirement", "=" + LIPREAD_HELPER_REQUIREMENT, str(helper)],
        capture_output=True, text=True,
    )
    if result.returncode:
        raise AppSigningError(
            "The lip-reading service is not signed as relay-lipread by Relay Runner's Developer ID. "
            + result.stderr.strip()
        )


def _mach_o_programs(root: Path) -> list[Path]:
    programs = []
    for path in sorted(root.rglob("*")):
        if path.is_symlink() or not path.is_file() or not os.access(path, os.X_OK):
            continue
        with path.open("rb") as handle:
            magic = handle.read(4)
        if magic in (b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe"):
            programs.append(path)
    return programs


def check_bundled_git(app: Path, *, signed: bool = False) -> None:
    """Checks that Relay's Git is packaged with its notices and runs; when signed, that every
    program in it carries Relay Runner's Developer ID and the hardened runtime."""
    root = app / BUNDLED_GIT_ROOT
    git = app / BUNDLED_GIT_PROGRAM
    if not git.is_file() or not os.access(git, os.X_OK):
        raise AppSigningError(f"Relay's Git is missing from {BUNDLED_GIT_PROGRAM}.")
    missing = [name for name in BUNDLED_GIT_NOTICES if not (root / name).is_file()]
    if missing:
        raise AppSigningError(f"Relay's Git ships without {', '.join(missing)} in {BUNDLED_GIT_ROOT}.")
    try:
        version = subprocess.run(
            [str(git), "--version"], capture_output=True, text=True,
            env={"PATH": "/usr/bin:/bin", "LC_ALL": "C"},
        )
    except OSError as error:
        raise AppSigningError(f"Relay's Git cannot run: {error}") from error
    if version.returncode or not version.stdout.startswith("git version "):
        raise AppSigningError(
            f"Relay's Git does not run: {version.stdout.strip()} {version.stderr.strip()}".strip()
        )
    if not signed:
        return
    for program in _mach_o_programs(root):
        relative = program.relative_to(app)
        result = subprocess.run(
            ["/usr/bin/codesign", "--verify", "--strict",
             "--test-requirement", "=" + BUNDLED_GIT_REQUIREMENT, str(program)],
            capture_output=True, text=True,
        )
        if result.returncode:
            raise AppSigningError(
                f"{relative} is not signed by Relay Runner's Developer ID. " + result.stderr.strip()
            )
        details = subprocess.run(
            ["/usr/bin/codesign", "--display", "--verbose=2", str(program)],
            capture_output=True, text=True,
        )
        flags = re.search(r"flags=0x([0-9a-f]+)", details.stderr)
        if not flags or not int(flags.group(1), 16) & HARDENED_RUNTIME_FLAG:
            raise AppSigningError(
                f"{relative} is not signed with the hardened runtime, so it would not notarise."
            )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("identity")
    verify = commands.add_parser("verify")
    verify.add_argument("app", type=Path)
    verify.add_argument("--installed", type=Path)
    check_helper = commands.add_parser("check-helper")
    check_helper.add_argument("app", type=Path)
    args = parser.parse_args()
    try:
        if args.command == "identity":
            print(resolve_signing_identity(
                os.environ.get("SIGN_IDENTITY", ""),
                allow_adhoc=os.environ.get("RELAY_ALLOW_ADHOC_SIGNING") == "1",
            ))
        elif args.command == "check-helper":
            check_power_helper(args.app)
            check_rust_helper(args.app)
            check_speech_helper(args.app)
            check_orchestrator_helper(args.app)
            check_lipread_helper(args.app)
            check_bundled_git(args.app)
        else:
            verify_update_identity(args.app, args.installed)
            check_power_helper(args.app, signed=True)
            check_rust_helper(args.app, signed=True)
            check_speech_helper(args.app, signed=True)
            check_orchestrator_helper(args.app, signed=True)
            check_lipread_helper(args.app, signed=True)
            check_bundled_git(args.app, signed=True)
    except AppSigningError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
