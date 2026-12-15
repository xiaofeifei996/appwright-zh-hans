"""Tests for HTTPRangeReader against the local range server and small scripted fault servers.

Run: python3 -I -m unittest discover -s scripts/sdk-index
"""
import os
import sys
import tempfile
import threading
import unittest
from unittest import mock
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_sdk_index as B  # noqa: E402
import http_range as H  # noqa: E402
import range_server as RS  # noqa: E402
import xip_format as X  # noqa: E402
import xip_synth as S  # noqa: E402

COOKIE = "myacg=SECRET-COOKIE-VALUE; other=1"
ENV = "TEST_APPLE_COOKIE"
URL = "https://example.test/Xcode_99.0.xip"


class Served:
    """A ThreadingHTTPServer on 127.0.0.1:<free port> running in a thread."""

    def __init__(self, handler_cls):
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), handler_cls)
        self.server.daemon_threads = True
        self.server.handle_error = lambda *_a: None  # the client hangs up on purpose in some tests
        self.port = self.server.server_address[1]
        self._thread = threading.Thread(target=self.server.serve_forever, kwargs={"poll_interval": 0.01},
                                        daemon=True)  # fast shutdown: the default polls every 0.5 s
        self._thread.start()

    def stop(self) -> None:
        self.server.shutdown()
        self.server.server_close()
        self._thread.join()


def scripted(respond):
    """Handler class whose every GET is answered by respond(handler)."""

    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *args):
            pass

        def do_GET(self):
            respond(self)

    return Handler


def send_range(h, data: bytes, status: int = 206, body: bytes = None) -> None:
    """Answer a Range request from `data` (body overrides what is sent after the headers)."""
    lo, hi = (int(x) for x in h.headers["Range"].removeprefix("bytes=").split("-"))
    hi = min(hi, len(data) - 1)
    payload = data[lo:hi + 1] if body is None else body
    h.send_response(status)
    h.send_header("Content-Range", f"bytes {lo}-{hi}/{len(data)}")
    h.send_header("Content-Length", str(hi - lo + 1))
    h.end_headers()
    h.wfile.write(payload)
    h.wfile.flush()


class CookieEnvMixin:
    def setUp(self):
        os.environ[ENV] = COOKIE
        self.addCleanup(os.environ.pop, ENV, None)


class AgainstRangeServer(CookieEnvMixin, unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.xip = S.sample_xip()
        cls.tmp = tempfile.TemporaryDirectory()
        path = Path(cls.tmp.name) / "x.xip"
        path.write_bytes(cls.xip.data)
        cls.fd = os.open(path, os.O_RDONLY)
        cls.stats = {"requests": 0, "bytes_served": 0, "statuses": {}, "with_cookie": 0, "ranges": []}
        cls.served = Served(RS.make_handler(cls.fd, len(cls.xip.data), cls.stats, threading.Lock()))
        cls.url = f"http://127.0.0.1:{cls.served.port}/x.xip"

    @classmethod
    def tearDownClass(cls):
        cls.served.stop()
        os.close(cls.fd)
        cls.tmp.cleanup()

    def reader(self):
        r = H.HTTPRangeReader(self.url, cookie_env=ENV, sleep=lambda _s: None)
        self.addCleanup(r.close)
        return r

    def test_reads_match_the_file_at_start_chunk_boundary_and_end(self):
        data, r = self.xip.data, self.reader()
        boundary = self.xip.chunks[1][0]
        self.assertEqual(r.read_range(0, 28), data[:28])
        self.assertEqual(r.read_range(boundary - 5, 20), data[boundary - 5:boundary + 15])
        self.assertEqual(r.read_range(len(data) - 10, 10), data[-10:])
        self.assertEqual(r.total_size, len(data))

    def test_total_size_is_known_before_any_explicit_read(self):
        self.assertEqual(self.reader().total_size, len(self.xip.data))

    def test_cookie_is_sent_and_never_leaks_into_errors(self):
        stats = {"requests": 0, "bytes_served": 0, "statuses": {}, "with_cookie": 0, "ranges": []}
        served = Served(RS.make_handler(self.fd, len(self.xip.data), stats, threading.Lock()))
        self.addCleanup(served.stop)
        r = H.HTTPRangeReader(f"http://127.0.0.1:{served.port}/x.xip", cookie_env=ENV, sleep=lambda _s: None)
        self.addCleanup(r.close)
        r.read_range(0, 10)
        with self.assertNoLogs(level="DEBUG"):
            with self.assertRaises(X.FormatError) as cm:
                r.read_range(len(self.xip.data) - 3, 10)  # past the end: server clamps -> mismatch
        self.assertNotIn("SECRET", str(cm.exception))
        # The server counts a request after answering it; the second request on the keep-alive connection
        # starts only after the first was counted.
        self.assertGreaterEqual(stats["with_cookie"], 1)

    def test_build_index_over_http_equals_build_index_over_a_local_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            slice_dir = Path(tmp) / "slice"
            S.write_sample_slice(slice_dir, B.add_arm64_to_tbd_targets)
            local = B.build_index(X.BytesReader(self.xip.data), URL, slice_dir)
            remote = B.build_index(self.reader(), URL, slice_dir, workers=4)
        self.assertEqual(B.canonical_bytes(remote), B.canonical_bytes(local))

    def test_open_reader_picks_http_or_local(self):
        r = H.open_reader(self.url)
        self.addCleanup(r.close)
        self.assertIsInstance(r, H.HTTPRangeReader)
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / "a.xip"
            p.write_bytes(b"abc")
            local = H.open_reader(str(p))
            self.addCleanup(local.close)
            self.assertIsInstance(local, X.LocalFile)


class Redirects(CookieEnvMixin, unittest.TestCase):
    def test_a_redirect_to_another_host_carries_no_cookie(self):
        seen = []  # (Host header name, had cookie)
        data = S.blob("redirect", 64)
        port = []

        def respond(h):
            seen.append((h.headers["Host"].split(":")[0], "Cookie" in h.headers))
            if h.path == "/a":
                h.send_response(302)
                h.send_header("Location", f"http://localhost:{port[0]}/b")
                h.send_header("Content-Length", "0")
                h.end_headers()
            else:
                send_range(h, data)

        served = Served(scripted(respond))
        self.addCleanup(served.stop)
        port.append(served.port)
        r = H.HTTPRangeReader(f"http://127.0.0.1:{served.port}/a", cookie_env=ENV, sleep=lambda _s: None)
        self.addCleanup(r.close)
        self.assertEqual(r.read_range(4, 8), data[4:12])
        self.assertEqual(seen, [("127.0.0.1", True), ("localhost", False)])

    def test_a_redirect_never_downgrades_https_to_http(self):
        with self.assertRaisesRegex(X.FormatError, "downgrade"):
            H.redirect_target("https://download.example.test/a", "http://download.example.test/b")

    def test_a_redirect_may_not_leave_http_and_https(self):
        with self.assertRaisesRegex(X.FormatError, "scheme"):
            H.redirect_target("https://download.example.test/a", "ftp://download.example.test/b")

    def test_a_relative_or_https_redirect_is_followed(self):
        self.assertEqual(H.redirect_target("https://h.example.test/a/b", "/c"), "https://h.example.test/c")
        self.assertEqual(H.redirect_target("https://h.example.test/a", "https://cdn.example.test/z"),
                         "https://cdn.example.test/z")

    def test_a_redirect_loop_gives_up(self):
        def respond(h):
            h.send_response(302)
            h.send_header("Location", h.path)
            h.send_header("Content-Length", "0")
            h.end_headers()

        served = Served(scripted(respond))
        self.addCleanup(served.stop)
        r = H.HTTPRangeReader(f"http://127.0.0.1:{served.port}/a", cookie_env=ENV, sleep=lambda _s: None)
        self.addCleanup(r.close)
        with self.assertRaisesRegex(X.FormatError, "redirect"):
            r.read_range(0, 4)


class Headers(CookieEnvMixin, unittest.TestCase):
    def test_requests_carry_a_user_agent_with_no_contact_address(self):
        # Apple's CDN answers 401 to a request with no User-Agent, even with a valid cookie.
        seen = []

        def respond(h):
            seen.append(h.headers.get("User-Agent"))
            send_range(h, S.blob("ua", 32))

        served = Served(scripted(respond))
        self.addCleanup(served.stop)
        r = H.HTTPRangeReader(f"http://127.0.0.1:{served.port}/x", cookie_env=ENV, sleep=lambda _s: None)
        self.addCleanup(r.close)
        r.read_range(0, 8)
        self.assertEqual(seen, [H.USER_AGENT])
        self.assertNotIn("@", H.USER_AGENT)


class Faults(CookieEnvMixin, unittest.TestCase):
    DATA = S.blob("faults", 200)

    def reader_for(self, respond):
        served = Served(scripted(respond))
        self.addCleanup(served.stop)
        self.sleeps = []
        r = H.HTTPRangeReader(f"http://127.0.0.1:{served.port}/x", cookie_env=ENV, sleep=self.sleeps.append)
        self.addCleanup(r.close)
        return r

    def test_a_500_is_retried_once_then_succeeds(self):
        calls = []

        def respond(h):
            calls.append(1)
            if len(calls) == 1:
                h.send_response(500)
                h.send_header("Content-Length", "0")
                h.end_headers()
            else:
                send_range(h, self.DATA)

        r = self.reader_for(respond)
        self.assertEqual(r.read_range(10, 20), self.DATA[10:30])
        self.assertEqual((len(calls), len(self.sleeps)), (2, 1))

    def test_persistent_5xx_gives_up_after_three_retries(self):
        calls = []

        def respond(h):
            calls.append(1)
            h.send_response(503)
            h.send_header("Content-Length", "0")
            h.end_headers()

        r = self.reader_for(respond)
        with self.assertRaisesRegex(X.FormatError, "503"):
            r.read_range(0, 4)
        self.assertEqual((len(calls), len(self.sleeps)), (4, 3))

    def test_a_dropped_connection_is_retried(self):
        calls = []

        def respond(h):
            calls.append(1)
            if len(calls) == 1:
                h.close_connection = True
                h.connection.close()  # no response at all
            else:
                send_range(h, self.DATA)

        r = self.reader_for(respond)
        self.assertEqual(r.read_range(0, 8), self.DATA[:8])
        self.assertEqual(len(self.sleeps), 1)

    def test_401_and_403_raise_auth_error_without_retrying(self):
        for status in (401, 403):
            calls = []

            def respond(h, status=status):
                calls.append(1)
                h.send_response(status)
                h.send_header("Content-Length", "0")
                h.end_headers()

            r = self.reader_for(respond)
            with self.assertRaises(H.AuthError) as cm:
                r.read_range(0, 4)
            self.assertNotIn("SECRET", str(cm.exception))
            self.assertEqual((len(calls), len(self.sleeps)), (1, 0))

    def test_a_non_206_is_rejected_from_its_headers_without_reading_a_huge_body(self):
        # A 200 for a Range request announces the whole 2 GB file; reading it before checking would buffer it.
        # The server never sends the body, so a client that reads it blocks until the socket timeout.
        release = threading.Event()
        self.addCleanup(release.set)
        for status in (200, 404):
            def respond(h, status=status):
                h.send_response(status)
                h.send_header("Content-Length", str(10 ** 10))
                h.end_headers()
                h.wfile.write(b"x" * 1024)
                h.wfile.flush()
                release.wait(10)

            with mock.patch.object(H, "SOCKET_TIMEOUT_S", 0.5):
                with self.assertRaisesRegex(X.FormatError, f"HTTP {status}"):
                    self.reader_for(respond).read_range(0, 4)
            self.assertEqual(self.sleeps, [], "a rejected response is not retried")

    def test_a_206_announcing_more_than_the_range_is_rejected_before_reading(self):
        release = threading.Event()
        self.addCleanup(release.set)

        def respond(h):
            h.send_response(206)
            h.send_header("Content-Range", f"bytes 0-3/{len(self.DATA)}")
            h.send_header("Content-Length", str(10 ** 10))
            h.end_headers()
            h.wfile.write(self.DATA[:4])
            h.wfile.flush()
            release.wait(10)

        with mock.patch.object(H, "SOCKET_TIMEOUT_S", 0.5):
            with self.assertRaisesRegex(X.FormatError, "Content-Length"):
                self.reader_for(respond).read_range(0, 4)

    def test_a_206_without_a_content_length_is_rejected(self):
        def respond(h):
            h.send_response(206)
            h.send_header("Content-Range", f"bytes 0-3/{len(self.DATA)}")
            h.send_header("Connection", "close")
            h.end_headers()
            h.wfile.write(self.DATA[:4])
            h.close_connection = True

        with self.assertRaisesRegex(X.FormatError, "Content-Length"):
            self.reader_for(respond).read_range(0, 4)

    def test_a_total_smaller_than_the_range_end_is_rejected(self):
        def respond(h):
            h.send_response(206)
            h.send_header("Content-Range", "bytes 10-19/15")  # the file would end inside the range
            h.send_header("Content-Length", "10")
            h.end_headers()
            h.wfile.write(self.DATA[10:20])

        with self.assertRaisesRegex(X.FormatError, "total"):
            self.reader_for(respond).read_range(10, 10)

    def test_a_total_that_changes_between_responses_is_rejected(self):
        totals = iter([len(self.DATA), len(self.DATA) + 50])

        def respond(h):
            lo, hi = (int(x) for x in h.headers["Range"].removeprefix("bytes=").split("-"))
            h.send_response(206)
            h.send_header("Content-Range", f"bytes {lo}-{hi}/{next(totals)}")
            h.send_header("Content-Length", str(hi - lo + 1))
            h.end_headers()
            h.wfile.write(self.DATA[lo:hi + 1])

        r = self.reader_for(respond)
        self.assertEqual(r.read_range(0, 4), self.DATA[:4])
        with self.assertRaisesRegex(X.FormatError, "total"):
            r.read_range(4, 4)

    def test_a_200_for_a_range_request_raises(self):
        def respond(h):
            h.send_response(200)
            h.send_header("Content-Length", str(len(self.DATA)))
            h.end_headers()
            h.wfile.write(self.DATA)

        with self.assertRaisesRegex(X.FormatError, "200"):
            self.reader_for(respond).read_range(0, 4)

    def test_a_mismatched_content_range_raises(self):
        def respond(h):
            h.send_response(206)
            h.send_header("Content-Range", f"bytes 5-8/{len(self.DATA)}")
            h.send_header("Content-Length", "4")
            h.end_headers()
            h.wfile.write(self.DATA[5:9])

        with self.assertRaisesRegex(X.FormatError, "Content-Range"):
            self.reader_for(respond).read_range(0, 4)

    def test_a_truncated_body_raises(self):
        def respond(h):
            lo, hi = 0, 19
            h.send_response(206)
            h.send_header("Content-Range", f"bytes {lo}-{hi}/{len(self.DATA)}")
            h.send_header("Content-Length", "20")
            h.end_headers()
            h.wfile.write(self.DATA[:5])
            h.wfile.flush()
            h.close_connection = True
            h.connection.close()

        with self.assertRaisesRegex(X.FormatError, "short"):
            self.reader_for(respond).read_range(0, 20)

    def test_a_cookie_with_control_characters_is_rejected_without_echoing_it(self):
        os.environ[ENV] = "a=b\r\nX-Evil: SECRET"
        r = H.HTTPRangeReader(URL, cookie_env=ENV, sleep=lambda _s: None)
        with self.assertRaises(H.AuthError) as cm:
            r.read_range(0, 4)
        self.assertNotIn("SECRET", str(cm.exception))


if __name__ == "__main__":
    unittest.main()
