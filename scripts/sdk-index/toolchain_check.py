#!/usr/bin/env python3
"""Is the SDK's swiftinterface compiler newer than the compiler the app ships?

usage: toolchain_check.py --sdk-dir <installed SDK> --build-args <BuildArgs.swift> [--out <json>]
                          [--verifier app|unavailable] [--verifier-reason <text>]

Reads `// swift-compiler-version: ... (swiftlang-X.Y.Z.a.b ...)` from the SDK's swiftinterface files (a few known
ones first, then any) and the app's pin (`ToolchainInfo.swiftVersion`) from BuildArgs.swift. Writes JSON
{status: newer|ok|unknown, sdkCompiler, appCompiler, reason, verifier, verifierReason}. `verifier` says which
compiler verify used for the samples: `app` (the frontend kit) or `unavailable` (no kit; the default, so a caller that
forgets to say fails closed). open_pr.py decides from the two: a newer SDK compiler is fine once the app's own compiler
verified it, and needs a toolchain bump when it didn't.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from typing import Optional

KNOWN_INTERFACES = (
    "usr/lib/swift/Swift.swiftmodule/arm64e-apple-ios.swiftinterface",
    "usr/lib/swift/Swift.swiftmodule/arm64-apple-ios.swiftinterface",
    "usr/lib/swift/Foundation.swiftmodule/arm64e-apple-ios.swiftinterface",
)
MAX_SCANNED = 200  # when no known interface is there, sample this many others
PIN_RE = re.compile(r'swiftVersion\s*=\s*"(swiftlang-\d+(?:\.\d+)+)"')
HEADER_RE = re.compile(r"^// swift-compiler-version:.*?\((swiftlang-\d+(?:\.\d+)+)[\s)]", re.MULTILINE)
HEADER_SCAN_BYTES = 4096


class ToolchainError(Exception):
    pass


def pinned_version(build_args_text: str) -> str:
    m = PIN_RE.search(build_args_text)
    if not m:
        raise ToolchainError("no ToolchainInfo.swiftVersion in BuildArgs.swift")
    return m.group(1)


def interface_version(text: str) -> Optional[str]:
    m = HEADER_RE.search(text)
    return m.group(1) if m else None


def version_key(version: str) -> tuple:
    return tuple(int(n) for n in re.findall(r"\d+", version))


def _candidates(sdk_dir: Path):
    for rel in KNOWN_INTERFACES:
        if (sdk_dir / rel).is_file():
            yield sdk_dir / rel
    scanned = 0
    for p in sorted((sdk_dir / "usr/lib/swift").glob("**/*.swiftinterface")) if (sdk_dir / "usr/lib/swift").is_dir() else ():
        if scanned >= MAX_SCANNED:
            return
        scanned += 1
        yield p


def sdk_version(sdk_dir: Path) -> str:
    """The newest compiler version named by the interfaces found; raises when none names one."""
    found = []
    for p in _candidates(sdk_dir):
        with p.open(errors="replace") as f:
            v = interface_version(f.read(HEADER_SCAN_BYTES))
        if v:
            found.append(v)
    if not found:
        raise ToolchainError("no swiftinterface with a swift-compiler-version header in the SDK")
    return max(found, key=version_key)


NO_KIT_REASON = "no frontend kit was given to verify"


def check(sdk_dir: Path, build_args_text: str, verifier: str = "unavailable", verifier_reason: str = "") -> dict:
    if verifier == "unavailable" and not verifier_reason:
        verifier_reason = NO_KIT_REASON
    result: dict = {"status": "unknown", "sdkCompiler": None, "appCompiler": None, "reason": "",
                    "verifier": verifier, "verifierReason": verifier_reason}
    try:
        result["appCompiler"] = pinned_version(build_args_text)
        result["sdkCompiler"] = sdk_version(sdk_dir)
    except (ToolchainError, OSError) as e:
        result["reason"] = str(e)
        return result
    result["status"] = "newer" if version_key(result["sdkCompiler"]) > version_key(result["appCompiler"]) else "ok"
    return result


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--sdk-dir", required=True, type=Path)
    ap.add_argument("--build-args", required=True, type=Path)
    ap.add_argument("--out", type=Path)
    ap.add_argument("--verifier", choices=("app", "unavailable"), default="unavailable")
    ap.add_argument("--verifier-reason", default="")
    args = ap.parse_args(argv)
    try:
        text = args.build_args.read_text()
    except OSError as e:
        text = ""
        print(f"warning: {e}", file=sys.stderr)
    out = json.dumps(check(args.sdk_dir, text, args.verifier, args.verifier_reason), sort_keys=True)
    (args.out.write_text(out + "\n") if args.out else print(out))
    return 0


if __name__ == "__main__":
    sys.exit(main())
