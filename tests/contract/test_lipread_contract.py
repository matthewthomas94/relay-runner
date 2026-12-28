"""Lip-reading service contract: docs/specs/lipread-service-protocol.md."""

from __future__ import annotations

import os
import re
import shlex
import signal
import socket
import stat
import struct
import subprocess
import time
import unittest

from lipread_contract_support import (
    CLOSED,
    FPS,
    FRAME,
    LUMA,
    OPEN,
    REQUEST,
    SIDE,
    WAIT_SECONDS,
    Service,
    face,
    frame_payload,
    message,
)
from speech_contract_support import wait_until


def alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    return True


def frames_read(text: str) -> int:
    """The 25 fps frames that the test mode's text says it was given."""
    return int(re.fullmatch(r"frames (\d+) lip \d+ face \d+ beam \d+", text)[1])


class LipreadCase(unittest.TestCase):
    maxDiff = None

    def setUp(self):
        self.service = Service(self)


class ProcessTests(LipreadCase):
    """Process: the socket, the one connection and how the service ends."""

    def test_the_socket_is_private_and_removed_once_the_client_connected(self):
        self.service.spawn()
        wait_until(lambda: os.path.exists(self.service.socket_path), message="the service socket")
        mode = os.stat(self.service.socket_path).st_mode
        self.assertTrue(stat.S_ISSOCK(mode))
        self.assertEqual(stat.S_IMODE(mode), 0o600)
        self.service.connect()
        self.service.wait("ready")
        self.assertFalse(os.path.exists(self.service.socket_path))
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as second, self.assertRaises(OSError):
            second.connect(self.service.socket_path)

    def test_a_leftover_file_at_the_socket_path_is_replaced(self):
        with open(self.service.socket_path, "w") as leftover:
            leftover.write("stale")
        self.service.start()

    def test_it_exits_1_when_it_cannot_listen(self):
        self.service.socket_path = str(self.service.root / "missing" / "lipread.sock")
        self.service.spawn()
        self.assertEqual(self.service.wait_exit(), 1)
        self.assertTrue(self.service.stderr().strip(), "the reason goes to stderr")

    def test_a_wrong_command_line_exits_2(self):
        command = self.service.command()[:-2]
        self.assertEqual(subprocess.run(command, env=self.service.env(), capture_output=True).returncode, 2)

    def test_it_listens_before_the_model_is_loaded_and_loses_nothing_sent_meanwhile(self):
        self.service.spawn(RELAY_LIPREAD_TEST_LOAD_MS="1500")
        self.service.connect()
        self.service.phrase()
        self.service.wait("pending", id=1)
        self.assertEqual(self.service.named("ready", "final"), [])
        self.assertGreater(frames_read(self.service.wait("final", id=1)["text"]), 25)
        self.assertEqual(len(self.service.named("ready")), 1)

    def test_a_missing_model_is_reported_and_exits_1(self):
        self.service.spawn(RELAY_LIPREAD_TEST_MODE="", RELAY_LIPREAD_MODEL_DIR=str(self.service.root / "no-model"))
        self.service.connect()
        error = self.service.wait("error", code="model_unavailable")
        self.assertIn("no-model/encoder.safetensors", error["message"])
        self.assertEqual(self.service.wait_exit(), 1)
        self.assertEqual(self.service.named("ready"), [])

    def test_shutdown_ends_it_even_while_it_decodes(self):
        self.service.start(RELAY_LIPREAD_TEST_DECODE_MS="60000")
        self.service.phrase()
        self.service.wait("pending")
        self.service.request("shutdown")
        self.assertEqual(self.service.wait_exit(), 0)
        self.assertEqual(self.service.named("final"), [])

    def test_it_ends_when_its_client_leaves(self):
        self.service.start()
        self.service.sock.shutdown(socket.SHUT_RDWR)
        self.assertEqual(self.service.wait_exit(), 0)

    def test_signals_end_it(self):
        for number in (signal.SIGTERM, signal.SIGINT):
            for connected in (True, False):
                with self.subTest(signal=number.name, connected=connected):
                    service = Service(self)
                    if connected:
                        service.start()
                    else:
                        service.spawn()
                        wait_until(lambda: os.path.exists(service.socket_path), message="the service socket")
                    service.process.send_signal(number)
                    self.assertEqual(service.wait_exit(), 0)
                    self.assertFalse(os.path.exists(service.socket_path))

    def test_it_ends_when_its_parent_exits(self):
        # The shell starts the service, waits for its socket and exits.
        script = (
            f"{shlex.join(self.service.command())} </dev/null >/dev/null 2>&1 & pid=$!\n"
            f"while [ ! -S {shlex.quote(self.service.socket_path)} ]; do sleep 0.02; done\n"
            "echo $pid\n"
        )
        shell = subprocess.run(["/bin/sh", "-c", script], env=self.service.env(), capture_output=True, text=True,
                               timeout=WAIT_SECONDS, check=True)
        wait_until(lambda: not alive(int(shell.stdout)), WAIT_SECONDS, "the service to end")
        self.assertFalse(os.path.exists(self.service.socket_path))

    def test_nothing_is_written_anywhere_but_the_socket(self):
        self.service.start()
        self.service.phrase()
        self.service.wait("final", id=1)
        self.assertEqual(list(self.service.home.iterdir()), [])
        self.assertEqual(self.service.stderr(), "")
        self.assertEqual(self.service.stdout_path.read_text(), "")


class EventTests(LipreadCase):
    """Events: every event and its fields, over one phrase."""

    def test_a_phrase_from_the_first_frame_to_the_final_text(self):
        self.service.start()
        self.assertEqual(self.service.events, [
            {"event": "ready", "id": 0, "protocol": 1, "pid": self.service.process.pid, "test_mode": True},
        ])
        self.service.still(0.6)
        self.service.talk(1.5)
        # The preview needs the reader's attention, not only the frames.
        partial = self.service.wait("partial")
        self.service.still(1.3)
        final = self.service.wait("final")

        self.assertEqual(set(partial), {"event", "id", "text", "start", "end"})
        self.assertEqual(partial["id"], 1)
        # The uniform frame fills both crops.
        self.assertRegex(partial["text"], rf"^frames \d+ lip {LUMA} face {LUMA} beam 4$")
        self.assertRegex(final["text"], rf"^frames \d+ lip {LUMA} face {LUMA} beam 10$")
        self.assertEqual(set(final), {"event", "id", "text"})
        # 0.48 s before the start, 1.5 s of talking, and 0.33 s after the last movement.
        self.assertAlmostEqual(frames_read(final["text"]) / 25, 2.4, delta=0.15)
        pending = self.service.wait("pending")
        self.assertEqual(set(pending), {"event", "id", "text", "start", "end"})
        # The last preview stands in until the final text.
        self.assertEqual(pending["text"], self.service.named("partial")[-1]["text"])
        # The capture times of its first and last frame: the camera started at 1 s, talking 0.6 s later.
        self.assertEqual(partial["start"], pending["start"])
        self.assertAlmostEqual(pending["start"] / 1e6, 1.6 - 0.48, delta=0.1)
        self.assertAlmostEqual(pending["end"] / 1e6, 1.6 + 1.5 + 0.33, delta=0.2)
        self.assertEqual(self.service.story(), [("pending", 1), ("final", 1)])

    def test_face_events_follow_the_camera(self):
        self.service.start()
        self.service.away(0.2)
        self.service.still(0.6)
        self.service.talk(0.5)
        self.service.request("end_phrase")
        self.service.wait("boundary")
        faces = self.service.named("face")
        self.assertEqual({event["start"] for event in faces if event["active"]}, {self.service.wait("pending")["start"]})
        for event in faces:
            started = {"start"} if event["active"] else set()
            self.assertEqual(set(event), {"event", "id", "found", "active", "motion"} | started)
            self.assertEqual(event["active"], event["id"] == 1)
        states = [(event["found"], event["active"]) for event in faces]
        changes = [state for i, state in enumerate(states) if i == 0 or states[i - 1] != state]
        self.assertEqual(changes, [(False, False), (True, False), (True, True), (False, False)])
        self.assertAlmostEqual(max(event["motion"] for event in faces), 0.08, places=6)
        # One for each frame of a 30 fps camera, about, and one for the end.
        self.assertAlmostEqual(len(faces), 1.3 * FPS + 1, delta=3)

    def test_previews_do_not_hold_up_frames_and_stale_ones_are_dropped(self):
        self.service.start(RELAY_LIPREAD_TEST_DECODE_MS="500")
        self.service.still(0.6)
        started = time.monotonic()
        # Ten seconds of frames, 20 previews' worth, sent as fast as the service takes them.
        self.service.talk(10)
        wait_until(lambda: len(self.service.named("face", active=True)) > 9.5 * FPS, WAIT_SECONDS, "the frames")
        elapsed = time.monotonic() - started
        self.service.request("finish_now")
        self.service.wait("boundary")
        # Read one after the other they would have taken ten seconds.
        self.assertLessEqual(len(self.service.named("partial")), elapsed / 0.5 + 1)
        self.assertEqual(self.service.story(), [("pending", 1), ("final", 1), ("boundary", 1)])


class PhraseTests(LipreadCase):
    """Phrases: where they start and end."""

    def setUp(self):
        super().setUp()
        self.service.start()

    def seconds(self, number: int) -> float:
        return frames_read(self.service.wait("final", id=number)["text"]) / 25

    def test_a_still_mouth_or_no_face_is_no_phrase(self):
        self.service.still(3)
        self.service.away(3)
        self.service.request("end_phrase")
        self.assertEqual(self.service.wait("boundary"), {"event": "boundary", "id": 0, "op": "end_phrase"})
        self.assertEqual(self.service.story(), [("boundary", 0)])

    def test_a_pause_separates_phrases(self):
        self.service.phrase(1.0)
        self.service.phrase(2.0)
        self.assertAlmostEqual(self.seconds(2) - self.seconds(1), 1.0, delta=0.15)
        self.assertEqual([entry for entry in self.service.story() if entry[0] == "pending"],
                         [("pending", 1), ("pending", 2)])

    def test_losing_the_face_ends_a_phrase(self):
        self.service.still(0.6)
        self.service.talk(1)
        self.service.away(0.6)
        self.assertAlmostEqual(self.seconds(1), 1.5, delta=0.15)

    def test_a_face_that_is_gone_for_a_moment_does_not(self):
        self.service.still(0.6)
        self.service.talk(1)
        self.service.away(0.2)
        self.service.talk(1)
        self.service.request("end_phrase")
        self.service.wait("boundary")
        # The gap is filled with the frames around it.
        self.assertAlmostEqual(self.seconds(1), 2.7, delta=0.15)

    def test_a_gap_in_the_frames_ends_a_phrase(self):
        self.service.still(0.6)
        self.service.talk(1)
        self.service.micros += 800_000
        self.service.frame(CLOSED)
        self.assertAlmostEqual(self.seconds(1), 1.5, delta=0.15)

    def test_a_phrase_is_cut_after_17_8_seconds(self):
        self.service.still(0.6)
        self.service.talk(18.5)
        self.assertAlmostEqual(self.seconds(1), 17.8, delta=0.1)
        self.service.request("end_phrase")
        self.service.wait("pending", id=2)

    def test_a_twitch_has_no_text(self):
        self.service.still(0.6)
        # One small step: it moves for less than 0.18 s.
        for _ in range(3 * FPS):
            self.service.frame(CLOSED + 3.5)
        self.assertEqual(self.service.wait("final"), {"event": "final", "id": 1, "text": ""})
        self.assertEqual(self.service.named("partial"), [])


class RequestTests(LipreadCase):
    """Requests: end_phrase, finish_now and reset."""

    def test_end_phrase_answers_at_once_and_reads_the_phrase_in_full(self):
        self.service.start(RELAY_LIPREAD_TEST_DECODE_MS="300")
        self.service.still(0.6)
        self.service.talk(1)
        self.service.request("end_phrase")
        text = self.service.wait("final")["text"]
        self.assertTrue(text.endswith("beam 10"), text)
        # Every frame counts, also those after the last movement.
        self.assertAlmostEqual(frames_read(text) / 25, 1.5, delta=0.1)
        self.assertEqual(self.service.story(), [("pending", 1), ("boundary", 1), ("final", 1)])

    def test_end_phrase_can_cut_a_phrase_in_the_past(self):
        self.service.start()
        self.service.still(0.6)
        start = self.service.micros
        self.service.talk(3)
        self.service.request("end_phrase", at=start + 2_000_000)
        self.assertEqual(self.service.wait("boundary"), {"event": "boundary", "id": 1, "op": "end_phrase"})
        self.service.request("finish_now")
        self.assertEqual(self.service.wait("boundary", op="finish_now")["id"], 2)
        first, second = self.service.named("pending")
        self.assertAlmostEqual(first["end"], start + 2_000_000, delta=40_000)
        self.assertAlmostEqual(second["start"] - first["end"], 1_000_000 / 30, delta=1_000)
        lengths = [frames_read(final["text"]) / 25 for final in self.service.named("final")]
        self.assertAlmostEqual(lengths[0], 2.4, delta=0.15)
        self.assertAlmostEqual(lengths[1], 1.0, delta=0.1)

    def test_end_phrase_at_a_time_outside_the_phrase_changes_nothing(self):
        self.service.start()
        self.service.still(0.6)
        self.service.talk(1)
        self.service.request("end_phrase", at=1)
        self.assertEqual(self.service.wait("boundary")["id"], 1)
        self.service.request("finish_now")
        self.service.wait("boundary", op="finish_now")
        self.assertEqual([event["id"] for event in self.service.named("final")], [1])

    def test_finish_now_answers_when_every_phrase_has_its_text(self):
        self.service.start(RELAY_LIPREAD_TEST_DECODE_MS="300")
        self.service.phrase()
        self.service.still(0.6)
        self.service.talk(1)
        self.service.request("finish_now")
        self.assertEqual(self.service.wait("boundary"), {"event": "boundary", "id": 2, "op": "finish_now"})
        self.assertEqual([entry for entry in self.service.story() if entry[0] != "pending"],
                         [("final", 1), ("final", 2), ("boundary", 2)])
        beams = [final["text"].rsplit(" ", 1)[1] for final in self.service.named("final")]
        self.assertEqual(beams, ["10", "4"])

    def test_finish_now_without_a_phrase_answers_at_once(self):
        self.service.start()
        self.service.still(0.5)
        self.service.request("finish_now")
        self.assertEqual(self.service.wait("boundary"), {"event": "boundary", "id": 0, "op": "finish_now"})

    def test_reset_forgets_every_phrase(self):
        self.service.start(RELAY_LIPREAD_TEST_DECODE_MS="300")
        self.service.phrase()
        self.service.still(0.6)
        self.service.talk(1)
        self.service.request("finish_now")
        self.service.wait("pending", id=2)
        self.service.request("reset")
        self.assertEqual(self.service.wait("reset"), {"event": "reset", "id": 2})
        # The time may start again, and phrases keep counting.
        self.service.micros = 0
        self.service.phrase()
        self.service.wait("final", id=3)
        after = self.service.story()[self.service.story().index(("reset", 2)):]
        self.assertEqual(after, [("reset", 2), ("pending", 3), ("final", 3)])

    def test_with_three_phrases_waiting_the_next_one_keeps_its_preview(self):
        # Until the model is loaded nothing is read, so there is no preview either.
        self.service.spawn(RELAY_LIPREAD_TEST_LOAD_MS="4000")
        self.service.connect()
        for _ in range(4):
            self.service.still(0.2)
            self.service.talk(0.5)
            self.service.request("end_phrase")
        self.assertEqual(self.service.wait("final"), {"event": "final", "id": 4, "text": ""})
        self.assertEqual(self.service.named("ready"), [])
        for number in (1, 2, 3):
            self.assertTrue(self.service.wait("final", id=number)["text"])


class PunctuationTests(LipreadCase):
    """Punctuation: format, warm_punctuation and release_punctuation."""

    def format(self, number: int, text: str) -> str:
        self.service.request("format", id=number, text=text)
        event = self.service.wait("formatted", id=number)
        self.assertEqual(set(event), {"event", "id", "text"})
        return event["text"]

    def test_texts_are_answered_in_order_with_their_ids(self):
        self.service.start()
        texts = {7: "where are you", 0: "", 2**64 - 1: "you\u2019re \u201clate\u201d\n"}
        for number, text in texts.items():
            self.service.request("format", id=number, text=text)
        self.service.wait("formatted", id=2**64 - 1)
        self.assertEqual(self.service.named("formatted"), [
            {"event": "formatted", "id": number, "text": f"load 1 text {text}"} for number, text in texts.items()
        ])

    def test_the_model_is_loaded_once_until_it_is_released(self):
        self.service.start()
        self.service.request("release_punctuation")
        self.service.request("warm_punctuation")
        self.service.request("warm_punctuation")
        self.assertEqual(self.format(1, "a"), "load 1 text a")
        self.service.request("release_punctuation")
        # It loads by itself when it is needed.
        self.assertEqual(self.format(2, "b"), "load 2 text b")
        self.service.request("release_punctuation")
        self.service.request("warm_punctuation")
        self.assertEqual(self.format(3, "c"), "load 3 text c")
        # Neither request has an answer.
        self.assertEqual([event["event"] for event in self.service.events], ["ready"] + ["formatted"] * 3)

    def test_a_phrase_being_read_does_not_hold_it_up_nor_the_other_way_round(self):
        self.service.start(RELAY_LIPREAD_TEST_DECODE_MS="1500")
        self.service.phrase()
        self.service.wait("pending", id=1)
        self.service.request("warm_punctuation")
        self.assertEqual(self.format(9, "hello"), "load 1 text hello")
        self.service.request("release_punctuation")
        self.assertEqual(self.service.named("final"), [])
        self.assertTrue(self.service.wait("final", id=1)["text"].startswith("frames "))
        self.assertEqual(self.service.story(), [("pending", 1), ("final", 1)])

    def test_it_works_before_the_lip_reading_model_is_loaded(self):
        self.service.spawn(RELAY_LIPREAD_TEST_LOAD_MS="1500")
        self.service.connect()
        self.assertEqual(self.format(1, "hello"), "load 1 text hello")
        self.assertEqual(self.service.named("ready"), [])

    def test_reset_does_not_drop_it(self):
        self.service.start()
        self.service.request("format", id=1, text="hello")
        self.service.request("reset")
        self.service.wait("reset")
        self.service.wait("formatted", id=1)


class BadInputTests(LipreadCase):
    """Errors: a message the service cannot use is reported, and the connection goes on."""

    def setUp(self):
        super().setUp()
        self.service.start()

    def assert_refused(self, data: bytes, code: str) -> None:
        before = len(self.service.named("error"))
        self.service.send(data)
        error = wait_until(lambda: self.service.named("error")[before:], WAIT_SECONDS, code)[0]
        self.assertEqual(set(error), {"event", "id", "code", "message"})
        self.assertEqual((error["code"], error["id"]), (code, 0))

    def test_messages_it_cannot_use(self):
        good = frame_payload(0, face(CLOSED))
        not_a_number = face(float("nan"))
        far = (1e30, *face(CLOSED)[1:])
        cases = {
            "invalid_frame": [
                message(FRAME, b""),
                message(FRAME, good[:63]),
                message(FRAME, good[:-1]),
                message(FRAME, good + b"x"),
                message(FRAME, frame_payload(0, None, width=0, height=0)),
                message(FRAME, frame_payload(0, None, width=2**31, height=2**31, luma=b"")),
                message(FRAME, frame_payload(0, not_a_number)),
                message(FRAME, frame_payload(0, far)),
            ],
            "invalid_request": [
                message(REQUEST, b"reset"),
                message(REQUEST, b"\xff"),
                message(REQUEST, b"[]"),
                message(REQUEST, b'{"op": 1}'),
                message(REQUEST, b'{"op": "format", "text": "hello"}'),
                message(REQUEST, b'{"op": "format", "id": 1}'),
                message(REQUEST, b'{"op": "format", "id": -1, "text": "hello"}'),
                message(REQUEST, b'{"op": "format", "id": 1.5, "text": "hello"}'),
                message(REQUEST, b'{"op": "format", "id": 1, "text": ["hello"]}'),
            ],
            "unknown_op": [message(REQUEST, b'{"op": "rewind"}')],
            "unknown_message": [message(9, b"what")],
        }
        for code, inputs in cases.items():
            for number, data in enumerate(inputs):
                with self.subTest(code=code, number=number):
                    self.assert_refused(data, code)
        self.service.phrase()
        self.assertTrue(self.service.wait("final", id=1)["text"])

    def test_unknown_fields_are_ignored(self):
        self.service.request("finish_now", hurry=True)
        self.service.wait("boundary")

    def test_a_message_over_the_limit_ends_the_service(self):
        self.assert_refused(struct.pack("<IB", 16 * 1024 * 1024 + 1, FRAME), "message_too_large")
        self.assertEqual(self.service.wait_exit(), 1)

    def test_a_frame_from_the_past_is_ignored(self):
        self.service.still(0.6)
        self.service.talk(1)
        late = self.service.micros
        self.service.micros = 0
        self.service.away(2)
        self.service.micros = late
        self.service.request("end_phrase")
        self.assertAlmostEqual(frames_read(self.service.wait("final", id=1)["text"]) / 25, 1.5, delta=0.1)

    def test_any_anchors_are_survived(self):
        for anchors in ([0.0] * 8, [1e5, -1e5] * 4, [0, 0, 1e-30, 0, 0, 1e-30, 1e-30, 1e-30],
                        [5, 5, 5, 5, 5, 5, 99999, 5]):
            for opening in (OPEN, OPEN, CLOSED, CLOSED) * 3:
                payload = frame_payload(self.service.micros, (*anchors, opening, 50.0, 0.0), width=3, height=SIDE)
                self.service.send(message(FRAME, payload))
                self.service.micros += 33_333
        self.service.request("finish_now")
        self.assertTrue(self.service.wait("final", id=1)["text"])
        self.assertEqual(self.service.named("error"), [])


if __name__ == "__main__":
    unittest.main()
