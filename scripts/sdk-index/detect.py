#!/usr/bin/env python3
"""Find the Xcode release the SDK index should be rebuilt for.

usage: detect.py [--include-rc] [--version <xcode version>] [--pinned-sdk-version V] [--pinned-build B] [--pinned-url U] [--repo OWNER/NAME]

Reads https://xcodereleases.com/data.json and prints one JSON object, {xcodeVersion, xcodeBuild,
sdkVersion, ref, url}, or {} (exit 0) when there is nothing to do. `ref` names the PR branch,
sdk-index/<ref>: the Xcode version, plus -rc<N> for a release candidate. A candidate is the newest
release that
- is final (`release`, `gm`, `gmSeed`), or an RC with --include-rc; betas never count;
- has an iOS SDK newer than the pinned one (numeric compare), or the same SDK but a later release than the
  pinned build (the final of a pinned RC, or a later RC); the pinned build is the xcodeBuild in the pinned
  index file (and its xip URL, since an RC and its final can share a build), or --pinned-build/--pinned-url. A pinned final is never replaced by an RC of its version;
- has an https download URL on download.developer.apple.com ending in .xip;
- has no PR yet (any state) on the public repo for its branch.
--version forces that Xcode release and skips the pin and PR checks. Exit 1 when the feed is unusable.
"""
from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
import urllib.request
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, Optional
from urllib.parse import urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parent))
import pins  # noqa: E402

FEED_URL = "https://xcodereleases.com/data.json"
SCHEMA_CHECKED = "2026-12-14"  # when fixtures/xcodereleases-sample.json was captured
DOWNLOAD_HOST = "download.developer.apple.com"
DEFAULT_REPO = "blackpaw-studio/appwright"
USER_AGENT = "Appwright-sdk-index"
FEED_TIMEOUT_S = 30
FINAL_KINDS = ("release", "gm", "gmSeed")
KIND_RANK = {"final": 2, "rc": 1}
SKIPPED_SHOWN = 5


class DetectError(Exception):
    pass


@dataclass(frozen=True)
class Candidate:
    xcode_version: str
    xcode_build: str
    sdk_version: str
    url: str
    kind: str  # "final" | "rc"
    rc_number: int = 0

    @property
    def ref(self) -> str:
        return self.xcode_version if self.kind == "final" else f"{self.xcode_version}-rc{self.rc_number}"

    @property
    def sort_key(self) -> tuple:
        return (version_tuple(self.sdk_version), version_tuple(self.xcode_version), KIND_RANK[self.kind], self.rc_number)


VERSION_RE = re.compile(r"\d+(\.\d+)*", re.ASCII)
BUILD_RE = re.compile(r"[0-9A-Za-z]{1,16}", re.ASCII)


def version_tuple(v: str) -> tuple[int, ...]:
    """ASCII dotted digits only: int() alone would accept signs, spaces, underscores and non-ASCII digits."""
    if not isinstance(v, str) or not VERSION_RE.fullmatch(v):
        raise ValueError("not a dotted version")
    return tuple(int(p) for p in v.split("."))


def _check_url(url: str) -> str:
    parts = urlsplit(url)
    if (parts.scheme != "https" or parts.hostname != DOWNLOAD_HOST or parts.username or parts.password
            or parts.port not in (None, 443) or parts.query or parts.fragment or "?" in url or "#" in url
            or not parts.path.endswith(".xip")):
        raise ValueError(f"not an https {DOWNLOAD_HOST} .xip URL")
    return url


def parse_row(raw) -> Optional[Candidate]:
    """A Candidate for a final or RC row; None for a beta or other pre-release; ValueError if malformed."""
    try:
        version = raw["version"]
        number, build, release = version["number"], version["build"], version["release"]
        sdk = raw["sdks"]["iOS"][0]["number"]
        url = raw["links"]["download"]["url"]
        version_tuple(number)
        version_tuple(sdk)
        if not isinstance(release, dict) or not isinstance(url, str):
            raise TypeError("unexpected field types")
        if not isinstance(build, str) or not BUILD_RE.fullmatch(build):
            raise ValueError("unexpected build")
    except (KeyError, IndexError, TypeError, ValueError, AttributeError) as e:
        raise ValueError(f"malformed row ({type(e).__name__})") from None
    if any(k in release for k in FINAL_KINDS):
        kind, rc_number = "final", 0
    elif "rc" in release:
        kind, rc_number = "rc", int(release["rc"]) if isinstance(release["rc"], int) else 1
    else:
        return None
    return Candidate(number, build, sdk, _check_url(url), kind, rc_number)


def _newer_than_pin(c: Candidate, parsed: list, pinned_sdk_version: str, pinned_build: Optional[str],
                    pinned_url: Optional[str] = None) -> bool:
    """Newer SDK, or, when the pinned build is in the feed, a later release: the final of a pinned RC's
    version, or a later RC of it. Without the build (or when the feed lost it) only the SDK compares."""
    if version_tuple(c.sdk_version) > version_tuple(pinned_sdk_version):
        return True
    same_build = [p for p in parsed if p.xcode_build == pinned_build and p.sdk_version == pinned_sdk_version]
    # an RC and its final can share a build, so the index's .xip URL picks the right row; then build only
    pinned = next((p for p in same_build if pinned_url and p.url == pinned_url), same_build[0] if same_build else None)
    return pinned is not None and c.sort_key > pinned.sort_key


def detect(rows, *, pinned_sdk_version: str, include_rc: bool, has_pr: Callable[[str], bool],
           log: Callable[[str], None], force_version: Optional[str] = None,
           pinned_build: Optional[str] = None, pinned_url: Optional[str] = None) -> Optional[Candidate]:
    if not isinstance(rows, list) or not rows:
        raise DetectError(f"xcodereleases.com data.json has no rows; schema last checked {SCHEMA_CHECKED}")
    parsed, skipped = [], []
    for i, raw in enumerate(rows):
        try:
            c = parse_row(raw)
        except ValueError as e:
            label = raw.get("version", {}).get("number") if isinstance(raw, dict) and isinstance(raw.get("version"), dict) else i
            skipped.append(f"{label} ({e})")
            continue
        if c is not None:
            parsed.append(c)
    if skipped:  # old releases legitimately lack an iOS SDK or a download link, so one line, not one per row
        log(f"skipped {len(skipped)} unusable rows, first: " + "; ".join(skipped[:SKIPPED_SHOWN]))
    if not parsed:
        raise DetectError(f"xcodereleases.com data.json has no usable release rows; schema last checked {SCHEMA_CHECKED}")
    allowed = [c for c in parsed if c.kind == "final" or include_rc or force_version]
    if force_version:
        forced = sorted((c for c in allowed if c.xcode_version == force_version), key=lambda c: c.sort_key)
        if not forced:
            raise DetectError(f"no Xcode {force_version} release in the feed")
        return forced[-1]
    newer = [c for c in allowed if _newer_than_pin(c, parsed, pinned_sdk_version, pinned_build, pinned_url)]
    if not newer:
        return None
    best = max(newer, key=lambda c: c.sort_key)
    if has_pr(best.ref):
        log(f"sdk-index/{best.ref} already has a PR: nothing to do")
        return None
    return best


def to_json(c: Optional[Candidate]) -> str:
    if c is None:
        return "{}"
    return json.dumps({"xcodeVersion": c.xcode_version, "xcodeBuild": c.xcode_build, "sdkVersion": c.sdk_version,
                       "ref": c.ref, "url": c.url}, indent=1)


def fetch_feed() -> bytes:
    req = urllib.request.Request(FEED_URL, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=FEED_TIMEOUT_S) as resp:  # noqa: S310 (fixed https URL)
        return resp.read()


def gh_has_pr(repo: str) -> Callable[[str], bool]:
    def has_pr(ref: str) -> bool:
        """Any PR, open, merged or closed, from branch sdk-index/<ref>. GH_TOKEN comes from the environment."""
        out = subprocess.run(["gh", "pr", "list", "--repo", repo, "--head", f"sdk-index/{ref}", "--state", "all",
                              "--json", "number"], capture_output=True, text=True, check=False)
        if out.returncode != 0:
            raise DetectError(f"gh pr list failed ({out.stderr.strip()[:200]})")
        return bool(json.loads(out.stdout or "[]"))
    return has_pr


def default_pin(catalog: Path = pins.DEFAULT_FILE) -> pins.Pin:
    """The pin a new release is compared with: the newest iphoneos entry of the catalog."""
    return pins.newest_iphoneos(catalog)


def pinned_index_release() -> tuple[Optional[str], Optional[str]]:
    """(xcodeBuild, xip URL) recorded in the newest pinned index file, which is how a pin tells an RC from its final
    (they can share a build, so the URL matters); None for what is unreadable."""
    try:
        resource = default_pin().resource_name
        data = json.loads((Path(__file__).resolve().parent / f"{resource}.json").read_text())
        build, url = data.get("xcodeBuild"), data.get("xip", {}).get("url")
    except (OSError, ValueError, pins.PinError, AttributeError):
        return None, None
    return (build if isinstance(build, str) else None), (url if isinstance(url, str) else None)


def main(argv=None, fetch: Callable[[], bytes] = fetch_feed, has_pr: Optional[Callable[[str], bool]] = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--include-rc", action="store_true")
    ap.add_argument("--version", help="force this Xcode version (skips the pin and PR checks)")
    ap.add_argument("--pinned-sdk-version", help="default: the newest iphoneos pin in SDKCatalog.swift")
    ap.add_argument("--pinned-build", help="Xcode build of the pinned index (default: xcodeBuild in the pinned index file)")
    ap.add_argument("--pinned-url", help="xip URL of the pinned index (default: xip.url in the pinned index file)")
    ap.add_argument("--repo", default=DEFAULT_REPO)
    args = ap.parse_args(argv)
    log = lambda m: print(f"detect: {m}", file=sys.stderr)  # noqa: E731
    try:
        pinned = args.pinned_sdk_version or default_pin().sdk_version
        file_build, file_url = (None, None) if args.pinned_sdk_version else pinned_index_release()
        pinned_build = args.pinned_build or file_build
        pinned_url = args.pinned_url or (file_url if pinned_build == file_build else None)
        try:
            rows = json.loads(fetch())
        except (ValueError, OSError) as e:
            raise DetectError(f"cannot read xcodereleases.com data.json ({type(e).__name__})") from None
        found = detect(rows, pinned_sdk_version=pinned, include_rc=args.include_rc,
                       has_pr=has_pr or gh_has_pr(args.repo), log=log, force_version=args.version,
                       pinned_build=pinned_build, pinned_url=pinned_url)
    except (DetectError, pins.PinError) as e:
        print(f"error: {e}", file=sys.stderr)
        return 1
    print(to_json(found))
    return 0


if __name__ == "__main__":
    sys.exit(main())
