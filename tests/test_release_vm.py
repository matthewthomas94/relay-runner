"""scripts/release-vm and its proxy (RR-576), checked without a VM."""

import http.server
import pathlib
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts" / "release-vm"
PROXY = ROOT / "scripts" / "release-vm-proxy.py"


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


class ReleaseVMScriptTests(unittest.TestCase):
    def test_script_parses_and_prints_usage(self):
        subprocess.run(["/bin/bash", "-n", str(SCRIPT)], check=True)
        out = subprocess.run([str(SCRIPT), "--help"], check=True, capture_output=True, text=True).stdout
        for command in ("tools", "image", "reset", "start", "copy-dmg", "install-app", "fill-disk", "check"):
            self.assertIn(f"release-vm {command}", out)

    def test_unknown_macos_is_refused_before_tart_runs(self):
        with tempfile.TemporaryDirectory() as home:
            result = subprocess.run(
                [str(SCRIPT), "reset", "13.0"],
                capture_output=True, text=True,
                env={"PATH": "/usr/bin:/bin", "HOME": home, "RELAY_VM_HOME": home},
            )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("unknown macOS '13.0'", result.stderr)


class ReleaseVMProxyTests(unittest.TestCase):
    def test_forwards_plain_http_and_logs_the_host(self):
        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                body = b"relay"
                self.send_response(200)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *args):
                pass

        origin = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=origin.serve_forever, daemon=True).start()
        self.addCleanup(origin.shutdown)

        port = free_port()
        with tempfile.TemporaryDirectory() as tmp:
            log = pathlib.Path(tmp) / "proxy.log"
            proxy = subprocess.Popen(
                [sys.executable, str(PROXY), "--bind", "127.0.0.1", "--port", str(port), "--log", str(log)]
            )
            self.addCleanup(proxy.wait)
            self.addCleanup(proxy.terminate)
            deadline = time.time() + 10
            while not (log.exists() and "listening" in log.read_text()):
                self.assertLess(time.time(), deadline, "proxy didn't start")
                time.sleep(0.05)

            opener = urllib.request.build_opener(
                urllib.request.ProxyHandler({"http": f"http://127.0.0.1:{port}"})
            )
            url = f"http://127.0.0.1:{origin.server_address[1]}/check"
            with opener.open(url, timeout=10) as response:
                self.assertEqual(response.read(), b"relay")
            self.assertIn(f"GET http://127.0.0.1:{origin.server_address[1]}", log.read_text())


if __name__ == "__main__":
    unittest.main()
