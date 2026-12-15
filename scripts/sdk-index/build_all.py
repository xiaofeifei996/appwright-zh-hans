#!/usr/bin/env python3
"""Build both indexes for one Xcode .xip from a single scan: SDK from the previous index, Testing by glob.

usage: build_all.py --xip <path or https URL> --url <download url> --from-index <previous sdk index json>
                    --prev-paths <previous iphoneos-<v>-paths.txt>
                    --out-dir <dir> [--report <json>] [--workers 8]

Writes <out-dir>/iphoneos-<ver>.json, -testing.json and -paths.txt (ver = the archive's SDK version) and prints
a JSON summary on stdout. --report gets {missing, changed, added, addedBytes} (paths only). A remote .xip needs the Apple cookie in
APPLE_DOWNLOAD_COOKIE (scripts/sdk-index/with-apple-cookie).
"""
from __future__ import annotations

import argparse
import hashlib
import json
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_sdk_index as B  # noqa: E402
import http_range as H  # noqa: E402
import xip_format as X  # noqa: E402


@dataclass(frozen=True)
class BuildAll:
    sdk_path: Path
    testing_path: Path
    report: B.Report
    sdk_version: str
    paths_path: Path


def build_all(reader: X.RangeReader, url: str, prev: dict, prev_paths: set, out_dir: Path, workers: int = 1,
              log: Callable[[str], None] = lambda _m: None) -> BuildAll:
    scan = B.scan_xip(reader, workers, log)
    sdk, report = B.build_sdk_from_index(scan, reader, url, prev, prev_paths, log)
    testing, _ = B.build_testing_index(scan, reader, url, log)
    out_dir.mkdir(parents=True, exist_ok=True)
    sdk_path = out_dir / f"iphoneos-{scan.version}.json"
    testing_path = out_dir / f"iphoneos-{scan.version}-testing.json"
    paths_path = out_dir / f"iphoneos-{scan.version}-paths.txt"
    B.write_paths_listing(paths_path, B.sdk_paths(scan))
    sdk_path.write_bytes(B.canonical_bytes(sdk))
    testing_path.write_bytes(B.canonical_bytes(testing))
    return BuildAll(sdk_path, testing_path, report, scan.version, paths_path)


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--xip", required=True)
    ap.add_argument("--url", required=True)
    ap.add_argument("--from-index", required=True, type=Path)
    ap.add_argument("--prev-paths", required=True, type=Path, help="the previous release's iphoneos-<v>-paths.txt")
    ap.add_argument("--out-dir", required=True, type=Path)
    ap.add_argument("--report", type=Path)
    ap.add_argument("--workers", type=int, default=8)
    args = ap.parse_args(argv)
    log = lambda m: print(m, file=sys.stderr, flush=True)  # noqa: E731
    reader = H.open_reader(args.xip)
    try:
        result = build_all(reader, args.url, json.loads(args.from_index.read_text()),
                           B.read_paths_listing(args.prev_paths), args.out_dir, args.workers, log)
    except (B.IndexError_, X.FormatError, H.AuthError) as e:
        print(f"error: {e}", file=sys.stderr)
        return 1
    finally:
        reader.close()
    if args.report:
        args.report.write_text(json.dumps({"missing": list(result.report.missing),
                                           "changed": list(result.report.changed),
                                           "added": list(result.report.added),
                                           "addedBytes": result.report.added_bytes}, indent=1) + "\n")
    sha = lambda p: hashlib.sha256(p.read_bytes()).hexdigest()  # noqa: E731
    print(json.dumps({"sdk": str(result.sdk_path), "testing": str(result.testing_path),
                      "sdkSha256": sha(result.sdk_path), "testingSha256": sha(result.testing_path),
                      "sdkVersion": result.sdk_version, "paths": str(result.paths_path)}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
