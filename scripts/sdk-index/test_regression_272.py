"""Regression: rebuild the 27.2 indexes from the real Xcode_27.2.xip and compare with what is committed.

Skipped unless SDK_INDEX_XIP is set. It is a path, an https URL, or `committed` (the URL inside the
committed iphoneos-27.2.json). A URL reads the Apple cookie from APPLE_DOWNLOAD_COOKIE, so run it
under with-apple-cookie, in the background (it streams ~2.05 GB and decodes all of it):

    heavy scripts/sdk-index/with-apple-cookie env SDK_INDEX_XIP=committed \\
        python3 -I -m unittest discover -s scripts/sdk-index -p test_regression_272.py

SDK_INDEX_OUT=<dir> also writes iphoneos-27.2-testing.json there (how the committed one was made).

One scan feeds both builds:
- SDK, from the committed index's entry set, must equal the committed file byte for byte and match the
  SDKCatalog pin.
- Testing, picked by glob, must match the spike's numbers (docs/history/SPIKE-guest-tests.md on
  spike/guest-tests) and every file hash must match the archive, read back through the index alone.
"""
import hashlib
import json
import os
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_sdk_index as B  # noqa: E402
import http_range as H  # noqa: E402
import index_check  # noqa: E402
import pins as P  # noqa: E402

HERE = Path(__file__).resolve().parent
SPEC = os.environ.get("SDK_INDEX_XIP", "")
OUT = os.environ.get("SDK_INDEX_OUT", "")
WORKERS = 8

# 27.2 SDK index (docs/sdk-index-format.md)
SDK_FILES, SDK_DIRS, SDK_CHUNKS, SDK_RUNS, SDK_DOWNLOAD_BYTES = 3255, 375, 161, 61, 308_694_968
# 27.2 Testing set (docs/history/SPIKE-guest-tests.md): files, installed bytes, and its download bar
TESTING_FILES, TESTING_INSTALLED_BYTES = 50, 9_079_558
EXTRA_DOWNLOAD_BAR = 60_000_000


def runs(index: dict) -> int:
    ids = [c["i"] for c in index["chunks"]]
    return sum(1 for a, b in zip([None] + ids, ids) if a is None or b != a + 1)


def log(msg: str) -> None:
    print(msg, file=sys.stderr, flush=True)


@unittest.skipUnless(SPEC, "set SDK_INDEX_XIP (path, https URL or 'committed') to stream the real 27.2 .xip")
class Regression272(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.committed_bytes = (HERE / "iphoneos-27.2.json").read_bytes()
        cls.committed = json.loads(cls.committed_bytes)
        url = cls.committed["xip"]["url"]  # byte identity needs this exact string
        cls.reader = H.open_reader(url if SPEC == "committed" else SPEC)
        cls.addClassCleanup(cls.reader.close)
        scan = B.scan_xip(cls.reader, WORKERS, log)
        cls.listing = (HERE / "iphoneos-27.2-paths.txt").read_text()
        cls.scan_paths = B.sdk_paths(scan)
        cls.sdk, cls.report = B.build_sdk_from_index(scan, cls.reader, url, cls.committed,
                                                     B.read_paths_listing(HERE / "iphoneos-27.2-paths.txt"), log)
        cls.testing, _ = B.build_testing_index(scan, cls.reader, url, log)
        cls.testing_bytes = B.canonical_bytes(cls.testing)
        log(f"  testing index sha256 {hashlib.sha256(cls.testing_bytes).hexdigest()}")
        if OUT:
            (Path(OUT) / "iphoneos-27.2-testing.json").write_bytes(cls.testing_bytes)

    # -- SDK ----------------------------------------------------------------

    def test_sdk_index_reproduces_the_committed_file_byte_for_byte(self):
        self.assertEqual((self.report.missing, self.report.changed), ((), ()))
        self.assertEqual(B.canonical_bytes(self.sdk), self.committed_bytes)

    def test_27_2_against_its_own_listing_adds_nothing(self):
        self.assertEqual((self.report.added, self.report.added_bytes), ((), 0))

    def test_the_committed_listing_equals_the_archive_scan(self):
        self.assertEqual("".join(f"{p}\n" for p in self.scan_paths), self.listing)

    def test_sdk_index_matches_the_catalog_pin(self):
        pin = P.read_pins()["iphoneos"]
        self.assertEqual(hashlib.sha256(B.canonical_bytes(self.sdk)).hexdigest(), pin.index_sha256)

    def test_sdk_counts(self):
        files = [e for e in self.sdk["entries"] if e["kind"] == "file"]
        dirs = [e for e in self.sdk["entries"] if e["kind"] == "dir"]
        self.assertEqual((len(files), len(dirs), len(self.sdk["chunks"]), runs(self.sdk)),
                         (SDK_FILES, SDK_DIRS, SDK_CHUNKS, SDK_RUNS))
        self.assertEqual(self.sdk["totals"]["downloadBytes"], SDK_DOWNLOAD_BYTES)

    # -- Testing ------------------------------------------------------------

    def test_testing_counts_match_the_spike(self):
        self.assertEqual((self.testing["totals"]["files"], self.testing["totals"]["installedBytes"]),
                         (TESTING_FILES, TESTING_INSTALLED_BYTES))

    def test_testing_extra_download_stays_under_the_spike_bar(self):
        have = {c["i"] for c in self.sdk["chunks"]}
        extra = [c for c in self.testing["chunks"] if c["i"] not in have]
        total = sum(c["clen"] for c in extra)
        log(f"  testing extra download: {total} B in {len(extra)} chunks {[c['i'] for c in extra]}")
        self.assertLess(total, EXTRA_DOWNLOAD_BAR)

    def test_testing_hashes_match_the_archive_read_back_through_the_index_alone(self):
        self.assertEqual(index_check.bad_files(self.testing, self.reader), [])

    def test_testing_index_equals_the_committed_one_once_there_is_one(self):
        committed = HERE / "iphoneos-27.2-testing.json"
        if not committed.exists():
            self.skipTest("iphoneos-27.2-testing.json is not committed yet")
        self.assertEqual(self.testing_bytes, committed.read_bytes())


if __name__ == "__main__":
    unittest.main()
