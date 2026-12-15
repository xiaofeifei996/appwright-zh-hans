#!/usr/bin/env python3
"""Serve one file over HTTP with Range support, counting requests and bytes (for sdk-e2e.sh).

usage: range_server.py --file <path> --stats <out.json> [--port 0]

Prints "READY <port>" once listening. On SIGTERM or SIGINT it writes
{requests, bytes_served, statuses, with_cookie, ranges} to --stats and exits. The file is
read with pread, never loaded whole. Cookie values are never printed or stored; only whether
a request carried one is counted. Adapted from the xip spike's make_handler.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import signal
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PIECE = 1 << 20
RANGE_RE = re.compile(r"bytes=(\d+)-(\d+)")


def make_handler(fd: int, size: int, stats: dict, lock: threading.Lock):
    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *args):
            pass

        def _count(self, status: int, served: int, rng) -> None:
            with lock:
                stats["requests"] += 1
                stats["bytes_served"] += served
                stats["statuses"][str(status)] = stats["statuses"].get(str(status), 0) + 1
                stats["with_cookie"] += 1 if self.headers.get("Cookie") else 0
                if rng:
                    stats["ranges"].append(list(rng))

        def do_GET(self):
            m = RANGE_RE.fullmatch(self.headers.get("Range", ""))
            if not m:
                self.send_response(416)
                self.send_header("Content-Length", "0")
                self.end_headers()
                self._count(416, 0, None)
                return
            lo, hi = int(m.group(1)), min(int(m.group(2)), size - 1)
            self.send_response(206)
            self.send_header("Content-Range", f"bytes {lo}-{hi}/{size}")
            self.send_header("Content-Length", str(hi - lo + 1))
            self.send_header("Content-Type", "application/octet-stream")
            self.end_headers()
            pos, sent = lo, 0
            try:
                while pos <= hi:
                    data = os.pread(fd, min(PIECE, hi + 1 - pos), pos)
                    self.wfile.write(data)
                    pos += len(data)
                    sent += len(data)
            finally:
                self._count(206, sent, (lo, hi + 1))

    return Handler


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--file", required=True)
    ap.add_argument("--stats", required=True)
    ap.add_argument("--port", type=int, default=0)
    args = ap.parse_args()
    fd = os.open(args.file, os.O_RDONLY)
    stats = {"requests": 0, "bytes_served": 0, "statuses": {}, "with_cookie": 0, "ranges": []}
    lock = threading.Lock()
    server = ThreadingHTTPServer(("127.0.0.1", args.port), make_handler(fd, os.fstat(fd).st_size, stats, lock))
    server.daemon_threads = True

    def stop(*_):
        with lock:
            with open(args.stats, "w") as f:
                json.dump(stats, f)
        os._exit(0)

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    print(f"READY {server.server_address[1]}", flush=True)
    server.serve_forever()
    return 0


if __name__ == "__main__":
    sys.exit(main())
