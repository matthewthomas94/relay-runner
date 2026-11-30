"""RR-569: the daemon on a Mac without Apple's command line developer tools.

The `git` on the daemon's PATH stands in for Apple's /usr/bin/git launcher: it
records each call, prints the developer-tools note and fails. The resolver
sees a search path holding only /usr/bin, an xcode-select that finds no
developer folder, and Relay's own Git as scripts/build-git.sh builds it. The
artifact migration, a ticket write, a dispatch into a worktree, the worker's
own commits (by name, as agents run git), the review and the merge all run
on Relay's Git, and the stand-in is never called. With a real Git on the
search path, that Git is the one used.

Needs Relay's Git: run scripts/build-git.sh, or name a build with
RELAY_TEST_GIT.
"""

from __future__ import annotations

import os
import shlex
import subprocess
import unittest
from pathlib import Path

from orchestrator_contract_support import (
    ARTIFACT_REF, GIT, REPO_ROOT, RUST_BIN_DIR, Sandbox, b64, git, require_built, ticket_markdown,
)

APPLE_NOTE = (
    "xcode-select: note: No developer tools were found, requesting install.\n"
    "If developer tools are located at a non-default location on disk, use `sudo xcode-select "
    "--switch path`, specifying the Xcode that you wish to use for command line developer tools, "
    "and cancel the installation dialog.\n"
)


def relay_git_build():
    configured = os.environ.get("RELAY_TEST_GIT", "").strip()
    if configured:
        return Path(configured)
    builds = sorted((REPO_ROOT / ".build" / "git").glob("v*/git/bin/git"))
    return builds[-1] if builds else None


def write_program(path: Path, text: str) -> None:
    path.write_text(text)
    path.chmod(0o755)


class BaseMacGitTests(unittest.TestCase):
    maxDiff = None

    def setUp(self):
        relay_git = relay_git_build()
        if relay_git is None or not os.access(relay_git, os.X_OK):
            self.skipTest("Relay's Git is not built; run scripts/build-git.sh")
        self.relay_git = relay_git
        self.box = Sandbox(self.addCleanup)
        stubs = self.box.root / "stubs"
        stubs.mkdir()
        self.stub_log = self.box.root / "stub-git.log"
        self.stub_log.write_text("")
        # The daemon's PATH starts with the sandbox bin: its git is the stand-in.
        (self.box.bin / "git").unlink()
        write_program(self.box.bin / "git", "#!/bin/sh\nprintf '%%s\\n' \"$*\" >> %s\nprintf %s >&2\nexit 1\n"
                      % (shlex.quote(str(self.stub_log)), shlex.quote(APPLE_NOTE)))
        self.xcode_select = stubs / "xcode-select"
        write_program(self.xcode_select, "#!/bin/sh\n"
                      "echo 'xcode-select: error: unable to get active developer directory' >&2\nexit 2\n")
        self.box.extra_environment.update({
            "RELAY_GIT_SEARCH_PATH": "/usr/bin",
            "RELAY_XCODE_SELECT": str(self.xcode_select),
            "RELAY_BUNDLED_GIT": str(self.relay_git),
        })

    def stub_calls(self) -> list:
        return [line for line in self.stub_log.read_text().splitlines() if line]

    def git_path(self, environment: dict) -> subprocess.CompletedProcess:
        command = [str(RUST_BIN_DIR / "relay-rs"), "git-path"]
        require_built(command)
        return subprocess.run(command, env=environment, capture_output=True, text=True, check=False)

    def test_the_resolver_picks_relays_git_without_running_the_launcher(self):
        done = self.git_path(self.box.environment())
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(done.stdout.splitlines(), [str(self.relay_git), str(self.relay_git.parent)])
        self.assertEqual(self.stub_calls(), [])

    def test_a_real_git_on_the_search_path_is_the_users_and_leaves_path_alone(self):
        user_bin = self.box.root / "user-bin"
        user_bin.mkdir()
        os.symlink(GIT, str(user_bin / "git"))
        environment = self.box.environment()
        environment["RELAY_GIT_SEARCH_PATH"] = "%s:/usr/bin" % user_bin
        done = self.git_path(environment)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(done.stdout.splitlines(), [str(user_bin / "git"), ""])

    def test_no_git_at_all_runs_nothing_and_says_so(self):
        environment = self.box.environment()
        environment["RELAY_BUNDLED_GIT"] = str(self.box.root / "missing" / "git")
        done = self.git_path(environment)
        self.assertEqual(done.returncode, 1)
        self.assertIn("Relay Runner has no Git to run", done.stderr)
        self.assertEqual(self.stub_calls(), [])

    def test_ticket_write_dispatch_worktree_and_merge_run_on_relays_git(self):
        box = self.box
        repo = box.artifact_project("base-mac", tickets=[("CT-1", {})], next_id=2)
        box.start()

        def scope(**extra) -> dict:
            body = {"repo_path": str(repo), "project_scope_token": box.scope_token(repo)}
            body.update(extra)
            return body

        claim = box.post("/v1/artifacts/tickets/claim-next-id", scope(request_id="claim-1"))
        self.assertEqual(claim.status, 201, claim)
        self.assertEqual(claim.json["ticket_id"], "CT-2")
        written = box.post("/v1/artifacts/tickets/write", scope(
            ticket_id="CT-2", markdown_base64=b64(ticket_markdown("CT-2")), request_id="write-1",
        ))
        self.assertEqual(written.status, 200, written)
        self.assertIn(".orchestrator/CT-2.md",
                      git(repo, "ls-tree", "-r", "--name-only", ARTIFACT_REF).splitlines())

        dispatched = box.post("/v1/runs", scope(ticket_id="CT-1"))
        self.assertEqual(dispatched.status, 202, dispatched)
        run = dispatched.json["run"]
        merged = box.wait_for_run(run["id"], "Merged")
        self.assertIsNone(merged["last_error"])
        self.assertEqual(git(repo, "log", "-1", "--format=%s"), "merge CT-1 worker run %d" % run["id"])
        worker = git(repo, "log", "--no-merges", "-1", "--format=%an", "HEAD^2")
        self.assertEqual(worker, "Scripted Worker")
        self.assertEqual(self.stub_calls(), [], "Apple's launcher stand-in was run")


if __name__ == "__main__":
    unittest.main()
