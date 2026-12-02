#!/usr/bin/env python3
"""A small HTTP proxy for scripts/release-vm's proxy-only network (RR-576).

Answers CONNECT (HTTPS) and plain HTTP requests from the test VM and logs
every host the VM asks for, so a release check shows which downloads honour
the system proxy. Binds only to Tart's NAT gateway address. Standard library
only.
"""

import argparse
import select
import socket
import socketserver
import sys
import threading
import time
from urllib.parse import urlsplit

LOG_LOCK = threading.Lock()


def log(path, line):
    stamp = time.strftime("%Y-%m-%dT%H:%M:%S")
    with LOG_LOCK, open(path, "a") as handle:
        handle.write(f"{stamp} {line}\n")


def pipe(a, b):
    sockets = [a, b]
    while True:
        readable, _, errored = select.select(sockets, [], sockets, 300)
        if errored or not readable:
            return
        for sock in readable:
            data = sock.recv(65536)
            if not data:
                return
            (b if sock is a else a).sendall(data)


class Handler(socketserver.BaseRequestHandler):
    def handle(self):
        client = self.request
        head = b""
        while b"\r\n\r\n" not in head:
            chunk = client.recv(65536)
            if not chunk:
                return
            head += chunk
            if len(head) > 65536:
                return
        request_line = head.split(b"\r\n", 1)[0].decode("latin-1")
        try:
            method, target, version = request_line.split(" ", 2)
        except ValueError:
            return
        log_path = self.server.log_path
        try:
            if method.upper() == "CONNECT":
                host, _, port = target.rpartition(":")
                upstream = socket.create_connection((host, int(port)), timeout=30)
                log(log_path, f"CONNECT {target}")
                client.sendall(b"HTTP/1.1 200 Connection established\r\n\r\n")
                rest = head.split(b"\r\n\r\n", 1)[1]
                if rest:
                    upstream.sendall(rest)
            else:
                url = urlsplit(target)
                if not url.hostname:
                    client.sendall(b"HTTP/1.1 400 Bad Request\r\n\r\n")
                    return
                upstream = socket.create_connection((url.hostname, url.port or 80), timeout=30)
                log(log_path, f"{method} {url.scheme}://{url.netloc}")
                path = url.path or "/"
                if url.query:
                    path += "?" + url.query
                upstream.sendall(f"{method} {path} {version}".encode("latin-1") + head[len(request_line):])
            upstream.settimeout(None)
            client.settimeout(None)
            pipe(client, upstream)
            upstream.close()
        except OSError as error:
            log(log_path, f"FAILED {method} {target}: {error}")
            try:
                client.sendall(b"HTTP/1.1 502 Bad Gateway\r\n\r\n")
            except OSError:
                pass


class Server(socketserver.ThreadingTCPServer):
    daemon_threads = True
    allow_reuse_address = True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bind", required=True)
    parser.add_argument("--port", type=int, default=3128)
    parser.add_argument("--log", required=True)
    args = parser.parse_args()
    with Server((args.bind, args.port), Handler) as server:
        server.log_path = args.log
        log(args.log, f"listening on {args.bind}:{args.port}")
        server.serve_forever()


if __name__ == "__main__":
    sys.exit(main())
