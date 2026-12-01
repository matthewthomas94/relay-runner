from __future__ import annotations

import json
import os
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
SERVICES = ROOT / "services"


class FirstRunStartupTests(unittest.TestCase):
    def test_app_bundle_ships_no_python(self):
        """RR-487: the bundle copies only the worker prompt templates from
        services/, and the build fails if any Python file reaches it."""
        build_script = (ROOT / "scripts" / "build-dmg.sh").read_text()
        copy_block = build_script.split("# Worker prompt templates", 1)[1].split("; do", 1)[0]
        names = shlex.split(copy_block.split("for f in", 1)[1].replace("\\\n", " "))
        self.assertEqual(names, ["orchestrator_workflow.md", "orchestrator_artifact_workflow.md"])
        for name in names:
            self.assertTrue((SERVICES / name).is_file(), name)
        self.assertIn("the app bundle must not contain Python files", build_script)
        self.assertNotIn("setup-venv.sh", build_script)

    def test_onboarding_runs_health_checked_orchestrator_install(self):
        source = "\n".join(
            path.read_text() for path in (ROOT / "Sources" / "relay-runner" / "Onboarding").glob("*.swift")
        )
        self.assertIn('proc.arguments = ["--install"]', source)
        self.assertIn("relayOrchestratorScriptPath", source)
        self.assertIn("orchestratorReady", source)

    def test_fresh_setup_leaves_the_speech_model_download_to_the_app(self):
        """RR-570: Relay Runner downloads the Kokoro model itself (resumable,
        proxy-aware, checksum-verified), so relay-bridge setup fetches nothing
        with curl, still succeeds without the model, and says where it comes
        from. RR-487: and it creates no venv."""
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            scripts, fake_bin, home = (root / name for name in ("scripts", "bin", "home"))
            for directory in (scripts, fake_bin, home):
                directory.mkdir()
            launcher = self.bridge_launcher(scripts)
            self.mark_ready(home, include_models=False)
            curl_log = root / "curl.log"
            self.write_executable(fake_bin / "curl", '#!/bin/bash\necho "$*" >> "$FAKE_CURL_LOG"\nexit 1\n')
            env = {
                **os.environ,
                "HOME": str(home),
                "PATH": f"{fake_bin}:/usr/bin:/bin",
                "FAKE_CURL_LOG": str(curl_log),
                "RELAY_DIAGNOSTICS_DIR": str(root / "diagnostics"),
            }
            result = subprocess.run(
                [str(launcher), "--setup-only"], env=env, text=True, capture_output=True, check=False
            )

            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("Setup ready (--setup-only)", result.stdout)
            self.assertFalse(curl_log.exists(), curl_log.read_text() if curl_log.exists() else "")
            self.assertIn("Relay Runner downloads it during setup", result.stderr)
            self.assertFalse((home / ".local/share/kokoro").exists())
            self.assertFalse((home / "Library/Application Support/relay-runner/services").exists())
            self.assertNotIn("pip", result.stdout + result.stderr)

    def test_relay_bridge_has_no_model_download(self):
        source = (ROOT / "scripts" / "relay-bridge").read_text()
        self.assertNotIn("huggingface.co", source)
        self.assertNotIn("download_kokoro_models", source)
        speech = (ROOT / "rust" / "relay-speech" / "src" / "kokoro.rs").read_text()
        self.assertNotIn("curl", speech)

    @staticmethod
    def setup_failures(root: Path) -> list[dict]:
        return [
            row
            for path in (root / "diagnostics").glob("events-v1-shell-*.jsonl")
            for row in map(json.loads, path.read_text().splitlines())
            if row["phase"] == "setup" and row["outcome"] == "failed"
        ]

    def test_a_missing_agent_names_the_provider_step_without_installing(self):
        """RR-572: relay-bridge never installs an agent, not even Claude for a
        Codex user. RR-571: a missing CLI still stops setup with its item and
        cause, so the app names it and Try again reruns its own install."""
        for provider in ("claude", "codex", ""):
            with self.subTest(provider=provider), tempfile.TemporaryDirectory() as temp:
                root = Path(temp)
                scripts, fake_bin, home = (root / name for name in ("scripts", "bin", "home"))
                for directory in (scripts, fake_bin, home):
                    directory.mkdir()
                launcher = self.bridge_launcher(scripts)
                launcher.write_text(
                    launcher.read_text().replace(" /opt/homebrew/bin/claude /usr/local/bin/claude", "")
                )
                self.mark_ready(home)
                (home / ".local/bin/claude").unlink()
                curl_log = root / "curl.log"
                self.write_executable(fake_bin / "curl", f'#!/bin/bash\necho "$*" >> "{curl_log}"\nexit 1\n')
                env = {
                    **os.environ,
                    "HOME": str(home),
                    "PATH": f"{fake_bin}:/usr/bin:/bin",
                    "RELAY_RUNNER_PROVIDER": provider,
                    "RELAY_DIAGNOSTICS_DIR": str(root / "diagnostics"),
                }

                result = subprocess.run(
                    [str(launcher), "--setup-only"], env=env, text=True, capture_output=True, check=False
                )

                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertIn("RELAY_ERROR:provider-cli:installer_failed", result.stderr.splitlines())
                self.assertEqual(
                    self.setup_failures(root)[0]["attributes"],
                    {"error_code": "installer_failed", "setup_item": "provider-cli"},
                )
                self.assertFalse(curl_log.exists(), curl_log.read_text() if curl_log.exists() else "")
                self.assertFalse((home / ".local/bin/claude").exists())

    def test_upgrade_removes_only_the_retired_python_runtime(self):
        """RR-487: an install upgraded from a Python release loses its venv
        and downloaded interpreter, and keeps every other Relay file, under
        the old flag name as well as the new one."""
        for flag in ("--setup-only", "--venv-only"):
            with self.subTest(flag=flag), tempfile.TemporaryDirectory() as temp:
                root = Path(temp)
                scripts, home = root / "scripts", root / "home"
                scripts.mkdir()
                home.mkdir()
                launcher = self.bridge_launcher(scripts)
                self.mark_ready(home)
                data = home / "Library/Application Support/relay-runner"
                retired = [
                    data / "services/.venv/bin/python3",
                    data / "python/bin/python3",
                    data / ".python-stage.abc123/python.tar.gz",
                ]
                kept = [
                    data / "config.toml",
                    data / "projects/registry-v2.json",
                    data / "orchestrator/runs.db",
                    data / "notes/index.json",
                    data / "relay-remote/devices.json",
                    home / ".local/share/kokoro/kokoro-v1.0.onnx",
                ]
                for path in retired + kept:
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_text("data\n")
                result = subprocess.run(
                    [str(launcher), flag],
                    env={**os.environ, "HOME": str(home), "RELAY_DIAGNOSTICS_DIR": str(root / "diagnostics")},
                    text=True,
                    capture_output=True,
                    check=False,
                )

                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertIn("Setup ready (--setup-only)", result.stdout)
                self.assertIn("Removed the Python runtime from an earlier release.", result.stderr)
                for name in ("services", "python", ".python-stage.abc123"):
                    self.assertFalse((data / name).exists(), name)
                for path in kept:
                    self.assertEqual(path.read_text(), "data\n", path)

    def test_setup_checks_the_selected_provider_and_never_installs_one(self):
        """RR-572: the app installs the chosen CLI; relay-bridge only checks it,
        never installs Claude (least of all for a Codex user), on a base Mac."""
        managed = "Library/Application Support/relay-runner/harnesses/codex/bin/codex"
        cases = (
            # provider, installed CLIs, exit status, message
            ("codex", {"managed-codex"}, 0, None),
            ("codex", set(), 1, "The Codex CLI isn't installed."),
            ("codex", {"claude"}, 1, "The Codex CLI isn't installed."),
            ("claude", {"managed-codex"}, 1, "Claude Code isn't installed."),
            ("claude", {"claude"}, 0, None),
            ("", set(), 1, "A coding agent isn't installed."),
        )
        for provider, installed, status, message in cases:
            with self.subTest(provider=provider, installed=installed), tempfile.TemporaryDirectory() as temp:
                root = Path(temp)
                scripts = root / "scripts"
                fake_bin = root / "bin"
                home = root / "home"
                apps = root / "Applications"
                for directory in (scripts, fake_bin, home, apps):
                    directory.mkdir()

                # The real lookups, with the test machine's apps and Homebrew
                # kept out of the result.
                source = (ROOT / "scripts" / "relay-bridge").read_text()
                source = source.replace('"/Applications/', f'"{apps}/')
                source = source.replace(" /opt/homebrew/bin/claude /usr/local/bin/claude", "")
                launcher = scripts / "relay-bridge"
                self.write_executable(launcher, source)

                for relative in (
                    ".claude/skills/relay-bridge/SKILL.md",
                    ".claude/skills/relay-stop/SKILL.md",
                    ".claude/skills/relay-dispatch/SKILL.md",
                    ".claude/skills/relay-workflow/SKILL.md",
                    ".codex/skills/relay-bridge/SKILL.md",
                    ".codex/skills/relay-stop/SKILL.md",
                    ".codex/skills/relay-dispatch/SKILL.md",
                    ".codex/skills/relay-workflow/SKILL.md",
                    ".local/share/kokoro/kokoro-v1.0.onnx",
                    ".local/share/kokoro/voices-v1.0.bin",
                    "Library/LaunchAgents/com.relay.orchestrator.plist",
                ):
                    path = home / relative
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_text("ready\n")
                if "managed-codex" in installed:
                    (home / managed).parent.mkdir(parents=True)
                    self.write_executable(home / managed, "#!/bin/bash\nexit 0\n")
                if "claude" in installed:
                    (home / ".local/bin").mkdir(parents=True)
                    self.write_executable(home / ".local/bin/claude", "#!/bin/bash\nexit 0\n")

                # A base Mac: Apple's developer-tool stubs, and a curl that
                # records any download attempt.
                for tool in ("git", "python3", "clang", "make"):
                    self.write_executable(
                        fake_bin / tool,
                        '#!/bin/bash\necho "xcode-select: note: No developer tools were found, '
                        'requesting install." >&2\nexit 1\n',
                    )
                curl_called = root / "curl-called"
                self.write_executable(fake_bin / "curl", f'#!/bin/bash\ntouch "{curl_called}"\nexit 1\n')
                env = {
                    **os.environ,
                    "HOME": str(home),
                    "PATH": f"{fake_bin}:/usr/bin:/bin",
                    "RELAY_DIAGNOSTICS_DIR": str(root / "diagnostics"),
                }
                env.pop("RELAY_RUNNER_PROVIDER", None)
                if provider:
                    env["RELAY_RUNNER_PROVIDER"] = provider

                result = subprocess.run(
                    [str(launcher), "--setup-only"],
                    env=env,
                    text=True,
                    capture_output=True,
                    check=False,
                )

                self.assertEqual(result.returncode, status, result.stdout + result.stderr)
                self.assertFalse(curl_called.exists(), "setup never downloads an agent")
                self.assertEqual((home / ".local/bin/claude").exists(), "claude" in installed)
                if message:
                    self.assertIn(message, result.stderr)
                else:
                    self.assertIn("Setup ready (--setup-only)", result.stdout)

    def test_missing_daemon_binary_is_safe_and_stops_launchd_retry_churn(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            scripts = root / "scripts"
            home = root / "home"
            diagnostics = root / "diagnostics"
            scripts.mkdir()
            home.mkdir()
            launcher = scripts / "relay-orchestrator"
            shutil.copy2(ROOT / "scripts" / "relay-orchestrator", launcher)
            self.write_executable(scripts / "relay-bridge", "#!/bin/bash\nexit 0\n")
            result = subprocess.run(
                [str(launcher), "--run"],
                env={
                    **os.environ,
                    "HOME": str(home),
                    "PATH": "/usr/bin:/bin",
                    "RELAY_DIAGNOSTICS_DIR": str(diagnostics),
                    "RELAY_CORRELATION_ID": "22222222-2222-4222-8222-222222222222",
                },
                text=True,
                capture_output=True,
                check=False,
            )

            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("daemon binary is missing from Relay Runner.app", result.stderr)
            rows = [
                json.loads(line)
                for path in diagnostics.glob("events-v1-shell-*.jsonl")
                for line in path.read_text().splitlines()
            ]
            self.assertEqual(len(rows), 1)
            self.assertEqual(rows[0]["phase"], "orchestrator_preflight")
            self.assertEqual(rows[0]["outcome"], "failed")
            self.assertEqual(rows[0]["attributes"], {"error_code": "daemon_binary_missing"})
            self.assertLessEqual(len(rows[0]["summary"]), 80)

    def test_install_checks_the_daemon_before_reporting_setup_ready(self):
        source = (ROOT / "scripts" / "relay-orchestrator").read_text()
        bridge = (ROOT / "scripts" / "relay-bridge").read_text()

        self.assertIn("RELAY_ORCHESTRATOR_PREFLIGHT_REQUIRED=1", source)
        self.assertIn('if [ -z "${RELAY_ORCHESTRATOR_PREFLIGHT_REQUIRED:-}" ]', bridge)
        self.assertLess(source.index("    daemon_preflight\n}"), source.index("record_support_event shell setup ready"))
        for text in (source, bridge):
            self.assertNotRegex(text, r"/usr/bin/python3|python3? -[cm]\b|\bpip3? install|-m venv|python-build-standalone")

    def test_stale_unloaded_launch_agent_is_repaired(self):
        result = self.run_launcher(stale_bootstrap=True, healthy=True)

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("repaired stale launchd registration", result.stdout)

    def test_install_service_reinstalls_only_the_launch_agent(self):
        # RR-566: the Workspace's repair writes the plist and starts the
        # daemon; it never re-runs relay-bridge setup or its downloads.
        seen = {}

        def inspect(home, bridge_runs):
            seen["plist"] = (home / "Library/LaunchAgents/com.relay.orchestrator.plist").is_file()
            seen["bridge_ran"] = bridge_runs.exists()

        result = self.run_launcher(
            stale_bootstrap=False, healthy=True, mode="--install-service", inspect=inspect
        )

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(seen["plist"])
        self.assertFalse(seen["bridge_ran"], "--install-service must not run relay-bridge setup")
        self.assertIn("daemon loaded via launchctl bootstrap", result.stdout)

    def test_harness_overrides_run_the_daemon_without_launchd(self):
        """RR-575: the base-Mac harness installs under its own LaunchAgent
        label and port, and with launchd skipped never calls launchctl."""
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            scripts, fake_bin, home = (root / name for name in ("scripts", "bin", "home"))
            for directory in (scripts, fake_bin, home):
                directory.mkdir()
            launcher = scripts / "relay-orchestrator"
            shutil.copy2(ROOT / "scripts" / "relay-orchestrator", launcher)
            self.write_executable(scripts / "relay-bridge", "#!/bin/bash\nexit 0\n")
            self.fake_daemon(
                root,
                '#!/bin/bash\nprintf "%s" "$RELAY_ORCHESTRATOR_PORT" > "$RELAY_ORCHESTRATOR_PORT_FILE"\n'
                "for _ in $(seq 1 300); do sleep 0.1; done\n",
            )
            launchctl_log = root / "launchctl.log"
            self.write_executable(fake_bin / "launchctl", f'#!/bin/bash\necho "$*" >> "{launchctl_log}"\nexit 1\n')
            self.write_executable(fake_bin / "curl", "#!/bin/bash\nexit 0\n")
            label = "com.relay.orchestrator.harness-test"
            env = {
                **os.environ,
                "HOME": str(home),
                "PATH": f"{fake_bin}:/usr/bin:/bin",
                "RELAY_ORCHESTRATOR_SKIP_LAUNCHD": "1",
                "RELAY_ORCHESTRATOR_LAUNCHD_LABEL": label,
                "RELAY_ORCHESTRATOR_PORT": "4321",
                "RELAY_ORCHESTRATOR_PORT_FILE": str(root / "orchestrator.port"),
                "RELAY_ORCHESTRATOR_ERR_FILE": str(root / "orchestrator.err"),
                "RELAY_ORCHESTRATOR_LOG_FILE": str(root / "orchestrator.log"),
                "RELAY_DIAGNOSTICS_DIR": str(root / "diagnostics"),
            }

            def run(*arguments: str, **extra: str) -> subprocess.CompletedProcess:
                return subprocess.run(
                    [str(launcher), *arguments], env={**env, **extra}, text=True, capture_output=True, check=False
                )

            pid_file = home / f"Library/Application Support/relay-runner/orchestrator/{label}.pid"
            installed = run("--install")
            try:
                self.assertEqual(installed.returncode, 0, installed.stdout + installed.stderr)
                self.assertFalse(launchctl_log.exists(), launchctl_log.read_text() if launchctl_log.exists() else "")
                plist = (home / f"Library/LaunchAgents/{label}.plist").read_text()
                self.assertIn(f"<string>{label}</string>", plist)
                self.assertIn("<key>RELAY_ORCHESTRATOR_PORT</key>\n        <string>4321</string>", plist)
                self.assertFalse((home / "Library/LaunchAgents/com.relay.orchestrator.plist").exists())
                self.assertEqual((root / "orchestrator.port").read_text(), "4321")
                pid = int(pid_file.read_text())
                os.kill(pid, 0)
                self.assertIn("Launchd job: loaded", run("--status").stdout)

                self.assertEqual(run("--stop").returncode, 0)
                self.assertFalse(pid_file.exists())
                with self.assertRaises(ProcessLookupError):
                    for _ in range(50):
                        os.kill(pid, 0)
                        subprocess.run(["/bin/sleep", "0.1"], check=False)
                self.assertFalse(launchctl_log.exists())

                # A stale pid file naming another program never stops it.
                other = subprocess.Popen(["/bin/sleep", "30"])
                self.addCleanup(other.wait)
                self.addCleanup(other.kill)
                pid_file.write_text(str(other.pid))
                self.assertIn("Launchd job: not-loaded", run("--status").stdout)
                run("--stop")
                self.assertIsNone(other.poll())
            finally:
                run("--stop")

            refused = run("--status", RELAY_ORCHESTRATOR_LAUNCHD_LABEL="bad label/../x")
            self.assertEqual(refused.returncode, 64)
            self.assertIn("is not a launchd label", refused.stderr)

    def test_workspace_repairs_the_service_without_running_setup(self):
        source = (ROOT / "Sources" / "relay-runner" / "Board" / "OrchestratorClient.swift").read_text()

        self.assertIn('launchAgentRepairArguments = ["--install-service"]', source)
        self.assertNotIn('["--install"]', source)

    def test_slow_or_crashing_daemon_fails_with_bounded_diagnostics(self):
        result = self.run_launcher(stale_bootstrap=False, healthy=False)

        self.assertNotEqual(result.returncode, 0)
        self.assertIn("did not become healthy within the bounded startup window", result.stderr)
        self.assertIn("simulated daemon crash", result.stderr)

    def test_orchestrator_run_exports_one_stable_correlation_id(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            scripts = root / "scripts"
            home = root / "home"
            scripts.mkdir()
            home.mkdir()
            launcher = scripts / "relay-orchestrator"
            shutil.copy2(ROOT / "scripts" / "relay-orchestrator", launcher)
            self.write_executable(scripts / "relay-bridge", "#!/bin/bash\nexit 0\n")
            self.fake_daemon(root, "#!/bin/bash\nprintf '%s\\n' \"$RELAY_CORRELATION_ID\"\n")
            env = os.environ.copy()
            env.pop("RELAY_CORRELATION_ID", None)
            env.update({"HOME": str(home), "PATH": "/usr/bin:/bin"})

            result = subprocess.run(
                [str(launcher), "--run"],
                env=env,
                text=True,
                capture_output=True,
                check=False,
            )

            self.assertEqual(result.returncode, 0, result.stderr)
            correlation_ids = [line for line in result.stdout.splitlines() if line.startswith("orchestrator-")]
            self.assertEqual(len(correlation_ids), 1)
            self.assertRegex(correlation_ids[0], r"^orchestrator-[0-9]+-[0-9]+$")

    def test_bridge_progress_cap_maps_nested_completion_into_parent_band(self):
        source = (ROOT / "scripts" / "relay-bridge").read_text()
        start = source.index("emit_progress() {")
        end = source.index("\n}\n", start) + 3
        probe = source[start:end] + '\nemit_progress 100 "Nested complete."\n'

        result = subprocess.run(
            ["/bin/bash", "-c", probe],
            env={**os.environ, "RELAY_PROGRESS_MAX_PERCENT": "80"},
            text=True,
            capture_output=True,
            check=False,
        )

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr.strip(), "RELAY_PROGRESS:80:Nested complete.")

    def test_outer_install_owns_ordered_progress_and_never_emits_full_marker(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            scripts = root / "scripts"
            fake_bin = root / "bin"
            home = root / "home"
            scripts.mkdir()
            fake_bin.mkdir()
            home.mkdir()

            launcher_source = (ROOT / "scripts" / "relay-orchestrator").read_text()
            launcher_source = launcher_source.replace(
                "/Applications/ChatGPT.app/Contents/Resources/codex",
                str(root / "missing-chatgpt-codex"),
            ).replace(
                "/Applications/Codex.app/Contents/Resources/codex",
                str(root / "missing-codex"),
            )
            launcher = scripts / "relay-orchestrator"
            self.write_executable(launcher, launcher_source)
            self.write_executable(
                scripts / "relay-bridge",
                """#!/bin/bash
set -e
# Skill refresh and MCP registration are delegated here too; only the
# nested setup reports progress.
[ "${1:-}" = "--setup-only" ] || exit 0
max_percent="${RELAY_PROGRESS_MAX_PERCENT:-100}"
echo "RELAY_PROGRESS:$((100 * max_percent / 100)):Nested runtime ready." >&2
""",
            )
            self.fake_daemon(root)

            launch_state = root / "launchd-state"
            self.write_executable(
                fake_bin / "launchctl",
                """#!/bin/bash
case "$1" in
  print) [ -f "$FAKE_LAUNCH_STATE" ] ;;
  bootstrap) touch "$FAKE_LAUNCH_STATE" ;;
  bootout) rm -f "$FAKE_LAUNCH_STATE" ;;
  kickstart) [ -f "$FAKE_LAUNCH_STATE" ] ;;
esac
""",
            )
            self.write_executable(fake_bin / "curl", "#!/bin/bash\nexit 0\n")
            port_file = root / "orchestrator.port"
            port_file.write_text("7634\n")

            result = subprocess.run(
                [str(launcher), "--install"],
                env={
                    **os.environ,
                    "HOME": str(home),
                    "PATH": f"{fake_bin}:/usr/bin:/bin",
                    "FAKE_LAUNCH_STATE": str(launch_state),
                    "RELAY_ORCHESTRATOR_PORT_FILE": str(port_file),
                    "RELAY_ORCHESTRATOR_ERR_FILE": str(root / "orchestrator.err"),
                    "RELAY_ORCHESTRATOR_LOG_FILE": str(root / "orchestrator.log"),
                    "RELAY_DIAGNOSTICS_DIR": str(root / "diagnostics"),
                },
                text=True,
                capture_output=True,
                check=False,
            )

            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            markers = [
                line for line in result.stderr.splitlines()
                if line.startswith("RELAY_PROGRESS:")
            ]
            percentages = [int(line.split(":", 2)[1]) for line in markers]
            self.assertEqual(percentages, [80, 82, 85, 88, 92, 95, 98])
            self.assertNotIn(100, percentages)

    def run_install(self, root: Path, *, healthy: bool, locked_library: bool = False) -> subprocess.CompletedProcess:
        scripts, fake_bin, home = (root / name for name in ("scripts", "bin", "home"))
        for directory in (scripts, fake_bin, home):
            directory.mkdir()
        launcher = scripts / "relay-orchestrator"
        shutil.copy2(ROOT / "scripts" / "relay-orchestrator", launcher)
        self.write_executable(scripts / "relay-bridge", "#!/bin/bash\nexit 0\n")
        self.fake_daemon(root)
        self.write_executable(
            fake_bin / "launchctl",
            """#!/bin/bash
case "$1" in
  print) [ -f "$FAKE_LAUNCH_STATE" ] ;;
  bootstrap) touch "$FAKE_LAUNCH_STATE" ;;
  bootout) rm -f "$FAKE_LAUNCH_STATE" ;;
  kickstart) [ -f "$FAKE_LAUNCH_STATE" ] ;;
esac
""",
        )
        self.write_executable(fake_bin / "curl", f"#!/bin/bash\nexit {0 if healthy else 7}\n")
        if locked_library:
            library = home / "Library"
            library.mkdir()
            library.chmod(0o500)
        (root / "orchestrator.port").write_text("7634\n")
        try:
            return self._run_install(root, scripts, fake_bin, home)
        finally:
            if locked_library:
                (home / "Library").chmod(0o700)

    def _run_install(self, root: Path, scripts: Path, fake_bin: Path, home: Path) -> subprocess.CompletedProcess:
        launcher = scripts / "relay-orchestrator"
        return subprocess.run(
            [str(launcher), "--install"],
            env={
                **os.environ,
                "HOME": str(home),
                "PATH": f"{fake_bin}:/usr/bin:/bin",
                "FAKE_LAUNCH_STATE": str(root / "launchd-state"),
                "RELAY_ORCHESTRATOR_HEALTH_WAIT_ATTEMPTS": "1",
                "RELAY_ORCHESTRATOR_PORT_FILE": str(root / "orchestrator.port"),
                "RELAY_ORCHESTRATOR_ERR_FILE": str(root / "orchestrator.err"),
                "RELAY_ORCHESTRATOR_LOG_FILE": str(root / "orchestrator.log"),
                "RELAY_DIAGNOSTICS_DIR": str(root / "diagnostics"),
            },
            text=True,
            capture_output=True,
            check=False,
        )

    def test_install_names_the_background_service_failure(self):
        """RR-571: the service step reports its own cause, not the generic
        last line."""
        for locked, reason in ((False, "service_not_started"), (True, "permission_denied")):
            with self.subTest(reason=reason), tempfile.TemporaryDirectory() as temp:
                root = Path(temp)
                result = self.run_install(root, healthy=False, locked_library=locked)

                self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                markers = [line for line in result.stderr.splitlines() if line.startswith("RELAY_ERROR:")]
                self.assertEqual(markers, [f"RELAY_ERROR:orchestrator:{reason}"])
                self.assertEqual(
                    [row["attributes"] for row in self.setup_failures(root)],
                    [{"error_code": reason, "setup_item": "orchestrator"}],
                )

    def test_missing_daemon_binary_is_reported_as_a_missing_component(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            scripts = root / "scripts"
            scripts.mkdir()
            launcher = scripts / "relay-orchestrator"
            shutil.copy2(ROOT / "scripts" / "relay-orchestrator", launcher)
            self.write_executable(scripts / "relay-bridge", "#!/bin/bash\nexit 0\n")
            result = subprocess.run(
                [str(launcher), "--install"],
                env={**os.environ, "HOME": str(root), "PATH": "/usr/bin:/bin",
                     "RELAY_DIAGNOSTICS_DIR": str(root / "diagnostics")},
                text=True,
                capture_output=True,
                check=False,
            )

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("RELAY_ERROR:orchestrator:component_missing", result.stderr.splitlines())

    def test_status_reports_only_the_launchd_job_not_workspace_test_daemons(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            scripts = root / "scripts"
            fake_bin = root / "bin"
            home = root / "home"
            scripts.mkdir()
            fake_bin.mkdir()
            home.mkdir()
            launcher = scripts / "relay-orchestrator"
            shutil.copy2(ROOT / "scripts" / "relay-orchestrator", launcher)
            # A test daemon a worker started from its workspace, named like
            # the real binary.
            decoy = self.fake_daemon(
                root / "workspaces/relay-runner-x-rr-1", "#!/bin/bash\nexec sleep 30\n"
            )
            test_daemon = subprocess.Popen([str(decoy)], stdout=subprocess.DEVNULL)
            self.addCleanup(test_daemon.wait)
            self.addCleanup(test_daemon.kill)
            job = subprocess.Popen(["/bin/sleep", "30"])
            self.addCleanup(job.wait)
            self.addCleanup(job.kill)
            self.write_executable(
                fake_bin / "launchctl",
                """#!/bin/bash
[ "$1" = print ] && [ -n "${FAKE_JOB_PID:-}" ] || exit 113
printf 'gui/501/com.relay.orchestrator = {\\n\\tstate = running\\n\\tpid = %s\\n}\\n' "$FAKE_JOB_PID"
""",
            )
            env = {
                **os.environ,
                "HOME": str(home),
                "PATH": f"{fake_bin}:/usr/bin:/bin",
                "RELAY_ORCHESTRATOR_PORT_FILE": str(root / "absent.port"),
                "RELAY_ORCHESTRATOR_ERR_FILE": str(root / "orchestrator.err"),
            }

            def status(job_pid: str) -> str:
                result = subprocess.run(
                    [str(launcher), "--status"],
                    env={**env, "FAKE_JOB_PID": job_pid},
                    text=True,
                    capture_output=True,
                    check=False,
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                return result.stdout.split("Port file", 1)[0]

            unloaded = status("")
            self.assertIn("(not running)", unloaded)
            self.assertNotIn("relay-orchestrator", unloaded)

            loaded = status(str(job.pid))
            self.assertIn(f"{job.pid} /bin/sleep 30", loaded)
            self.assertNotIn(str(test_daemon.pid), loaded)
            self.assertNotIn("workspaces", loaded)

    def run_launcher(
        self,
        *,
        stale_bootstrap: bool,
        healthy: bool,
        mode: str = "--restart-if-idle",
        inspect=None,
    ) -> subprocess.CompletedProcess:
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            scripts = root / "scripts"
            fake_bin = root / "bin"
            home = root / "home"
            scripts.mkdir()
            fake_bin.mkdir()
            home.mkdir()
            launcher = scripts / "relay-orchestrator"
            shutil.copy2(ROOT / "scripts" / "relay-orchestrator", launcher)
            bridge_runs = root / "bridge-runs"
            self.write_executable(
                scripts / "relay-bridge",
                f"#!/bin/bash\necho \"$*\" >> '{bridge_runs}'\nexit 0\n",
            )
            self.fake_daemon(root)
            state = root / "launchd-state"
            bootstrap_count = root / "bootstrap-count"
            self.write_executable(
                fake_bin / "launchctl",
                """#!/bin/bash
set -e
case "$1" in
  print) [ -f "$FAKE_LAUNCH_STATE" ] ;;
  bootstrap)
    count=0
    [ ! -f "$FAKE_BOOTSTRAP_COUNT" ] || count=$(cat "$FAKE_BOOTSTRAP_COUNT")
    count=$((count + 1))
    echo "$count" > "$FAKE_BOOTSTRAP_COUNT"
    if [ "${FAKE_STALE_BOOTSTRAP:-0}" = 1 ] && [ "$count" -eq 1 ]; then exit 1; fi
    touch "$FAKE_LAUNCH_STATE"
    ;;
  bootout) rm -f "$FAKE_LAUNCH_STATE" ;;
  kickstart) [ -f "$FAKE_LAUNCH_STATE" ] ;;
esac
""",
            )
            self.write_executable(
                fake_bin / "curl",
                """#!/bin/bash
[ "${FAKE_HEALTHY:-0}" = 1 ]
""",
            )
            port_file = root / "orchestrator.port"
            port_file.write_text("7634\n")
            error_file = root / "orchestrator.err"
            error_file.write_text("simulated daemon crash\n")
            env = os.environ.copy()
            env.update({
                "HOME": str(home),
                "PATH": f"{fake_bin}:/usr/bin:/bin",
                "FAKE_LAUNCH_STATE": str(state),
                "FAKE_BOOTSTRAP_COUNT": str(bootstrap_count),
                "FAKE_STALE_BOOTSTRAP": "1" if stale_bootstrap else "0",
                "FAKE_HEALTHY": "1" if healthy else "0",
                "RELAY_ORCHESTRATOR_HEALTH_WAIT_ATTEMPTS": "2",
                "RELAY_ORCHESTRATOR_PORT_FILE": str(port_file),
                "RELAY_ORCHESTRATOR_ERR_FILE": str(error_file),
                "RELAY_ORCHESTRATOR_LOG_FILE": str(root / "orchestrator.log"),
            })
            result = subprocess.run(
                [str(launcher), mode],
                env=env,
                text=True,
                capture_output=True,
                check=False,
            )
            if inspect is not None:
                inspect(home, bridge_runs)
            return result

    def bridge_launcher(self, scripts: Path) -> Path:
        """scripts/relay-bridge with no Codex, so setup checks only Claude."""
        source = (ROOT / "scripts" / "relay-bridge").read_text()
        start = source.index("find_codex_bin() {")
        end = source.index("\n}\n", start) + 3
        source = source[:start] + 'find_codex_bin() {\n    echo ""\n}\n' + source[end:]
        launcher = scripts / "relay-bridge"
        self.write_executable(launcher, source)
        return launcher

    def mark_ready(self, home: Path, *, include_models: bool = True) -> None:
        """Skills, launch agent, Claude and (optionally) the speech model."""
        relatives = [
            ".claude/skills/relay-bridge/SKILL.md",
            ".claude/skills/relay-stop/SKILL.md",
            ".claude/skills/relay-dispatch/SKILL.md",
            ".claude/skills/relay-workflow/SKILL.md",
            ".codex/skills/relay-bridge/SKILL.md",
            ".codex/skills/relay-stop/SKILL.md",
            ".codex/skills/relay-dispatch/SKILL.md",
            ".codex/skills/relay-workflow/SKILL.md",
            "Library/LaunchAgents/com.relay.orchestrator.plist",
        ]
        if include_models:
            relatives += [".local/share/kokoro/kokoro-v1.0.onnx", ".local/share/kokoro/voices-v1.0.bin"]
        for relative in relatives:
            path = home / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("ready\n")
        (home / ".local/bin").mkdir(parents=True, exist_ok=True)
        self.write_executable(home / ".local/bin/claude", "#!/bin/bash\nexit 0\n")

    def fake_daemon(self, root: Path, content: str = "#!/bin/bash\nexit 0\n") -> Path:
        """A daemon binary where scripts/relay-orchestrator finds a cargo build."""
        daemon = root / "rust/target/debug/relay-orchestrator"
        daemon.parent.mkdir(parents=True)
        self.write_executable(daemon, content)
        return daemon

    @staticmethod
    def write_executable(path: Path, content: str) -> None:
        path.write_text(content)
        path.chmod(path.stat().st_mode | stat.S_IXUSR)


if __name__ == "__main__":
    unittest.main()
