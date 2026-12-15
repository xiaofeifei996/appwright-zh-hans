#!/usr/bin/env python3
"""Write the synthetic SDK fixture the EditRunKit tests use.

usage: make_fixture.py [out-dir] [--component sdk|testing|all]
           (default dir: host/EditRunKit/Tests/EditRunKitTests/Fixtures/SDKIndex; default component: all)

Writes sample.xip (xz and raw chunks, an entry spanning chunks, a header cut across a
chunk boundary, an archive symlink, a hardlink, a .tbd), sample.cpio (the decompressed
stream, for decoder tests), sample-index.json (canonical index; its sha256 goes in
sample-index.sha256), tbd-vectors.json (input/output pairs from the Python transform) and
sample-slice.zip (the slice as make-sdk-slice.py --zip writes it, for the import tests).
--component testing writes only sample-testing-index.json and its .sha256 (the Swift Testing
component's index over the same archive); sdk writes the rest.
"""
import argparse
import hashlib
import importlib.util
import json
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_sdk_index as B  # noqa: E402
import xip_format as X  # noqa: E402
import xip_synth as S  # noqa: E402

REPO = Path(__file__).resolve().parents[2]
_SPEC = importlib.util.spec_from_file_location("make_sdk_slice", REPO / "scripts/make-sdk-slice.py")
MSS = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(MSS)
DEFAULT_OUT = REPO / "host/EditRunKit/Tests/EditRunKitTests/Fixtures/SDKIndex"
URL = "https://download.example.test/Xcode_99.0.xip"
TBD_INPUTS = [
    S.TBD_IN,
    "targets: [ arm64e-ios ]\n",
    "targets: [ arm64e.x1-ios ]\n",
    "targets: [ arm64-ios, arm64e-ios, arm64e.x1-ios ]\n",
    "targets: [ x86_64-macos, arm64-macos, arm64e-macos ]\n",
    "targets:[arm64-ios-simulator,x86_64-ios-simulator]\n",
    "  - targets: [ arm64e-ios, arm64e.x1-ios ]\n    symbols: [ _a, _b ]\n"
    "  - targets: [ arm64e-macos ]\n    symbols: [ _c ]\n",
    "no lists here, just [ brackets ] and café\n",
    "targets: [ arm64e-ios,\r\n arm64e.x1-ios ]\r\n[ [ x-ios ] ]\n",
]


def write_sdk(out: Path, xip) -> dict:
    with tempfile.TemporaryDirectory() as tmp:
        slice_dir = Path(tmp) / "slice"
        S.write_sample_slice(slice_dir, B.add_arm64_to_tbd_targets)
        index = B.build_index(X.BytesReader(xip.data), URL, slice_dir)
        MSS.write_slice_zip(slice_dir, index, out / "sample-slice.zip")
    data = B.canonical_bytes(index)
    (out / "sample.xip").write_bytes(xip.data)
    (out / "sample.cpio").write_bytes(xip.cpio)
    (out / "sample-index.json").write_bytes(data)
    (out / "sample-index.sha256").write_text(hashlib.sha256(data).hexdigest() + "\n")
    vectors = [{"input": t, "output": B.add_arm64_to_tbd_targets(t)} for t in TBD_INPUTS]
    (out / "tbd-vectors.json").write_text(json.dumps(vectors, indent=1, ensure_ascii=False) + "\n")
    return index


def write_testing(out: Path, xip) -> dict:
    reader = X.BytesReader(xip.data)
    index, _ = B.build_testing_index(B.scan_xip(reader), reader, URL)
    data = B.canonical_bytes(index)
    (out / "sample-testing-index.json").write_bytes(data)
    (out / "sample-testing-index.sha256").write_text(hashlib.sha256(data).hexdigest() + "\n")
    return index


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("out", nargs="?", default=str(DEFAULT_OUT))
    ap.add_argument("--component", choices=("sdk", "testing", "all"), default="all")
    args = ap.parse_args()
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    xip = S.sample_xip()
    indexes = {}
    if args.component in ("sdk", "all"):
        indexes["sdk"] = write_sdk(out, xip)
    if args.component in ("testing", "all"):
        indexes["testing"] = write_testing(out, xip)
    total = sum(p.stat().st_size for p in out.iterdir())
    for name, index in indexes.items():
        print(f"{out}: {name}: {len(index['chunks'])}/{len(xip.chunks)} chunks needed, {total} bytes")
    return 0


if __name__ == "__main__":
    sys.exit(main())
