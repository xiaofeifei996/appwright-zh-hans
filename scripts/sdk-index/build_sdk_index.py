#!/usr/bin/env python3
"""Build the SDK index (format 1) for one Xcode .xip: where each slice file sits in the archive.

usage: build_sdk_index.py --xip <local .xip or https URL> --url <download url> --out <json>
           [--component sdk|testing] (--slice-dir <dir> | --from-index <previous index json>) [--prev-paths <txt> [--paths-out <txt>] --report <json>] [--workers 8]

The slice dir defines the entry set: every file, dir and symlink under it (lstat, so
the slice's own symlinks stay symlinks). Each file is found in the archive by walking
its path from the SDK root through the archive's symlinks (and hardlinks to the entry
that carries the data), hashed after the arm64 .tbd transform, and checked against the
slice copy byte for byte. The output is canonical JSON (sorted keys, no whitespace); its
sha256 is printed and is what the app pins. See docs/sdk-index-format.md.

--from-index takes the entry set from a previous index instead (the next Xcode release has no
slice yet). There is no reference copy then, so a file the new archive lacks is left out and a
file whose hash differs is kept; both are listed (paths only) in --report. The SDK entry set also gains additions: files and symlinks
the new archive has under the SDK root that the previous release's paths listing (--prev-paths) lacks, when
their parent directory already holds an indexed file (a file in a brand-new directory is not added). They are listed in --report as "added".

--component testing builds the second index, for Swift Testing: the files under
iPhoneOS.platform/Developer that components.TESTING_GLOBS select. Its sdkPrefix is that
Developer root, it needs neither a slice nor a previous index, and the output is named
iphoneos-<ver>-testing.json (the app tells the two files apart by their pins).
"""
from __future__ import annotations

import argparse
import concurrent.futures as cf
import hashlib
import importlib.util
import json
import os
import plistlib
import posixpath
import re
import sys
import unicodedata
from collections import deque
from dataclasses import dataclass, replace
from pathlib import Path
from typing import Callable, Iterator, Optional

sys.path.insert(0, str(Path(__file__).resolve().parent))
import components as C  # noqa: E402
import http_range as H  # noqa: E402
import xip_format as X  # noqa: E402


def _load_slice_module():
    path = Path(__file__).resolve().parents[1] / "make-sdk-slice.py"
    spec = importlib.util.spec_from_file_location("make_sdk_slice", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


add_arm64_to_tbd_targets = _load_slice_module().add_arm64_to_tbd_targets

FORMAT = 1
TBD_TRANSFORM = "tbd-arm64"
DEFAULT_EXCLUDE = (".slice-files.txt",)
SDK_DIR_RE = re.compile(r"iPhoneOS(\d+(?:\.\d+)*)\.sdk")
SDKS_SUBPATH = "Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs"
KEEP_MARKER = "/iPhoneOS.platform/"
DIR_MODE = 0o755
XZ_CHECKS = {0: "none", 1: "crc32", 4: "crc64", 10: "sha256"}


class IndexError_(Exception):
    pass


# --------------------------------------------------------------------------
# archive scan


def iter_decoded(reader: X.RangeReader, table: X.ChunkTable, ids: list[int],
                 workers: int) -> Iterator[tuple[int, bytes]]:
    """Decode chunks on a thread pool (lzma releases the GIL), yielding (uoff, data) in order."""
    ids_iter, pending = iter(ids), deque()
    with cf.ThreadPoolExecutor(max(1, workers)) as ex:
        def submit() -> None:
            i = next(ids_iter, None)
            if i is not None:
                pending.append((i, ex.submit(X.decode_chunk, reader, table.chunks[i])))
        for _ in range(max(1, workers) * 2):
            submit()
        while pending:
            i, fut = pending.popleft()
            data = fut.result()
            submit()
            yield table.chunks[i].uoff, data


def scan_archive(reader, table, workers, log) -> tuple[dict[str, X.Entry], dict[tuple, X.Entry]]:
    """Every entry under iPhoneOS.platform plus every symlink, and each inode's first hardlink."""
    kept: dict[str, X.Entry] = {}
    carriers: dict[tuple, X.Entry] = {}
    n = 0
    for e in X.iter_entries(iter_decoded(reader, table, list(range(len(table.chunks))), workers)):
        n += 1
        if e.name == X.TRAILER:
            break
        if KEEP_MARKER in f"/{e.name}/" or e.kind == X.S_IFLNK or e.name.endswith("Contents/version.plist"):
            kept[e.name] = e
        if e.nlink > 1 and e.kind == X.S_IFREG:
            carriers.setdefault(e.link_key, e)  # Apple's cpio keeps the data on the first link only
        if n % 100_000 == 0:
            log(f"  scanned {n} entries")
    log(f"  scanned {n} entries; kept {len(kept)}")
    return kept, carriers


def pick_sdk_root(entries: dict[str, X.Entry]) -> tuple[str, str]:
    """(real SDK dir, version) from the newest iPhoneOS<version>.sdk name, resolved through symlinks
    (Xcode ships the real dir as iPhoneOS.sdk with the versioned name as a symlink to it)."""
    best, best_ver = None, ()
    for name in entries:
        parent, base = posixpath.split(name)
        m = SDK_DIR_RE.fullmatch(base)
        if not m or not parent.endswith(SDKS_SUBPATH):
            continue
        real = X.resolve_path(name, entries)
        ver = tuple(int(x) for x in m.group(1).split("."))
        if real in entries and entries[real].kind == X.S_IFDIR and ver > best_ver:
            best, best_ver = real, ver
    if best is None:
        raise IndexError_("no iPhoneOS<version>.sdk directory in the archive")
    return best, ".".join(str(v) for v in best_ver)


class ChunkCache:
    """Decoded chunks for a forward walk over increasing stream offsets."""

    def __init__(self, reader, table: X.ChunkTable):
        self.reader, self.table, self._cache = reader, table, {}

    def bytes(self, start: int, end: int) -> bytes:
        if end <= start:
            return b""
        first, last = self.table.chunk_at(start), self.table.chunk_at(end - 1)
        for i in [k for k in self._cache if k < first]:
            del self._cache[i]
        parts = []
        for i in range(first, last + 1):
            if i not in self._cache:
                self._cache[i] = X.decode_chunk(self.reader, self.table.chunks[i])
            c = self.table.chunks[i]
            parts.append(self._cache[i][max(start - c.uoff, 0):min(end - c.uoff, c.usize)])
        return b"".join(parts)


# --------------------------------------------------------------------------
# slice walk


def check_rel_path(rel: str) -> None:
    if (rel.startswith("/") or not rel or any(p in ("", ".", "..") for p in rel.split("/"))
            or unicodedata.normalize("NFC", rel) != rel):
        raise IndexError_(f"bad slice path {rel!r}")


def walk_slice(root: Path, exclude: tuple[str, ...]) -> list[tuple[str, str, Optional[str]]]:
    """(rel path, kind, symlink target) for everything under root, lstat-based."""
    out = []
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
        rel_dir = os.path.relpath(dirpath, root)
        rel_dir = "" if rel_dir == "." else rel_dir
        for name in sorted(dirnames + filenames):
            rel = f"{rel_dir}/{name}" if rel_dir else name
            if rel in exclude:
                continue
            p = root / rel
            if p.is_symlink():
                target = os.readlink(p)
                resolved = posixpath.normpath(posixpath.join(posixpath.dirname(rel), target))
                if target.startswith("/") or resolved == ".." or resolved.startswith("../"):
                    raise IndexError_(f"slice symlink {rel} escapes the root")
                out.append((rel, "symlink", target))
            elif p.is_dir():
                out.append((rel, "dir", None))
            elif p.is_file():
                out.append((rel, "file", None))
            else:
                raise IndexError_(f"unsupported slice entry {rel}")
        dirnames[:] = [d for d in dirnames if not (Path(dirpath) / d).is_symlink()]
    for rel, _, _ in out:
        check_rel_path(rel)
    return out


# --------------------------------------------------------------------------
# build


def transform_bytes(rel: str, data: bytes) -> tuple[bytes, Optional[str]]:
    if not rel.endswith(".tbd"):
        return data, None
    text = data.decode("utf-8")
    fixed = add_arm64_to_tbd_targets(text)
    return (fixed.encode("utf-8"), TBD_TRANSFORM) if fixed != text else (data, None)


def source_entry(rel: str, prefix: str, entries, carriers) -> X.Entry:
    real = X.resolve_path(f"{prefix}/{rel}", entries)
    e = entries.get(real) if real else None
    if e is None or e.kind != X.S_IFREG:
        raise IndexError_(f"slice file not in the archive as a regular file: {rel}")
    if e.nlink > 1 and e.link_key in carriers:
        e = carriers[e.link_key]  # later links hold a "NULLcanary" placeholder, not the data
    return e


def xz_stream_info(raw: bytes) -> str:
    """'<check>/<filter ids>' from an xz stream and first block header."""
    if raw[:6] != b"\xfd7zXZ\x00":
        return "not-xz"
    check = XZ_CHECKS.get(raw[7] & 0x0F, f"check{raw[7] & 0x0F}")
    flags, pos, ids = raw[13], 14, []

    def varint() -> int:
        nonlocal pos
        v, shift = 0, 0
        while True:
            b = raw[pos]
            pos += 1
            v |= (b & 0x7F) << shift
            shift += 7
            if not b & 0x80:
                return v
    if flags & 0x40:
        varint()
    if flags & 0x80:
        varint()
    for _ in range((flags & 3) + 1):
        ids.append(hex(varint()))
        pos += varint()
    return f"{check}/{'+'.join(ids)}"


@dataclass(frozen=True)
class Scan:
    """One pass over an archive: everything every component build needs."""
    table: X.ChunkTable
    content: X.XarContent
    entries: dict
    carriers: dict
    prefix: str  # the SDK root
    version: str
    build: str


@dataclass(frozen=True)
class Report:
    """Paths only, never content. Index mode fills these instead of raising."""
    missing: tuple[str, ...] = ()  # planned files the archive no longer has
    changed: tuple[str, ...] = ()  # files whose sha256 differs from the reference
    added: tuple[str, ...] = ()  # new files/symlinks the entry set gained (SDK, --from-index only)
    added_bytes: int = 0  # installed bytes of the added files


@dataclass(frozen=True)
class Expected:
    """What each planned file should hash to. Strict (slice) mode raises on a mismatch or a missing
    file; otherwise (previous index) both are reported."""
    digest_of: Callable[[str], Optional[str]]  # None: no reference for this file
    strict: bool

    @staticmethod
    def unchecked() -> "Expected":
        """No reference at all: the archive is the source of truth (the glob-selected Testing component)."""
        return Expected(lambda _rel: None, False)

    @staticmethod
    def from_slice(slice_dir: Path) -> "Expected":
        return Expected(lambda rel: hashlib.sha256((slice_dir / rel).read_bytes()).hexdigest(), True)


Plan = list[tuple[str, str, Optional[str]]]


def plan_from_index(prev: dict) -> tuple[Plan, Expected]:
    """The files, dirs and symlinks a previous index lists, with its hashes as the reference."""
    plan, digests = [], {}
    for e in prev["entries"]:
        plan.append((e["path"], e["kind"], e.get("target")))
        if e["kind"] == "file":
            digests[e["path"]] = e["sha256"]
    return plan, Expected(digests.get, False)


def sdk_entries(scan: "Scan") -> dict[str, X.Entry]:
    """Regular files and symlinks under the SDK root, keyed by root-relative path (the index's path form)."""
    start = len(scan.prefix) + 1
    return {name[start:]: e for name, e in scan.entries.items()
            if name.startswith(scan.prefix + "/") and e.kind in (X.S_IFREG, X.S_IFLNK)}


def sdk_paths(scan: "Scan") -> list[str]:
    """The paths listing of this release: every SDK-root file and symlink path, sorted."""
    return sorted(sdk_entries(scan))


def write_paths_listing(path: Path, paths) -> None:
    Path(path).write_text("".join(f"{p}\n" for p in sorted(paths)))


def read_paths_listing(path: Path) -> set[str]:
    try:
        text = Path(path).read_text()
    except FileNotFoundError:
        raise IndexError_(f"paths listing not found: {path} (each release commits its own "
                          "iphoneos-<version>-paths.txt; additions can't be judged without the previous one)")
    return {line for line in text.split("\n") if line}


def plan_additions(scan: "Scan", plan: Plan, prev_paths: set[str]) -> Plan:
    """Files and symlinks under the SDK root that the previous SDK did not have (`prev_paths`, judged by
    archive path), that the previous index lacks, and whose directory already holds an indexed file or
    symlink. A directory counts through the archive's symlinks: a new file in the real dir behind an indexed
    symlinked dir (WebKit.framework -> System/Cryptexes/...) is added under the indexed path, and the build
    resolves its `src` back to the real archive path. A file in a brand-new directory is not added. Sorted."""
    have = {rel for rel, _, _ in plan}
    indexed_dirs = {posixpath.dirname(rel) for rel, kind, _ in plan if kind in ("file", "symlink")}
    start, aliases = len(scan.prefix) + 1, {}  # real dir (root-relative) -> indexed dirs that resolve to it
    for d in sorted(indexed_dirs):
        real = X.resolve_path(f"{scan.prefix}/{d}" if d else scan.prefix, scan.entries)
        if real is not None and real.startswith(scan.prefix):
            aliases.setdefault(real[start:], []).append(d)
    added = {}
    for archive_rel, e in sdk_entries(scan).items():
        if archive_rel in prev_paths:
            continue
        base, parent = posixpath.basename(archive_rel), posixpath.dirname(archive_rel)
        for d in aliases.get(parent, ()):
            rel = f"{d}/{base}" if d else base
            if rel in have or rel in added or (e.kind == X.S_IFLNK and d != parent):
                continue  # a symlink's relative target would not mean the same from the alias
            try:
                check_rel_path(rel)
            except IndexError_:
                continue  # a path the app could not install anyway
            added[rel] = (rel, "file", None) if e.kind == X.S_IFREG else (rel, "symlink", e.link)
    return sorted(added.values())


def with_additions(report: Report, index: dict, added: Plan) -> Report:
    names = {rel for rel, _, _ in added}
    size = sum(e["size"] for e in index["entries"] if e["kind"] == "file" and e["path"] in names)
    return replace(report, added=tuple(sorted(names)), added_bytes=size)


def build_sdk_from_index(scan: Scan, reader: X.RangeReader, url: str, prev: dict, prev_paths: set[str],
                         log: Callable[[str], None] = lambda _m: None) -> tuple[dict, Report]:
    """The SDK index for a new archive: the previous index's entry set plus the archive's additions."""
    plan, expected = plan_from_index(prev)
    extra = plan_additions(scan, plan, prev_paths)
    index, report = build_component(scan, reader, url, plan + extra, expected, log=log)
    return index, with_additions(report, index, extra)


def scan_xip(reader: X.RangeReader, workers: int = 1, log: Callable[[str], None] = lambda _m: None) -> Scan:
    content = X.read_xar_files(reader).get("Content")
    if content is None:
        raise IndexError_("xar TOC has no Content file")
    table = X.walk_chunks(reader, content)
    log(f"  {len(table.chunks)} chunks, {sum(c.raw for c in table.chunks)} raw")
    entries, carriers = scan_archive(reader, table, workers, log)
    prefix, version = pick_sdk_root(entries)
    app = prefix.split("/")[0]
    vp = entries.get(f"{app}/Contents/version.plist")
    if vp is None:
        raise IndexError_("no Contents/version.plist in the archive")
    build = plistlib.loads(ChunkCache(reader, table).bytes(vp.data_off, vp.data_end))["ProductBuildVersion"]
    return Scan(table, content, entries, carriers, prefix, version, build)


def build_component(scan: Scan, reader: X.RangeReader, url: str, plan: Plan, expected: Expected,
                    prefix: Optional[str] = None,
                    log: Callable[[str], None] = lambda _m: None) -> tuple[dict, Report]:
    """One index (format 1) for the planned paths, rooted at `prefix` (default: the SDK root)."""
    prefix, table, cache = prefix or scan.prefix, scan.table, ChunkCache(reader, scan.table)
    missing, sourced = [], []
    for rel, kind, _ in plan:
        if kind != "file":
            continue
        try:
            sourced.append((rel, source_entry(rel, prefix, scan.entries, scan.carriers)))
        except IndexError_:
            if expected.strict:
                raise
            missing.append(rel)
    files = sorted(sourced, key=lambda t: (t[1].header_off, t[0]))
    out_entries, needed, installed, changed = [], set(), 0, []
    for rel, e in files:
        if cache.bytes(e.header_off + X.ODC_LEN, e.data_off - 1) != f"./{e.name}".encode():
            raise IndexError_(f"cpio name at {e.header_off} is not './{e.name}' (the app assumes './' names)")
        data, transform = transform_bytes(rel, cache.bytes(e.data_off, e.data_end))
        digest = hashlib.sha256(data).hexdigest()
        want = expected.digest_of(rel)
        if want is not None and digest != want:
            if expected.strict:
                raise IndexError_(f"archive bytes differ from the slice copy: {rel}")
            changed.append(rel)
        first = table.chunk_at(e.header_off)
        needed |= set(range(first, table.chunk_at(max(e.data_end, e.header_off + 1) - 1) + 1))
        row = {"path": rel, "kind": "file", "mode": e.mode & 0o777, "chunk": first,
               "hdr": e.header_off, "size": e.size, "sha256": digest}
        if e.name != f"{prefix}/{rel}":
            row["src"] = e.name
        if transform:
            row["transform"] = transform
        out_entries.append(row)
        installed += len(data)
    out_entries += [{"path": rel, "kind": "dir", "mode": DIR_MODE} for rel, k, _ in plan if k == "dir"]
    out_entries += [{"path": rel, "kind": "symlink", "target": t} for rel, k, t in plan if k == "symlink"]

    chunks = [table.chunks[i] for i in sorted(needed)]
    log("  xz check/filters in needed chunks: " + ", ".join(sorted(
        {xz_stream_info(reader.read_range(c.offset, min(c.csize, 64))) for c in chunks if not c.raw})))
    index = {
        "format": FORMAT, "sdkName": "iphoneos", "sdkVersion": scan.version, "xcodeBuild": scan.build,
        "sdkPrefix": prefix,
        "xip": {"url": url, "size": reader.total_size, "contentOffset": scan.content.offset,
                "contentLength": scan.content.length},
        "totals": {"downloadBytes": sum(c.csize for c in chunks), "installedBytes": installed,
                   "files": len(files)},
        "chunks": [{"i": c.idx, "off": c.offset, "clen": c.csize, "ulen": c.usize, "uoff": c.uoff,
                    "raw": c.raw} for c in chunks],
        "entries": sorted(out_entries, key=lambda r: (r.get("hdr", -1), r["path"])),
    }
    return index, Report(tuple(sorted(missing)), tuple(sorted(changed)))


def build_testing_index(scan: Scan, reader: X.RangeReader, url: str,
                        log: Callable[[str], None] = lambda _m: None) -> tuple[dict, Report]:
    """The Swift Testing component: files picked from the archive by glob, rooted at the Developer dir.
    It needs no slice and no previous index; a matched symlink becomes a file entry whose `src` is the
    real file, like the SDK slice's dereferenced symlinks."""
    root = C.developer_root(scan.prefix)
    files = C.select(scan.entries, root)
    if not files:
        raise IndexError_(f"no Testing files under {root} (did the archive layout change?)")
    plan: Plan = [(rel, "file", None) for rel in files] + [(d, "dir", None) for d in C.parent_dirs(files)]
    return build_component(scan, reader, url, plan, Expected.unchecked(), prefix=root, log=log)


def build_index(reader: X.RangeReader, url: str, slice_dir: Path,
                exclude: tuple[str, ...] = DEFAULT_EXCLUDE, workers: int = 1,
                log: Callable[[str], None] = lambda _m: None) -> dict:
    """The SDK index for a slice dir (strict: raises on any difference from the slice)."""
    scan = scan_xip(reader, workers, log)
    index, _ = build_component(scan, reader, url, walk_slice(Path(slice_dir), exclude),
                               Expected.from_slice(Path(slice_dir)), log=log)
    return index


def canonical_bytes(index: dict) -> bytes:
    return json.dumps(index, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--xip", required=True)
    ap.add_argument("--url", required=True)
    ap.add_argument("--component", choices=("sdk", "testing"), default="sdk",
                    help="sdk: the iPhoneOS.sdk slice (default); testing: Swift Testing files selected by glob")
    src = ap.add_mutually_exclusive_group()
    src.add_argument("--slice-dir")
    src.add_argument("--from-index", help="previous index JSON: reuse its entry set instead of a slice")
    ap.add_argument("--prev-paths", help="the previous release's iphoneos-<v>-paths.txt (needed with --from-index)")
    ap.add_argument("--paths-out", help="write this archive's paths listing (iphoneos-<v>-paths.txt) here")
    ap.add_argument("--report", help="write {missing, changed} paths (JSON); never content")
    ap.add_argument("--out", required=True)
    ap.add_argument("--workers", type=int, default=8)
    args = ap.parse_args(argv)
    if args.component == "sdk" and not (args.slice_dir or args.from_index):
        ap.error("--component sdk needs --slice-dir or --from-index")
    if args.from_index and not args.prev_paths:
        ap.error("--from-index needs --prev-paths (the previous release's paths listing)")
    if args.component == "testing" and (args.slice_dir or args.from_index):
        ap.error("--component testing selects its files by glob; drop --slice-dir/--from-index")

    def log(msg: str) -> None:
        print(msg, file=sys.stderr, flush=True)

    reader = H.open_reader(args.xip)
    try:
        scan = scan_xip(reader, args.workers, log)
        if args.component == "testing":
            index, report = build_testing_index(scan, reader, args.url, log)
        else:
            if args.slice_dir:
                slice_dir = Path(args.slice_dir)
                plan, expected = walk_slice(slice_dir, DEFAULT_EXCLUDE), Expected.from_slice(slice_dir)
            else:
                plan = expected = None
            if args.from_index:
                index, report = build_sdk_from_index(scan, reader, args.url,
                                                     json.loads(Path(args.from_index).read_text()),
                                                     read_paths_listing(Path(args.prev_paths)), log)
            else:
                index, report = build_component(scan, reader, args.url, plan, expected, log=log)
    except (IndexError_, X.FormatError, H.AuthError) as e:
        print(f"error: {e}", file=sys.stderr)
        return 1
    finally:
        reader.close()
    if args.paths_out:
        write_paths_listing(Path(args.paths_out), sdk_paths(scan))
    data = canonical_bytes(index)
    Path(args.out).write_bytes(data)
    if args.report:
        Path(args.report).write_text(json.dumps({"missing": list(report.missing), "changed": list(report.changed),
                                                 "added": list(report.added), "addedBytes": report.added_bytes},
                                                indent=1) + "\n")
    t = index["totals"]
    log(f"  entries={len(index['entries'])} files={t['files']} chunks={len(index['chunks'])} "
        f"download={t['downloadBytes']} installed={t['installedBytes']} bytes={len(data)} "
        f"missing={len(report.missing)} changed={len(report.changed)} added={len(report.added)}")
    print(hashlib.sha256(data).hexdigest())
    return 0


if __name__ == "__main__":
    sys.exit(main())
