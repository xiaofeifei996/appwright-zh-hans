"""RangeReader over HTTP(S) with the Apple download cookie, for scanning a remote .xip.

The cookie (a `Cookie:` header value) comes from an environment variable and is sent only
to the host the reader was pointed at, never to a redirect target on another host, like the
app's CookieScope. It is never logged, put in an exception, or kept anywhere but the header.
Errors name the host and path only: a signed redirect URL can carry a token in its query.
"""
from __future__ import annotations

import http.client
import os
import re
import threading
import time
from typing import Callable, Optional
from urllib.parse import urljoin, urlsplit

import xip_format as X

DEFAULT_COOKIE_ENV = "APPLE_DOWNLOAD_COOKIE"
USER_AGENT = "Appwright-sdk-index"  # Apple's CDN 401s a request with none; no contact address by policy
MAX_REDIRECTS = 5
MAX_RETRIES = 3
RETRY_BACKOFF_S = 2.0
SOCKET_TIMEOUT_S = 60.0
MAX_DISCARD_BYTES = 64 << 10  # largest redirect body read to keep a connection
REDIRECTS = {301, 302, 303, 307, 308}
CONTENT_RANGE_RE = re.compile(r"bytes (\d+)-(\d+)/(\d+)")


class AuthError(Exception):
    """The server refused the cookie (401/403), or there is no usable cookie."""


def redirect_target(current: str, location: str) -> str:
    """The absolute URL a redirect points at. Only http(s), and never https -> http."""
    target = urljoin(current, location)
    scheme, was = urlsplit(target).scheme, urlsplit(current).scheme
    if scheme not in ("http", "https"):
        raise X.FormatError(f"redirect to an unsupported scheme {scheme!r}")
    if was == "https" and scheme != "https":
        raise X.FormatError("redirect would downgrade https to http")
    return target


class _Transient(Exception):
    """A 5xx or a connection failure: worth another attempt."""


def _where(parts) -> str:
    return f"{parts.hostname}{parts.path}"


class HTTPRangeReader:
    def __init__(self, url: str, cookie_env: str = DEFAULT_COOKIE_ENV,
                 sleep: Callable[[float], None] = time.sleep):
        parts = urlsplit(url)
        if parts.scheme not in ("http", "https") or not parts.hostname:
            raise X.FormatError(f"not an http(s) URL: {_where(parts)}")
        self._url, self._origin = url, (parts.scheme, parts.hostname)
        self._cookie_env, self._sleep = cookie_env, sleep
        self._local = threading.local()  # one keep-alive connection per (thread, origin)
        self._conns: list[http.client.HTTPConnection] = []
        self._lock = threading.Lock()
        self._total: Optional[int] = None

    # -- RangeReader --------------------------------------------------------

    @property
    def total_size(self) -> int:
        if self._total is None:
            self.read_range(0, 1)
        return self._total

    def read_range(self, start: int, length: int) -> bytes:
        if length <= 0:
            return b""
        for attempt in range(MAX_RETRIES + 1):
            try:
                return self._read_once(start, length)
            except _Transient as e:
                if attempt == MAX_RETRIES:
                    raise X.FormatError(f"{e} after {MAX_RETRIES} retries ({_where(urlsplit(self._url))})") from None
                self._sleep(RETRY_BACKOFF_S)
        raise AssertionError("unreachable")

    def close(self) -> None:
        with self._lock:
            conns, self._conns = self._conns, []
        for c in conns:
            c.close()

    # -- one attempt --------------------------------------------------------

    def _cookie(self) -> Optional[str]:
        value = os.environ.get(self._cookie_env)
        if not value:
            return None
        if any(ord(ch) < 0x20 or ord(ch) == 0x7F for ch in value):
            raise AuthError(f"{self._cookie_env} contains control characters")
        return value

    def _connection(self, parts) -> http.client.HTTPConnection:
        conns = getattr(self._local, "conns", None)
        if conns is None:
            conns = self._local.conns = {}
        key = (parts.scheme, parts.hostname, parts.port)
        conn = conns.get(key)
        if conn is None:
            cls = http.client.HTTPSConnection if parts.scheme == "https" else http.client.HTTPConnection
            conn = conns[key] = cls(parts.hostname, parts.port, timeout=SOCKET_TIMEOUT_S)
            with self._lock:
                self._conns.append(conn)
        return conn

    def _drop(self, parts) -> None:
        conns = getattr(self._local, "conns", {})
        conn = conns.pop((parts.scheme, parts.hostname, parts.port), None)
        if conn is not None:
            conn.close()

    def _read_once(self, start: int, length: int) -> bytes:
        end = start + length - 1
        cookie = self._cookie()
        url = self._url
        for _hop in range(MAX_REDIRECTS + 1):
            parts = urlsplit(url)
            headers = {"Range": f"bytes={start}-{end}", "Accept-Encoding": "identity", "User-Agent": USER_AGENT}
            if cookie and (parts.scheme, parts.hostname) == self._origin:
                headers["Cookie"] = cookie
            target = parts.path or "/"
            if parts.query:
                target += f"?{parts.query}"
            conn = self._connection(parts)
            try:
                conn.request("GET", target, headers=headers)
                resp = conn.getresponse()
                if resp.status in REDIRECTS:
                    self._skip_small_body(resp, parts)
                    loc = resp.getheader("Location")
                    if not loc:
                        raise X.FormatError(f"redirect without Location from {_where(parts)}")
                    url = redirect_target(url, loc)
                    continue
                self._check_headers(resp, parts, start, end)  # before any body byte is read
                body = resp.read(end - start + 1)
            except (OSError, http.client.HTTPException) as e:
                self._drop(parts)
                raise _Transient(f"connection failed ({type(e).__name__}) at {start}") from None
            except (X.FormatError, AuthError, _Transient):
                self._drop(parts)  # the unread body would poison the keep-alive connection
                raise
            if len(body) != end - start + 1:
                self._drop(parts)
                raise X.FormatError(f"short body at {start} from {_where(parts)}: {len(body)}/{end - start + 1}")
            return body
        raise X.FormatError(f"more than {MAX_REDIRECTS} redirects from {_where(urlsplit(self._url))}")

    def _skip_small_body(self, resp, parts) -> None:
        """Keep the connection after a redirect only if its body is small and fully read."""
        n = resp.length
        if n is not None and n <= MAX_DISCARD_BYTES:
            resp.read(n)
        else:
            self._drop(parts)

    def _check_headers(self, resp, parts, start: int, end: int) -> None:
        """Validate the status line and headers of the final response; raises before the body is read."""
        where = _where(parts)
        if resp.status in (401, 403):
            raise AuthError(f"HTTP {resp.status} from {where}: sign-in expired or not allowed")
        if resp.status >= 500:
            raise _Transient(f"HTTP {resp.status} from {where}")
        if resp.status != 206:
            raise X.FormatError(f"HTTP {resp.status} for a Range request to {where} (want 206)")
        header = resp.getheader("Content-Range") or ""
        m = CONTENT_RANGE_RE.fullmatch(header)
        if not m or (int(m.group(1)), int(m.group(2))) != (start, end):
            raise X.FormatError(f"Content-Range {header!r} does not match bytes {start}-{end} from {where}")
        total = int(m.group(3))
        if total < end + 1:
            raise X.FormatError(f"Content-Range total {total} is below the range end {end + 1} from {where}")
        if resp.getheader("Content-Length") != str(end - start + 1):
            raise X.FormatError(f"Content-Length {resp.getheader('Content-Length')!r} is not the {end - start + 1} "
                                f"bytes asked for, from {where}")
        with self._lock:
            if self._total is not None and self._total != total:
                raise X.FormatError(f"Content-Range total changed from {self._total} to {total} ({where})")
            self._total = total


def open_reader(spec: str):
    """A RangeReader for a local path or an http(s) URL."""
    if spec.startswith(("http://", "https://")):
        return HTTPRangeReader(spec)
    return X.LocalFile(spec)
