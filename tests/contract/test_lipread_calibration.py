"""Lip calibration contract: docs/specs/lipread-calibration.md."""

from __future__ import annotations

import json
import os
import signal
import stat
import subprocess
import time
import unittest
from pathlib import Path

from lipread_contract_support import FRAME, REQUEST, SERVICE_CMD, WAIT_SECONDS, Service, message
from speech_contract_support import require_built, wait_until

DONE, FAILED, STOPPED = 0, 1, 3
# Enough to train on: 6 practice sentences and 8 for the test.
PRACTICE = [f"open file {name} please" for name in ("one", "two", "red", "blue", "left", "right")]
TEST = [f"now close {name} again" for name in ("one", "two", "red", "blue", "left", "right", "this", "that")]


class Recorder(Service):
    """`relay-lipread record` and its only client."""

    def __init__(self, test: unittest.TestCase):
        super().__init__(test)
        self.sentences = 0

    def command(self) -> list:
        require_built(SERVICE_CMD)
        return [*SERVICE_CMD, "record", "--socket", self.socket_path]

    def env(self, **overrides) -> dict:
        """No test mode: recording needs no model."""
        env = super().env(**overrides)
        del env["RELAY_LIPREAD_TEST_MODE"]
        return env

    def sentence(self, text: str, test: bool = False) -> int:
        self.sentences += 1
        self.request("sentence", id=self.sentences, text=text, test=test)
        return self.sentences

    def record(self, text: str, test: bool = False) -> dict:
        """Mouth a sentence and return what the recorder made of it."""
        number = self.sentence(text, test)
        self.phrase(1.0)
        return self.wait("take", id=number)


class CalibrationCase(unittest.TestCase):
    maxDiff = None

    def setUp(self):
        self.recorder = Recorder(self)
        self.home = self.recorder.home
        self.folder = self.home / "Library/Application Support/relay-runner/lip-calibration"
        self.model = self.recorder.root / "model"
        self.model.mkdir()
        (self.model / "encoder.safetensors").write_text("encoder")
        (self.model / "decoder.safetensors").write_text("decoder")

    def env(self, **overrides) -> dict:
        return {**Service.env(self.recorder), "RELAY_LIPREAD_MODEL_DIR": str(self.model), **overrides}

    def run_command(self, *args: str, **env) -> tuple[int, str, str]:
        done = subprocess.run([*SERVICE_CMD, *args], env=self.env(**env), capture_output=True, text=True,
                              timeout=WAIT_SECONDS)
        return done.returncode, done.stdout, done.stderr

    def events(self, *args: str, **env) -> tuple[int, list]:
        """A command that says how it goes, one JSON object per line."""
        status, out, err = self.run_command(*args, **env)
        self.assertEqual(err, "")
        return status, [json.loads(line) for line in out.splitlines()]

    def status(self) -> dict:
        code, out, _ = self.run_command("calibration")
        self.assertEqual(code, 0)
        return json.loads(out)

    def files(self) -> dict:
        """Every file under the home folder, and its bytes."""
        return {path.name: path.read_bytes() for path in self.home.rglob("*") if path.is_file()}

    def write_takes(self, practice: list = PRACTICE, test: list = TEST) -> None:
        """Takes as the recorder stores them, without going through it."""
        self.folder.mkdir(parents=True, exist_ok=True)
        for number, text in enumerate([*practice, *test], 1):
            header = json.dumps({"text": text, "test": number > len(practice), "frames": 10})
            (self.folder / f"{number:06}.take").write_bytes(header.encode() + b"\n" + bytes(10 * 2 * 96 * 96))


class RecordTests(CalibrationCase):
    """Recording: the sentence, the take and the head, without a model."""

    def setUp(self):
        super().setUp()
        self.recorder.start()

    def test_a_sentence_becomes_a_take_with_nothing_to_press(self):
        recorder = self.recorder
        self.assertEqual(recorder.events, [
            {"event": "ready", "id": 0, "protocol": 1, "pid": recorder.process.pid, "takes": []},
        ])
        take = recorder.record("Open the file, please!", test=True)
        frames = take.pop("frames")
        self.assertEqual(take, {"event": "take", "id": 1, "usable": True, "take": 1})
        self.assertTrue(35 <= frames <= 55, frames)
        files = self.files()
        self.assertEqual(list(files), ["000001.take"])
        header, _, crops = files["000001.take"].partition(b"\n")
        self.assertEqual(json.loads(header), {"text": "open the file please", "test": True, "frames": frames})
        # The lip crop and the face crop of every frame, and no more.
        self.assertEqual(len(crops), frames * 2 * 96 * 96)
        self.assertEqual(stat.S_IMODE(self.folder.stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE((self.folder / "000001.take").stat().st_mode), 0o600)
        self.assertEqual(recorder.stderr(), "")
        self.assertEqual(recorder.stdout_path.read_text(), "")

    def test_the_head_is_sent_while_the_camera_is_on(self):
        self.recorder.frame(None)
        self.recorder.frame(4.0)
        self.recorder.wait("face", found=True)
        gone, there = self.recorder.named("face")
        self.assertEqual(set(gone), {"event", "id", "found", "active", "motion"})
        self.assertEqual(set(there), {*gone, "x", "y", "size", "turn", "tilt"})
        # The reference face, on a frame of 256 by 256.
        self.assertAlmostEqual(there["x"], 0.505, 3)
        self.assertAlmostEqual(there["y"], 0.470, 3)
        self.assertAlmostEqual(there["size"], 0.212, 3)
        self.assertLess(abs(there["turn"]), 2)
        self.assertLess(abs(there["tilt"]), 1)

    def test_a_useless_take_is_named_and_the_sentence_stays_wanted(self):
        recorder = self.recorder
        number = recorder.sentence("open the file for me")
        recorder.phrase(0.4)
        self.assertEqual(recorder.wait("take", id=number),
                         {"event": "take", "id": number, "usable": False, "reason": "too_short"})
        self.assertEqual(self.files(), {})
        recorder.phrase(1.2)
        recorder.wait("take", id=number, usable=True)
        # Without a sentence there is nothing to take.
        recorder.phrase(1.2)
        recorder.away(4)
        recorder.request("discard")
        recorder.wait("discarded")
        self.assertEqual(len(recorder.named("take")), 2)

    def test_the_last_takes_can_be_discarded(self):
        recorder = self.recorder
        for text in ("open the file", "close the file"):
            recorder.record(text)
        for take in (2, 1, 0):
            recorder.request("discard")
            recorder.wait("discarded", take=take)
        self.assertEqual(self.files(), {})

    def test_recording_goes_on_where_it_was_left(self):
        self.recorder.record("open the file", test=True)
        self.recorder.request("shutdown")
        self.assertEqual(self.recorder.wait_exit(), 0)
        again = Recorder(self)
        again.home = self.home
        again.start()
        self.assertEqual(again.wait("ready")["takes"], [{"take": 1, "text": "open the file", "test": True}])
        self.assertEqual(again.record("close the file")["take"], 2)
        # Those were kept before; only this one is the client's to discard.
        for take in (2, 0):
            again.request("discard")
            again.wait("discarded", take=take)
        self.assertEqual(list(self.files()), ["000001.take"])

    def test_messages_that_make_no_sense_are_named(self):
        recorder = self.recorder
        for fields in ({}, {"id": 1, "text": "open"}, {"id": 1, "text": "...", "test": True},
                       {"id": -1, "text": "open", "test": True}, {"id": 1, "text": "日本", "test": True}):
            recorder.request("sentence", **fields)
        recorder.send(message(REQUEST, b"no"))
        recorder.send(message(FRAME, b"short"))
        recorder.request("dance")
        recorder.send(message(7, b""))
        wait_until(lambda: len(recorder.named("error")) == 9, WAIT_SECONDS, "nine errors")
        codes = [error["code"] for error in recorder.named("error")]
        self.assertEqual(codes, ["invalid_request"] * 6 + ["invalid_frame", "unknown_op", "unknown_message"])
        self.assertEqual(recorder.record("open the file")["usable"], True)

    def test_a_take_that_cannot_be_kept_is_reported(self):
        parent = self.folder.parent
        parent.mkdir(parents=True)
        self.folder.write_text("in the way")
        number = self.recorder.sentence("open the file")
        self.recorder.phrase(1.0)
        self.assertEqual(self.recorder.wait("error", id=number)["code"], "save_failed")
        self.assertNotIn("open the file", self.recorder.stderr())


class TrainTests(CalibrationCase):
    """Training and the test, with the model's stand-in."""

    def test_a_better_adapter_is_kept_and_used(self):
        self.write_takes()
        status, events = self.events("train")
        self.assertEqual(status, DONE)
        started, *progress, result = events
        self.assertEqual({**started, "pid": 0}, {"event": "started", "protocol": 1, "pid": 0, "test_mode": True,
                                                 "practice": 6, "test": 8})
        self.assertEqual({event["event"] for event in progress}, {"progress"})
        done = [event["done"] for event in progress]
        self.assertEqual(done, sorted(done))
        self.assertEqual({event["stage"] for event in progress}, {"training"})
        self.assertGreaterEqual(result.pop("seconds"), 0)
        self.assertEqual(result, {
            "event": "result", "in_use": "personal", "words": 32,
            "standard": {"errors": 6, "rate": 6 / 32}, "personal": {"errors": 2, "rate": 2 / 32},
        })
        after = self.status()
        self.assertEqual(len(after.pop("takes")), 14)
        self.assertEqual(after, {key: result[key] for key in ("in_use", "words", "standard", "personal")})
        self.assertTrue(self.serve()["personal"])
        kept = [name for name in self.files() if not name.endswith(".take")]
        self.assertEqual(len(kept), 2)
        for name in kept:
            self.assertEqual(stat.S_IMODE((self.folder / name).stat().st_mode), 0o600)

    def test_an_adapter_that_is_no_better_is_not_used(self):
        self.write_takes()
        self.events("train")
        status, events = self.events("train", RELAY_LIPREAD_TEST_PERSONAL_ERRORS="5")
        self.assertEqual((status, events[-1]["in_use"]), (DONE, "standard"))
        self.assertEqual(self.status()["in_use"], "standard")
        self.assertEqual([name for name in self.files() if not name.endswith(".take")], ["calibration.json"])
        self.assertNotIn("personal", self.serve())

    def serve(self, notes: str = "") -> dict:
        """What the lip-reading service says when it is ready, with this on its stderr."""
        service = Service(self)
        service.home = self.home
        service.start(RELAY_LIPREAD_MODEL_DIR=str(self.model))
        self.assertEqual(service.stderr(), notes)
        return service.wait("ready")

    def test_a_damaged_or_foreign_adapter_means_the_standard_model(self):
        self.write_takes()
        self.events("train")
        note = "relay-lipread: reading with the standard model: the personal adapter "
        (self.model / "encoder.safetensors").write_text("another")
        self.assertNotIn("personal", self.serve(note + "was made for another lip-reading model\n"))
        (self.model / "encoder.safetensors").write_text("encoder")
        self.assertTrue(self.serve()["personal"])
        adapter = next(self.folder.glob("adapter-*"))
        adapter.write_text("damaged")
        self.assertNotIn("personal", self.serve(note + "is damaged\n"))
        self.assertEqual(self.run_command("calibration")[2], "relay-lipread: the personal adapter is damaged\n")

    def test_too_few_sentences_are_refused(self):
        for practice, test in ((PRACTICE[:5], TEST), (PRACTICE, TEST[:7]), ([], []),
                               # A sentence of the test does not count as practice, whatever its take says.
                               ([*PRACTICE[:5], TEST[0]], TEST), ([*PRACTICE[:5], PRACTICE[0]], TEST)):
            subprocess.run(["rm", "-rf", str(self.folder)], check=True)
            self.write_takes(practice, test)
            status, events = self.events("train")
            self.assertEqual((status, [event["code"] for event in events]), (FAILED, ["not_enough_sentences"]))

    def start(self, **env) -> subprocess.Popen:
        """A training that has begun and will take long."""
        process = subprocess.Popen([*SERVICE_CMD, "train"], stdout=subprocess.PIPE, text=True,
                                   env=self.env(RELAY_LIPREAD_TEST_TRAIN_MS="60000", **env))
        self.addCleanup(process.stdout.close)
        self.addCleanup(process.wait)
        self.addCleanup(process.kill)
        self.assertEqual(json.loads(process.stdout.readline())["event"], "started")
        return process

    def test_stopping_leaves_everything_as_it_was(self):
        self.write_takes()
        self.events("train")
        before = self.files()
        for stop in (signal.SIGTERM, signal.SIGINT):
            process = self.start()
            asked = time.monotonic()
            process.send_signal(stop)
            self.assertEqual(process.wait(WAIT_SECONDS), STOPPED)
            self.assertLess(time.monotonic() - asked, 1)
            last = json.loads(process.stdout.read().splitlines()[-1])
            self.assertEqual(last, {"event": "stopped", "reason": "request"})
            self.assertEqual(self.files(), before)
        self.assertEqual(self.status()["in_use"], "personal")

    def test_it_stops_when_the_app_is_gone(self):
        self.write_takes()
        shell = subprocess.run(["/bin/sh", "-c", '"$@" >/dev/null & echo $!; sleep 0.5', "sh", *SERVICE_CMD, "train"],
                               env=self.env(RELAY_LIPREAD_TEST_TRAIN_MS="60000"), capture_output=True, text=True,
                               timeout=WAIT_SECONDS, check=True)

        def gone() -> bool:
            try:
                os.kill(int(shell.stdout), 0)
            except ProcessLookupError:
                return True
            return False

        wait_until(gone, WAIT_SECONDS, "the training to end")

    def test_live_reading_and_training_never_hold_the_model_together(self):
        self.write_takes()
        service = Service(self)
        service.start(RELAY_LIPREAD_MODEL_DIR=str(self.model))
        status, events = self.events("train")
        self.assertEqual((status, [event["code"] for event in events]), (FAILED, ["model_in_use"]))
        service.request("shutdown")
        service.wait_exit()
        # The other way round the training gives way.
        process = self.start()
        service = Service(self)
        service.start(RELAY_LIPREAD_MODEL_DIR=str(self.model))
        self.assertEqual(process.wait(WAIT_SECONDS), STOPPED)
        last = json.loads(process.stdout.read().splitlines()[-1])
        self.assertEqual(last, {"event": "stopped", "reason": "live_reading"})

    def test_only_one_training_runs_and_nothing_is_deleted_under_it(self):
        self.write_takes()
        process = self.start()
        status, events = self.events("train")
        self.assertEqual((status, [event["code"] for event in events]), (FAILED, ["already_training"]))
        status, _, err = self.run_command("delete-calibration")
        self.assertEqual((status, err), (1, "relay-lipread: a training is running; stop it first\n"))
        self.assertEqual(len(self.files()), 14)
        process.kill()
        process.wait()
        self.assertEqual(self.run_command("delete-calibration"), (0, "", ""))

    def test_a_missing_model_is_named(self):
        self.write_takes()
        env = self.env()
        del env["RELAY_LIPREAD_TEST_MODE"]
        done = subprocess.run([*SERVICE_CMD, "train"], env=env, capture_output=True, text=True, timeout=WAIT_SECONDS)
        self.assertEqual((done.returncode, json.loads(done.stdout)["code"]), (FAILED, "model_unavailable"))

    def test_deleting_removes_every_file(self):
        self.write_takes()
        self.events("train")
        self.assertEqual(self.run_command("delete-calibration"), (0, "", ""))
        self.assertFalse(self.folder.exists())
        self.assertEqual(self.files(), {})
        # Also when there is nothing.
        self.assertEqual(self.run_command("delete-calibration"), (0, "", ""))
        self.assertEqual(self.status(), {"in_use": "standard", "takes": []})

    def test_no_text_of_a_sentence_is_said_or_stored_but_with_its_crops(self):
        self.write_takes()
        for command in ("train", "compare"):
            _, out, err = self.run_command(command)
            for text in (*PRACTICE, *TEST):
                self.assertNotIn(text, out + err)
        others = [data for name, data in self.files().items() if not name.endswith(".take")]
        self.assertFalse(any(text.encode() in data for data in others for text in (*PRACTICE, *TEST)))


class CompareTests(CalibrationCase):
    def test_a_table_of_every_number_of_sentences(self):
        self.write_takes([f"open the {'very ' * number}old file" for number in range(20)])
        before = self.files()
        status, out, err = self.run_command("compare")
        self.assertEqual(status, DONE, err)
        rows = [line.split() for line in out.splitlines()]
        self.assertEqual([row[:2] for row in rows[1:]], [
            ["standard", "-"], *([number, pick] for number in ("6", "12", "20") for pick in ("1", "2", "3", "average")),
        ])
        self.assertEqual(rows[1][2:6], ["18.8%", "6", "of", "32"])
        self.assertEqual(rows[-1][2:6], ["6.2%", "2", "of", "32"])
        # Which reader is in use is not its business.
        self.assertEqual(self.files(), before)

    def test_it_needs_all_twenty(self):
        self.write_takes()
        status, out, _ = self.run_command("compare")
        self.assertEqual((status, out), (FAILED, "error: 6 of the 20 practice sentences are recorded; "
                                                 "record the others first.\n"))


class SentenceTests(CalibrationCase):
    def test_the_sentences_to_show(self):
        status, out, _ = self.run_command("sentences")
        sentences = json.loads(out)
        self.assertEqual(status, 0)
        self.assertEqual([sum(s["test"] is test for s in sentences) for test in (False, True)], [20, 8])
        self.assertTrue(all(set(s) == {"text", "test"} for s in sentences))


if __name__ == "__main__":
    unittest.main()
