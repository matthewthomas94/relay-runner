"""Chat journal contract (RR-556): what the hook records for the Workspace chat.

`UserPromptSubmit` records the user's turn and `Stop` the provider's whole
final message, one JSON line each in the session spool, for both providers.
"""

from __future__ import annotations

import time
import unittest

from hook_contract_support import COMPLETION_PREFIX, ContractCase, sha256_hex

PROMPT = "ship the release notes"
# Longer than the bridge's 2000-character preview and the 8192-byte FIFO buffer.
FINAL = "## Release notes\n\n" + "\n".join(["- d\u00e9j\u00e0 vu \u2705 a line of the full reply"] * 400)
SHORT = "Release notes are ready."
JOURNAL = "relay_chat_events.jsonl"


class ChatJournalContract:
    """Cases every provider must satisfy."""

    @property
    def journal(self):
        return self.box.spool / JOURNAL

    def entries(self) -> list:
        return self.box.jsonl(self.journal)

    def submit(self, *, turn="turn-1", prompt=PROMPT, env=None, **fields):
        result = self.box.hook(self.box.payload("UserPromptSubmit", turn=turn, prompt=prompt, **fields), env=env)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result

    def stop(self, *, turn="turn-1", text=FINAL, env=None, event="Stop"):
        result = self.box.hook(self.box.payload(event, turn=turn, last_assistant_message=text), env=env)
        self.assertQuietSuccess(result)
        return result

    def test_relay_turn_is_recorded_with_its_command_and_source(self):
        started = time.time()
        self.box.claim(7, PROMPT, agent_prompt="[context]\n" + PROMPT, input_source="remote", device_id="phone-1")
        result = self.submit(prompt="[context]\n" + PROMPT)

        (entry,) = self.entries()
        self.assertRecent(entry.pop("at"), started)
        self.assertEqual(entry, {
            "kind": "user",
            "origin": "relay",
            "text": PROMPT,
            "relay_command_seq": 7,
            "relay_command_id": "cmd-7",
            "input_source": "remote",
            "device_id": "phone-1",
        })
        self.assertEqual(self.box.mode(self.journal), 0o600)
        self.assertNotIn(PROMPT, result.stderr)

    def test_relay_turn_from_the_mac_microphone_names_no_source(self):
        self.box.claim(7, PROMPT)
        self.submit()
        (entry,) = self.entries()
        self.assertEqual(entry["origin"], "relay")
        self.assertNotIn("input_source", entry)
        self.assertNotIn("device_id", entry)

    def test_prompt_typed_in_the_terminal_is_recorded_as_manual(self):
        # A claim for other words is not this prompt.
        self.box.claim(7, "something else entirely")
        self.box.write_manual_evidence()
        self.submit(prompt="/model")
        (entry,) = self.entries()
        entry.pop("at")
        self.assertEqual(entry, {"kind": "user", "origin": "manual", "text": "/model"})

    def test_stop_records_the_whole_final_message(self):
        started = time.time()
        self.box.claim(7, PROMPT)
        self.submit()
        self.stop()

        user, final = self.entries()
        self.assertEqual(user["kind"], "user")
        self.assertRecent(final.pop("at"), started)
        self.assertEqual(final, {"kind": "final", "text": FINAL})

    def test_stop_for_a_turn_typed_in_the_terminal_is_recorded_too(self):
        self.box.write_manual_evidence()
        self.submit(prompt="what changed?")
        self.stop(text="Nothing yet.")
        self.assertEqual([(entry["kind"], entry["text"]) for entry in self.entries()],
                         [("user", "what changed?"), ("final", "Nothing yet.")])

    def test_continuations_are_not_the_users_words(self):
        # A provider continuation.
        self.submit(parent_tool_use_id="toolu_1")
        # The app's own context continuation, typed for the user.
        self.box.write_manual_evidence(
            continuation_source={"provider": self.provider}, prompt_sha256=sha256_hex(PROMPT)
        )
        self.submit(turn="turn-2")
        # A prompt without text.
        self.submit(turn="turn-3", prompt="")
        self.assertEqual(self.entries(), [])

    def test_nothing_is_recorded_without_foreground_ownership(self):
        env = self.box.env(RELAY_ACTOR_ROLE="worker")
        self.box.claim(7, PROMPT)
        self.submit(env=env)
        self.box.hook(self.box.payload("Stop", last_assistant_message=FINAL), env=env)
        self.assertFalse(self.journal.exists())

    def test_a_session_without_a_spool_keeps_no_journal(self):
        env = self.box.env(RELAY_SESSION_SPOOL_DIR=None)
        self.box.claim(7, PROMPT)
        self.submit(env=env)
        self.stop(env=env, text=SHORT)
        self.assertFalse(self.journal.exists())
        self.assertTrue(self.box.fifo_lines()[-1].startswith(COMPLETION_PREFIX))

    def test_a_journal_that_cannot_be_written_does_not_fail_the_turn(self):
        env = self.box.env(RELAY_SESSION_SPOOL_DIR=self.box.root / "missing" / "spool")
        self.box.claim(7, PROMPT)
        self.submit(env=env)
        self.stop(env=env, text=SHORT)
        self.assertTrue(self.box.fifo_lines()[-1].startswith(COMPLETION_PREFIX))


class ClaudeChatJournal(ChatJournalContract, ContractCase):
    provider = "claude"

    def test_stop_failure_ends_the_turn_without_text(self):
        self.box.claim(7, PROMPT)
        self.submit()
        self.stop(event="StopFailure", text="ignored")
        final = self.entries()[-1]
        final.pop("at")
        self.assertEqual(final, {"kind": "final", "text": "", "failed": True})


class CodexChatJournal(ChatJournalContract, ContractCase):
    provider = "codex"


if __name__ == "__main__":
    unittest.main()
