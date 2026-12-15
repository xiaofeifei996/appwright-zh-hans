"""Which archive files make up the Swift Testing component, selected by glob.

The Testing files live in iPhoneOS.platform/Developer, a sibling of the SDKs dir, so they are
outside the SDK index's prefix. Paths below are relative to that Developer root. The sets come
from the spike that priced them (scripts/spike/testing-xip-cost.py on spike/guest-tests).
"""
from __future__ import annotations

import posixpath
import re
from typing import Iterable

import xip_format as X

TESTING_GLOBS: tuple[str, ...] = (
    "Library/Frameworks/Testing.framework/Testing",
    "Library/Frameworks/Testing.framework/Info.plist",
    "Library/Frameworks/Testing.framework/Modules/Testing.swiftmodule/arm64-apple-ios.*",
    "Library/Frameworks/Testing.framework/Modules/Testing.swiftcrossimport/**",
    # Testing.swiftcrossimport names an overlay per framework (Foundation, UIKit, CoreGraphics, CoreImage,
    # CoreTransferable); a test that imports UIKit fails with "no such module '_Testing_UIKit'" without it.
    "Library/Frameworks/_Testing_*.framework/**",
    "usr/lib/lib_TestingInterop.dylib",
)


def _glob_regex(pattern: str) -> re.Pattern:
    """`*` stays inside one path component, `**` crosses components."""
    parts = re.split(r"(\*\*|\*)", pattern)
    return re.compile("".join(".*" if p == "**" else "[^/]*" if p == "*" else re.escape(p) for p in parts))


def glob_match(pattern: str, path: str) -> bool:
    return _glob_regex(pattern).fullmatch(path) is not None


def developer_root(sdk_prefix: str) -> str:
    """…/iPhoneOS.platform/Developer for …/Developer/SDKs/iPhoneOS.sdk."""
    return posixpath.dirname(posixpath.dirname(sdk_prefix))


def select(entries: dict, root: str, patterns: Iterable[str] = TESTING_GLOBS) -> list[str]:
    """Root-relative paths of the regular files, and symlinks that resolve to one, the globs match."""
    regs, found = [_glob_regex(p) for p in patterns], []
    for name, e in entries.items():
        if not name.startswith(root + "/") or e.kind not in (X.S_IFREG, X.S_IFLNK):
            continue
        rel = name[len(root) + 1:]
        if not any(r.fullmatch(rel) for r in regs):
            continue
        real = X.resolve_path(name, entries) if e.kind == X.S_IFLNK else name
        if real in entries and entries[real].kind == X.S_IFREG:
            found.append(rel)
    return sorted(found)


def parent_dirs(rels: Iterable[str]) -> list[str]:
    """Every directory above the given files, root-relative, sorted."""
    dirs = set()
    for rel in rels:
        d = posixpath.dirname(rel)
        while d:
            dirs.add(d)
            d = posixpath.dirname(d)
    return sorted(dirs)
