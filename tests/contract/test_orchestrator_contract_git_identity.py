"""RR-573: Relay's commits on a Mac with no Git identity.

A base Mac has no `user.name` or `user.email`, and `user.useConfigOnly=true`
stops Git guessing one, so a commit without an identity fails. The daemon's
home holds only that setting, and the projects carry no identity of their
own. A ticket write (on the artifact branch and on a legacy board), a
worker's own commits, the worker merge and a merge resumed after an
integration block all succeed under Relay's identity. With an identity
configured, the user's is the one used. The user's config is never written.
"""

from __future__ import annotations

import unittest

from orchestrator_contract_support import (
    ARTIFACT_REF, Sandbox, b64, git, ticket_markdown,
)

RELAY = "Relay Runner <relay-runner@localhost>"
USER = "Ada Lovelace <ada@example.com>"
NO_IDENTITY = "[user]\n\tuseConfigOnly = true\n"


def identity(repo, revision: str, which: str = "a") -> str:
    """`Name <email>` of the author (`a`) or committer (`c`) of `revision`."""
    return git(repo, "log", "-1", "--format=%{0}n <%{0}e>".format(which), revision)


class GitIdentityTests(unittest.TestCase):
    maxDiff = None

    def start(self, gitconfig: str = NO_IDENTITY) -> Sandbox:
        box = Sandbox(self.addCleanup)
        self.gitconfig = box.home / ".gitconfig"
        self.gitconfig.write_text(gitconfig)
        self.box = box
        return box

    def without_identity(self, repo) -> None:
        """Drop the repository identity the fixture gives every project."""
        git(repo, "config", "--unset", "user.name")
        git(repo, "config", "--unset", "user.email")

    def assert_config_untouched(self, gitconfig: str = NO_IDENTITY) -> None:
        self.assertEqual(self.gitconfig.read_text(), gitconfig)

    def legacy_project(self, name: str, next_id: int = 2):
        box = self.box
        repo = box.make_repo(name, next_id=next_id)
        box.write_ticket(repo, "CT-1")
        self.without_identity(repo)
        box.register(repo)
        return repo

    def author_ticket(self, repo, request_id: str = "action-1") -> None:
        response = self.box.post("/v1/orchestrator-actions", {
            "repo_path": str(repo), "request_id": request_id,
            "actions": [{
                "kind": "create_ticket", "title": "Made by an action", "description": "Do it.",
                "acceptance_criteria": ["It is done."], "worker_model": "balanced",
                "worker_effort": "medium", "worker_sizing_rationale": "Small and scripted.",
                "worker_provider_notes": "none",
            }],
        })
        self.assertEqual(response.status, 202, response)
        self.assertEqual(git(repo, "log", "-1", "--format=%s"), "chore: author CT-2 ticket")
        self.assertEqual(git(repo, "status", "--porcelain"), "")

    def dispatch_and_merge(self, repo, ticket_id: str = "CT-1") -> dict:
        box = self.box
        box.plan("implementation", ticket_id, inherit_identity=True)
        dispatched = box.post("/v1/runs", {"repo_path": str(repo), "ticket_id": ticket_id})
        self.assertEqual(dispatched.status, 202, dispatched)
        merged = box.wait_for_run(dispatched.json["run"]["id"], "Merged")
        self.assertIsNone(merged["last_error"])
        self.assertEqual(git(repo, "log", "-1", "--format=%s"),
                         "merge %s worker run %d" % (ticket_id, merged["id"]))
        return merged

    def test_the_artifact_board_and_a_merge_work_with_no_identity(self):
        box = self.start()
        repo = box.artifact_project("artifacts", tickets=[("CT-1", {})], next_id=2)
        self.without_identity(repo)
        box.start()
        scope = {"repo_path": str(repo), "project_scope_token": box.scope_token(repo)}

        claim = box.post("/v1/artifacts/tickets/claim-next-id", dict(scope, request_id="claim-1"))
        self.assertEqual(claim.status, 201, claim)
        written = box.post("/v1/artifacts/tickets/write", dict(
            scope, ticket_id="CT-2", markdown_base64=b64(ticket_markdown("CT-2")), request_id="write-1",
        ))
        self.assertEqual(written.status, 200, written)
        self.assertEqual(identity(repo, ARTIFACT_REF), RELAY)

        box.plan("artifact-implementation", "CT-1", inherit_identity=True)
        dispatched = box.post("/v1/runs", dict(scope, ticket_id="CT-1"))
        self.assertEqual(dispatched.status, 202, dispatched)
        merged = box.wait_for_run(dispatched.json["run"]["id"], "Merged")
        self.assertIsNone(merged["last_error"])
        self.assertEqual(identity(repo, "HEAD"), RELAY)
        self.assertEqual(identity(repo, "HEAD", "c"), RELAY)
        self.assertEqual(identity(repo, "HEAD^2"), RELAY, "the worker's own commit")
        self.assert_config_untouched()

    def test_a_legacy_ticket_write_worker_and_merge_work_with_no_identity(self):
        box = self.start()
        repo = self.legacy_project("legacy")
        box.start()

        self.author_ticket(repo)
        self.assertEqual(identity(repo, "HEAD"), RELAY)
        self.assertEqual(identity(repo, "HEAD", "c"), RELAY)

        self.dispatch_and_merge(repo)
        self.assertEqual(identity(repo, "HEAD"), RELAY)
        self.assertEqual(identity(repo, "HEAD", "c"), RELAY)
        self.assertEqual(identity(repo, "HEAD^2"), RELAY, "the worker's own commit")
        self.assert_config_untouched()

    def test_an_integration_resumed_after_a_dirty_checkout_works_with_no_identity(self):
        box = self.start()
        repo = self.legacy_project("integration")
        box.start()
        hold = box.hold("integration")
        box.plan("implementation", "CT-1", inherit_identity=True, hold=str(hold))
        dispatched = box.post("/v1/runs", {"repo_path": str(repo), "ticket_id": "CT-1"})
        self.assertEqual(dispatched.status, 202, dispatched)
        run_id = dispatched.json["run"]["id"]
        box.wait_for_run(run_id, "Running")

        scratch = repo / "scratch.txt"
        scratch.write_text("the user's own unsaved work\n")
        box.release(hold)
        blocked = box.wait_for_run(run_id, "IntegrationBlocked")
        self.assertIn("scratch.txt", blocked["last_error"])

        scratch.unlink()
        resumed = box.post("/v1/queue-drain/reconcile", {"repo_path": str(repo)})
        self.assertEqual(resumed.status, 200, resumed)
        box.wait_for_run(run_id, "Merged")
        self.assertEqual(git(repo, "log", "-1", "--format=%s"), "merge CT-1 worker run %d" % run_id)
        self.assertEqual(identity(repo, "HEAD"), RELAY)
        self.assertEqual(identity(repo, "HEAD", "c"), RELAY)
        self.assert_config_untouched()

    def test_the_users_configured_identity_is_still_used(self):
        configured = NO_IDENTITY + "\tname = Ada Lovelace\n\temail = ada@example.com\n"
        box = self.start(configured)
        repo = self.legacy_project("configured")
        box.start()

        self.author_ticket(repo)
        self.assertEqual(identity(repo, "HEAD"), USER)
        self.dispatch_and_merge(repo)
        self.assertEqual(identity(repo, "HEAD"), USER)
        self.assertEqual(identity(repo, "HEAD", "c"), USER)
        self.assertEqual(identity(repo, "HEAD^2"), USER, "the worker's own commit")
        self.assert_config_untouched(configured)


if __name__ == "__main__":
    unittest.main()
