"""Tests for build_all.py: one scan of the archive feeds the SDK build (from the previous index) and the Testing build.

Run: python3 -I -m unittest discover -s scripts/sdk-index
"""
import contextlib
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_all as A  # noqa: E402
import build_sdk_index as B  # noqa: E402
import xip_format as X  # noqa: E402
import xip_synth as S  # noqa: E402

URL = "https://example.test/Xcode_99.0.xip"


class BuildAllTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.xip = S.sample_xip()
        with tempfile.TemporaryDirectory() as tmp:
            S.write_sample_slice(Path(tmp) / "slice", B.add_arm64_to_tbd_targets)
            cls.prev = B.build_index(X.BytesReader(cls.xip.data), URL, Path(tmp) / "slice")
        cls.prev_paths = set(B.sdk_paths(B.scan_xip(X.BytesReader(cls.xip.data))))

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.out = Path(tmp.name)

    def test_writes_both_indexes_named_by_the_archives_sdk_version(self):
        r = A.build_all(X.BytesReader(self.xip.data), URL, self.prev, self.prev_paths, self.out)
        self.assertEqual((r.sdk_path.name, r.testing_path.name), ("iphoneos-99.0.json", "iphoneos-99.0-testing.json"))
        self.assertEqual(r.report.added, ())
        self.assertEqual(r.sdk_path.read_bytes(), B.canonical_bytes(self.prev))
        self.assertEqual(r.paths_path.name, "iphoneos-99.0-paths.txt")
        self.assertEqual(B.read_paths_listing(r.paths_path), self.prev_paths)
        reader = X.BytesReader(self.xip.data)
        testing, _ = B.build_testing_index(B.scan_xip(reader), reader, URL)
        self.assertEqual(r.testing_path.read_bytes(), B.canonical_bytes(testing))
        self.assertEqual((r.report.missing, r.report.changed), ((), ()))

    def test_the_archive_is_scanned_once(self):
        with mock.patch.object(B, "scan_xip", wraps=B.scan_xip) as scan:
            A.build_all(X.BytesReader(self.xip.data), URL, self.prev, self.prev_paths, self.out)
        self.assertEqual(scan.call_count, 1)

    def test_cli_writes_a_paths_only_report_and_prints_both_hashes(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            (tmp / "x.xip").write_bytes(self.xip.data)
            (tmp / "prev.json").write_bytes(B.canonical_bytes(self.prev))
            B.write_paths_listing(tmp / "prev-paths.txt", self.prev_paths)
            argv = ["--xip", str(tmp / "x.xip"), "--url", URL, "--from-index", str(tmp / "prev.json"),
                    "--prev-paths", str(tmp / "prev-paths.txt"),
                    "--out-dir", str(tmp / "out"), "--report", str(tmp / "report.json")]
            out = io.StringIO()
            with contextlib.redirect_stderr(io.StringIO()), contextlib.redirect_stdout(out):
                self.assertEqual(A.main(argv), 0)
            self.assertEqual(json.loads((tmp / "report.json").read_text()), {"missing": [], "changed": [],
                                                                         "added": [], "addedBytes": 0})
            summary = json.loads(out.getvalue())
            self.assertEqual(set(summary), {"sdk", "testing", "sdkSha256", "testingSha256", "sdkVersion", "paths"})
            self.assertTrue(Path(summary["sdk"]).exists() and Path(summary["testing"]).exists())


if __name__ == "__main__":
    unittest.main()
