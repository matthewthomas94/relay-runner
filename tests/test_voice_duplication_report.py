"""RR-637: the voice duplication report over the utterance debug log."""

from __future__ import annotations

import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import tempfile
import unittest


ROOT = os.path.dirname(os.path.dirname(__file__))
SCRIPT = os.path.join(ROOT, "scripts", "voice-duplication-report")
LOADER = importlib.machinery.SourceFileLoader("voice_duplication_report", SCRIPT)
SPEC = importlib.util.spec_from_loader("voice_duplication_report", LOADER)
report = importlib.util.module_from_spec(SPEC)
LOADER.exec_module(report)


def utterance(seq, at, origin, text, spoken=True, **fields):
    return {
        "at": at,
        "relay_command_seq": seq,
        "relay_command_id": f"cmd-{seq}",
        "origin": origin,
        "text": text,
        "spoken": spoken,
        **fields,
    }


RECORDS = [
    # A final that repeated the messenger's answer before adding to it.
    utterance(152, 1.0, "messenger", "Nothing needed right now; the chat tickets wait.",
              kind="conversation"),
    utterance(152, 2.0, "pm", "Nothing needed right now. They start after the merge.",
              realization_decision="full", suppression_reason="authoritative_final_direct",
              authoritative_text="Nothing needed right now. They start after the merge.",
              arbitration_ms=0.4),
    # A trimmed final, a progress line after it and a second final.
    utterance(150, 3.0, "messenger", "Looking at the white option borders.", kind="handoff"),
    utterance(150, 4.0, "pm", "The borders are gone.", realization_decision="delta",
              suppression_reason="repeated_played_speech",
              authoritative_text="Looking at the white option borders. The borders are gone.",
              arbitration_ms=0.7),
    utterance(150, 5.0, "progress", "Still checking.", kind="progress"),
    utterance(150, 6.0, "pm", "Done.", realization_decision="full"),
    # A silent final.
    utterance(153, 7.0, "messenger", "You're welcome.", kind="conversation"),
    utterance(153, 8.0, "pm", "", spoken=False, realization_decision="suppress",
              suppression_reason="answered_by_messenger", authoritative_text="You're welcome!"),
]


class VoiceDuplicationReportTests(unittest.TestCase):
    def test_counts_repeats_trims_silences_and_extra_speech(self):
        reports = report.command_reports(RECORDS, 20)
        by_seq = {entry["relay_command_seq"]: entry for entry in reports}
        self.assertEqual(by_seq[152]["repeated"], ["Nothing needed right now."])
        self.assertEqual(by_seq[150]["repeated"], [])
        self.assertEqual(by_seq[150]["spoken_finals"], 2)
        self.assertEqual(by_seq[150]["progress_after_final"], 1)

        totals = report.summary(reports)
        self.assertEqual(totals["commands"], 3)
        self.assertEqual(totals["messenger_then_final"], 3)
        self.assertEqual(totals["finals_repeating_messenger"], 1)
        self.assertEqual(totals["finals_trimmed"], 1)
        self.assertEqual(totals["finals_silent"], 1)
        self.assertEqual(totals["commands_with_two_spoken_finals"], 1)
        self.assertEqual(totals["progress_after_final"], 1)
        self.assertEqual(totals["max_arbitration_ms"], 0.7)

    def test_runs_over_a_log_file(self):
        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, "utterances.jsonl")
            with open(path, "w", encoding="utf-8") as handle:
                for record in RECORDS:
                    handle.write(json.dumps(record) + "\n")
                handle.write("not json\n")
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                self.assertEqual(report.main(["--log", path, "--commands", "2"]), 0)
            text = output.getvalue()
            self.assertNotIn("command 152", text)
            self.assertIn("TWO FINALS", text)
            self.assertIn("final silent (answered_by_messenger)", text)
            self.assertIn("over 2 commands", text)

            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                self.assertEqual(report.main(["--log", path, "--json"]), 0)
            self.assertEqual(json.loads(output.getvalue())["summary"]["commands"], 3)

    def test_a_missing_log_is_reported(self):
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(report.main(["--log", "/nonexistent/utterances.jsonl"]), 1)


if __name__ == "__main__":
    unittest.main()
