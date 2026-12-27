"""Speech service contract: nothing is heard while a note is recorded (RR-673).

Section "Recordings" of docs/specs/speech-service-protocol.md.
"""

from __future__ import annotations

import time
import unittest

from speech_contract_support import LONG, SHORT, FakeDevice, SpeechCase, wait_until

KINDS = ["handoff", "progress", "clarification", "final", "fallback", "control"]
SOURCES = ["completion", "orchestrator", "messenger", "lifecycle"]
REPLIES = ["clarification", "final", "fallback"]
FOUR_HOURS = 4 * 60 * 60


class RecordingCase(SpeechCase):
    def record(self, source: str = "mac", state: str = "recording", started_at: float | None = None) -> bool:
        fields = {} if started_at is None else {"started_at": started_at}
        return self.conn.request("recording", source=source, state=state, **fields)["quiet"]

    def heard(self) -> list:
        """What reached the Mac's output, the chime included."""
        return self.box.playback("chunk_started") + self.box.playback("chime")

    def assertSilent(self, *devices: FakeDevice, seconds: float = 0.4) -> None:
        # Longer than the worker's idle tick, in which it plays what waits.
        self.assertStays(lambda: not self.heard(), seconds, "something was heard on the Mac")
        for device in devices:
            self.assertEqual(device.of("remote_speech_audio"), [])
            for frame in device.of("remote_speech"):
                self.assertEqual(frame["spoken_by"], "mac")
                self.assertNotIn("audio", frame)

    def press_everything(self) -> None:
        """Every request and control that asks for sound."""
        self.conn.request("read_out", text="Read this out.", session_key="session-a")
        self.conn.request("play")
        self.assertFalse(self.conn.request("play_or_replay")["handled"])
        self.assertFalse(self.conn.request("replay")["accepted"])
        self.assertFalse(self.conn.request("replay", session_key="session-a")["accepted"])
        for action in ("play", "replay"):
            self.assertTrue(self.conn.request(
                "control_session", session_key="session-a", action=action)["handled"])
        for command in ("play", "toggle", "replay"):
            self.box.control(command)

    def propose_everything(self) -> list:
        """Every kind from every source; the ids of the replies among them."""
        replies = []
        for kind in KINDS:
            for source in SOURCES:
                utterance_id = self.speak(
                    f"{kind} from {source}.", kind=kind, source=source, session_key="session-a",
                    authoritative=source in ("completion", "orchestrator"),
                )
                if kind in REPLIES:
                    replies.append(utterance_id)
        return replies


class QuietTests(RecordingCase):
    """No audio and no chime, whatever is asked, with `auto_play` off."""

    def test_nothing_is_heard_on_the_mac(self):
        self.assertTrue(self.record())
        replies = self.propose_everything()
        self.press_everything()
        self.assertSilent()
        state = self.status()
        self.assertTrue(state["quiet"])
        self.assertFalse(state["speaking"])
        # The replies wait, and `read_out`'s text behind them; status speech is over.
        self.assertEqual(self.queue()[:-1], replies)
        self.assertTrue(all(item["wait_for_play"] for item in state["queue"]))

    def test_nothing_is_heard_with_a_phone_as_sink_or_mirror(self):
        sink = self.conn.attach(FakeDevice("device-1"))
        mirror = self.conn.attach(FakeDevice("device-2"), role="mirror")
        self.record("phone:device-1")
        self.propose_everything()
        self.press_everything()
        self.assertSilent(sink, mirror)
        for device in (sink, mirror):
            texts = [frame["text"] for frame in device.of("remote_speech")]
            self.assertEqual(texts[:-1], [f"{kind} from {source}." for kind in KINDS for source in SOURCES])

    def test_a_refused_play_says_why(self):
        self.record()
        self.speak()
        self.conn.request("play")
        refused = wait_until(
            lambda: [datagram for datagram in self.box.datagrams if datagram["state"] == "play_refused"],
            message="the refusal",
        )[0]
        self.assertEqual((refused["source"], refused["text"]), ("tts", "Taking notes"))

    def test_the_mac_shows_the_waiting_reply(self):
        self.record()
        utterance_id = self.speak("The answer.")
        waiting = wait_until(
            lambda: [datagram for datagram in self.box.datagrams if datagram["state"] == "message_waiting"],
            message="the waiting reply",
        )[0]
        self.assertEqual((waiting["utterance_id"], waiting["text"]), (utterance_id, "The answer."))

    def test_a_playing_reply_stops_and_plays_again_later(self):
        first = self.speak(LONG)
        self.conn.request("play")
        self.wait_playing(first)
        chimes = len(self.box.playback("chime"))

        self.record()
        self.wait_cut_off()
        second = self.speak()
        self.assertEqual(self.queue(), [first, second])

        self.assertFalse(self.record(state="finished"))
        self.assertStays(lambda: len(self.box.playback("chunk_started")) == 1, 1.2)
        self.assertEqual(len(self.box.playback("chime")), chimes)
        self.conn.request("play")
        wait_until(lambda: len(self.box.playback("chunk_started")) == 2, message="the reply again")
        self.conn.request("skip")
        # One Play, one reply.
        self.assertEqual(self.queue(), [second])
        self.conn.request("control_session", session_key="", action="play")
        wait_until(lambda: self.box.spoken()[-1] == (SHORT, True), message="the second reply")
        self.assertEqual(self.queue(), [])

    def test_a_pause_does_not_end_it(self):
        """A paused note is still a recording: the client repeats `recording`."""
        self.record()
        self.assertTrue(self.record())
        self.speak()
        self.assertSilent()

    def test_an_unknown_state_is_refused(self):
        response = self.conn.exchange("recording", source="mac", state="napping")
        self.assertEqual(response["error"]["code"], "invalid_request")

    def test_a_held_reply_resubmitted_after_a_restart_waits(self):
        """`speak` with `wait_for_play`."""
        self.box.configure(auto_play=True)
        self.conn.request("reload_config")
        mirror = self.conn.attach(FakeDevice("device-1"), role="mirror")
        utterance_id = self.speak(wait_for_play=True)
        self.assertSilent(mirror, seconds=1.2)
        self.assertEqual(mirror.frames, [])
        self.conn.request("play")
        wait_until(lambda: self.box.spoken() == [(SHORT, True)], message="the reply")
        self.assertNotIn(utterance_id, self.queue())


class AutoPlayQuietTests(RecordingCase):
    """The same with `auto_play` on, where replies speak by themselves."""

    auto_play = True

    def test_nothing_is_heard_on_the_mac(self):
        self.record()
        self.propose_everything()
        self.press_everything()
        self.assertSilent(seconds=1.4)

    def test_nothing_is_heard_with_a_phone_as_sink_or_mirror(self):
        sink = self.conn.attach(FakeDevice("device-1"))
        mirror = self.conn.attach(FakeDevice("device-2"), role="mirror")
        self.record()
        self.propose_everything()
        self.press_everything()
        self.assertSilent(sink, mirror, seconds=1.4)

    def test_replies_from_the_recording_wait_and_the_next_one_speaks(self):
        self.record()
        during = [self.speak("During one."), self.speak("During two.")]
        self.record(state="finished")
        self.assertSilent(seconds=1.4)
        self.assertEqual(self.queue(), during)

        after = self.speak("After.")
        self.wait_phase(after, "completed")
        self.assertStays(lambda: self.box.spoken() == [("After.", True)], 1.2)
        self.assertEqual(self.queue(), during)

        self.conn.request("play_or_replay")
        wait_until(lambda: self.box.spoken()[1:] == [("During one.", True)], message="the held reply")
        self.assertEqual(self.queue(), during[1:])

    def test_a_sink_gets_the_next_reply_with_its_audio(self):
        sink = self.conn.attach(FakeDevice("device-1"))
        self.record("phone:device-1")
        held = self.speak("During.")
        self.record("phone:device-1", "finished")
        self.speak("After.")
        frames = sink.of("remote_speech")
        self.assertEqual([frame.get("audio") for frame in frames], [None, True])
        self.assertIn(held, self.queue())
        # The phone's Play for that agent brings the held one, with audio.
        self.conn.request("control_session", session_key="", action="play")
        self.assertEqual(sink.of("remote_speech")[-1]["text"], "During.")
        self.assertIs(sink.of("remote_speech")[-1]["audio"], True)

    def test_a_sink_stops_and_its_unheard_reply_waits_on_the_mac(self):
        sink = self.conn.attach(FakeDevice("device-1"))
        utterance_id = self.speak("The answer.")
        self.record()
        control = sink.of("remote_speech_control")[0]
        self.assertEqual((control["action"], control["reason"]), ("stop", "recording"))
        self.assertNotIn("session_key", control)
        self.assertEqual(self.queue(), [utterance_id])


class AwayPhoneTests(RecordingCase):
    """A phone that is out of reach keeps the quiet, but not for good."""

    auto_play = True
    PHONE = "phone:device-1"

    def test_play_ends_it_only_while_the_phone_is_away(self):
        now = time.time()
        self.record(self.PHONE, started_at=now)
        self.speak()
        self.conn.request("play")
        self.assertSilent()
        self.record(self.PHONE, "away", now)
        self.assertSilent()

        self.conn.request("play")
        wait_until(lambda: self.box.spoken() == [(SHORT, True)], message="the reply")
        event = self.conn.wait_event("recordings_dropped")
        self.assertEqual((event["sources"], event["reason"]), ([self.PHONE], "play"))
        self.assertNotIn("quiet", self.status())

    def test_it_lasts_four_hours_from_the_start(self):
        started_at = time.time() - FOUR_HOURS + 1.0
        self.record(self.PHONE, "away", started_at)
        held = self.speak()
        self.assertSilent()
        event = self.conn.wait_event("recordings_dropped")
        self.assertEqual((event["sources"], event["reason"]), ([self.PHONE], "expired"))
        self.assertGreaterEqual(time.time(), started_at + FOUR_HOURS)
        self.assertSilent()
        self.assertEqual(self.queue(), [held])
        self.wait_phase(self.speak(), "completed")

    def test_a_phone_in_reach_has_no_limit(self):
        self.record(self.PHONE, started_at=time.time() - 2 * FOUR_HOURS)
        self.speak()
        self.assertSilent()

    def test_the_phone_ends_it_when_it_is_back(self):
        self.record(self.PHONE, "away", time.time())
        self.assertFalse(self.record(self.PHONE, "finished"))
        self.wait_phase(self.speak(), "completed")


if __name__ == "__main__":
    unittest.main()
