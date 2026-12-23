"""Shared harness for the lip-reading service contract suite (RR-656).

The service under test is an opaque command. Nothing here imports the
implementation; the suite starts the process in its documented test mode, sends
synthetic frames over the socket and reads back the events.
See docs/specs/lipread-service-protocol.md.
"""

from __future__ import annotations

import json
import os
import shlex
import shutil
import socket
import struct
import subprocess
import tempfile
import threading
import unittest
from pathlib import Path

from speech_contract_support import RUST_BIN_DIR, require_built, wait_until

SERVICE_CMD = shlex.split(os.environ.get("RELAY_LIPREAD_SERVICE_CMD", "")) or [str(RUST_BIN_DIR / "relay-lipread")]
# How long a case waits for something the service should do promptly.
WAIT_SECONDS = float(os.environ.get("RELAY_LIPREAD_CONTRACT_WAIT_SECONDS", "10"))

REQUEST, FRAME = 0, 1
FPS = 30
SIDE = 256
LUMA = 200
# The model's reference face, so the whole frame is what the face crop shows.
ANCHORS = (102.074, 94.272, 156.361, 93.578, 129.004, 135.903, 129.313, 157.823)
MOUTH_WIDTH, EYE_DISTANCE = 50.0, 100.0
CLOSED, OPEN = 4.0, 12.0


def message(kind: int, payload: bytes) -> bytes:
    return struct.pack("<IB", len(payload), kind) + payload


def frame_payload(micros: int, face: tuple | None, *, width: int = SIDE, height: int = SIDE,
                  luma: bytes | None = None) -> bytes:
    """One frame; ``face`` is the eleven numbers of the protocol or ``None``."""
    header = struct.pack("<QIII11f", micros, width, height, 0 if face is None else 1, *(face or [0.0] * 11))
    return header + (bytes([LUMA]) * (width * height) if luma is None else luma)


def face(opening: float) -> tuple:
    return (*ANCHORS, opening, MOUTH_WIDTH, EYE_DISTANCE)


class Service:
    """One service process in test mode, and its only client."""

    def __init__(self, test: unittest.TestCase):
        # Short on purpose: a Unix socket path holds at most 104 bytes on macOS.
        self.root = Path(tempfile.mkdtemp(prefix="rlc-", dir="/tmp"))
        test.addCleanup(shutil.rmtree, self.root, ignore_errors=True)
        test.addCleanup(self.close)
        self.home = self.root / "home"
        self.home.mkdir()
        self.socket_path = str(self.root / "lipread.sock")
        self.stderr_path = self.root / "stderr.log"
        self.stdout_path = self.root / "stdout.log"
        self.process: subprocess.Popen | None = None
        self.sock: socket.socket | None = None
        self.closed = threading.Event()
        # Every event, in the order received.
        self.events: list = []
        # The capture time of the next frame.
        self.micros = 1_000_000

    # -- Process -----------------------------------------------------------

    def command(self) -> list:
        require_built(SERVICE_CMD)
        return [*SERVICE_CMD, "serve", "--socket", self.socket_path]

    def env(self, **overrides) -> dict:
        """The whole environment of the service: nothing of the caller's leaks in."""
        return {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "HOME": str(self.home),
            "TMPDIR": str(self.home),
            "RELAY_LIPREAD_TEST_MODE": "1",
            **overrides,
        }

    def spawn(self, **env) -> None:
        with open(self.stderr_path, "ab") as stderr, open(self.stdout_path, "ab") as stdout:
            self.process = subprocess.Popen(
                self.command(), env=self.env(**env), stdin=subprocess.DEVNULL, stdout=stdout, stderr=stderr
            )

    def connect(self) -> None:
        def attempt():
            if self.process.poll() is not None:
                raise AssertionError(f"service exited with {self.process.returncode}: {self.stderr()[-2000:]}")
            connection = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            try:
                connection.connect(self.socket_path)
            except OSError:
                connection.close()
                return None
            return connection

        self.sock = wait_until(attempt, WAIT_SECONDS, "the service socket")
        threading.Thread(target=self._read, daemon=True).start()

    def start(self, **env) -> "Service":
        """Start the service, connect and wait until the model is loaded."""
        self.spawn(**env)
        self.connect()
        self.wait("ready")
        return self

    def wait_exit(self) -> int:
        return self.process.wait(timeout=WAIT_SECONDS)

    def stderr(self) -> str:
        return self.stderr_path.read_text(errors="replace")

    def close(self) -> None:
        if self.sock is not None:
            try:
                self.sock.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            self.sock.close()
        if self.process is not None:
            if self.process.poll() is None:
                self.process.kill()
            self.process.wait()

    # -- Sending -----------------------------------------------------------

    def send(self, data: bytes) -> None:
        self.sock.sendall(data)

    def request(self, op: str, **fields) -> None:
        self.send(message(REQUEST, json.dumps({"op": op, **fields}).encode()))

    def frame(self, opening: float | None, **fields) -> None:
        """Send the next frame of a 30 fps camera; ``None`` is a frame without a face."""
        self.send(message(FRAME, frame_payload(self.micros, None if opening is None else face(opening), **fields)))
        self.micros += round(1_000_000 / FPS)

    def still(self, seconds: float) -> None:
        for _ in range(round(seconds * FPS)):
            self.frame(CLOSED)

    def talk(self, seconds: float) -> None:
        for i in range(round(seconds * FPS)):
            self.frame(OPEN if i % 4 < 2 else CLOSED)

    def away(self, seconds: float) -> None:
        for _ in range(round(seconds * FPS)):
            self.frame(None)

    def phrase(self, seconds: float = 1.0) -> None:
        """A whole phrase, from a still mouth to the pause that ends it."""
        self.still(0.6)
        self.talk(seconds)
        self.still(1.3)

    # -- Events ------------------------------------------------------------

    def _read(self) -> None:
        try:
            with self.sock.makefile("rb") as reader:
                for line in reader:
                    self.events.append(json.loads(line))
        except (OSError, ValueError):
            pass
        finally:
            self.closed.set()

    def named(self, *names: str, **fields) -> list:
        return [
            event for event in list(self.events)
            if event["event"] in names and all(event.get(key) == value for key, value in fields.items())
        ]

    def wait(self, name: str, **fields) -> dict:
        """The first event with this name and these fields, waiting for it if needed."""
        return wait_until(lambda: self.named(name, **fields), WAIT_SECONDS, f"{name} event {fields}")[0]

    def story(self) -> list:
        """The names and phrases of the events about phrases, in order."""
        return [(e["event"], e["id"]) for e in self.named("pending", "final", "boundary", "reset")]
