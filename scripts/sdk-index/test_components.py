"""Tests for the Testing component index (glob-selected files under iPhoneOS.platform/Developer).

Run: python3 -I -m unittest discover -s scripts/sdk-index
"""
import contextlib
import hashlib
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_sdk_index as B  # noqa: E402
import components as C  # noqa: E402
import index_check  # noqa: E402
import xip_format as X  # noqa: E402
import xip_synth as S  # noqa: E402

URL = "https://example.test/Xcode_99.0.xip"
FW = "Library/Frameworks"
TESTING_FILES = {
    f"{FW}/Testing.framework/Testing",
    f"{FW}/Testing.framework/Info.plist",
    f"{FW}/Testing.framework/Modules/Testing.swiftmodule/arm64-apple-ios.swiftmodule",
    f"{FW}/Testing.framework/Modules/Testing.swiftmodule/arm64-apple-ios.swiftinterface",
    f"{FW}/Testing.framework/Modules/Testing.swiftcrossimport/Foundation.swiftoverlay",
    f"{FW}/_Testing_Foundation.framework/_Testing_Foundation",
    f"{FW}/_Testing_Foundation.framework/Info.plist",
    "usr/lib/lib_TestingInterop.dylib",
}
TESTING_DIRS = {
    "Library", FW, f"{FW}/Testing.framework", f"{FW}/Testing.framework/Modules",
    f"{FW}/Testing.framework/Modules/Testing.swiftmodule", f"{FW}/Testing.framework/Modules/Testing.swiftcrossimport",
    f"{FW}/_Testing_Foundation.framework", "usr", "usr/lib",
}


class GlobTests(unittest.TestCase):
    def test_star_stays_inside_one_component_and_double_star_crosses(self):
        self.assertTrue(C.glob_match("a/*.x", "a/b.x"))
        self.assertFalse(C.glob_match("a/*.x", "a/b/c.x"))
        self.assertTrue(C.glob_match("a/**", "a/b/c/d"))
        self.assertFalse(C.glob_match("a/**", "ab/c"))

    def test_a_pattern_must_match_the_whole_path(self):
        self.assertFalse(C.glob_match("a/b", "a/b/c"))
        self.assertFalse(C.glob_match("b", "a/b"))
        self.assertTrue(C.glob_match("a.b", "a.b"))
        self.assertFalse(C.glob_match("a.b", "axb"))  # regex metacharacters are literal


class TestingComponentTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.entries = S.sample_entries()
        cls.xip = S.sample_xip()
        cls.reader = X.BytesReader(cls.xip.data)
        cls.scan = B.scan_xip(cls.reader)
        cls.index, cls.report = B.build_testing_index(cls.scan, cls.reader, URL)
        cls.data = {X.normalize_cpio_name(n): d for n, _m, d, *_ in cls.entries}

    def rows(self, kind):
        return {e["path"]: e for e in self.index["entries"] if e["kind"] == kind}

    def test_the_entry_set_is_exactly_what_the_globs_select(self):
        self.assertEqual(set(self.rows("file")), TESTING_FILES)
        self.assertEqual(set(self.rows("dir")), TESTING_DIRS)
        self.assertEqual(self.rows("symlink"), {})
        self.assertEqual(self.report, B.Report())

    def test_the_prefix_is_the_developer_root_and_the_header_fields_match_the_sdk_build(self):
        self.assertEqual(self.index["sdkPrefix"], S.DEV)
        self.assertEqual((self.index["format"], self.index["sdkName"], self.index["sdkVersion"],
                          self.index["xcodeBuild"]), (1, "iphoneos", "99.0", "99A123"))

    def test_src_appears_only_for_symlinked_and_hardlinked_sources(self):
        srcs = {p: e["src"] for p, e in self.rows("file").items() if "src" in e}
        self.assertEqual(srcs, {
            f"{FW}/_Testing_Foundation.framework/_Testing_Foundation": f"{S.DEV}/usr/lib/lib_TestingInterop.dylib",
            f"{FW}/_Testing_Foundation.framework/Info.plist": f"{S.DEV}/{FW}/Testing.framework/Info.plist",
        })

    def test_hashes_and_sizes_are_those_of_the_archive_data(self):
        for path, e in self.rows("file").items():
            want = self.data[e.get("src", f"{S.DEV}/{path}")]
            self.assertEqual((e["sha256"], e["size"]), (hashlib.sha256(want).hexdigest(), len(want)), path)
        self.assertEqual(self.index["totals"]["files"], len(TESTING_FILES))
        self.assertEqual(self.index["totals"]["installedBytes"],
                         sum(e["size"] for e in self.rows("file").values()))

    def test_every_chunk_a_file_touches_is_listed(self):
        have = {c["i"] for c in self.index["chunks"]}
        table = self.scan.table
        for path, e in self.rows("file").items():
            last = table.chunk_at(e["hdr"] + (self.xip_entry_len(e)) - 1)
            self.assertTrue(set(range(e["chunk"], last + 1)) <= have, path)
        self.assertEqual(self.index["totals"]["downloadBytes"], sum(c["clen"] for c in self.index["chunks"]))

    def xip_entry_len(self, row) -> int:
        status, h = X.parse_header(self.xip.cpio, row["hdr"])
        self.assertEqual(status, "ok")
        return h.next_off

    def test_the_sdk_build_of_the_extended_archive_matches_the_one_without_testing_files(self):
        def sdk(entries):
            xip = S.sample_xip(entries)
            with tempfile.TemporaryDirectory() as tmp:
                S.write_sample_slice(Path(tmp) / "s", B.add_arm64_to_tbd_targets)
                return B.build_index(X.BytesReader(xip.data), URL, Path(tmp) / "s")

        full, base = sdk(self.entries), sdk(S.sample_entries(with_testing=False))
        for key in ("entries", "sdkPrefix", "sdkVersion", "xcodeBuild"):
            self.assertEqual(full[key], base[key], key)
        self.assertEqual(full["totals"], base["totals"])
        strip = lambda ix: [{k: v for k, v in c.items() if k != "off"} for c in ix["chunks"]]  # noqa: E731
        self.assertEqual(strip(full), strip(base))

    def test_the_index_alone_is_enough_to_read_every_file_back(self):
        self.assertEqual(index_check.bad_files(self.index, self.reader), [])

    def test_a_wrong_hash_or_archive_name_is_caught_by_the_readback(self):
        rows = [dict(e) for e in self.index["entries"]]
        files = [e for e in rows if e["kind"] == "file"]
        files[0]["sha256"] = "0" * 64
        files[1]["src"] = f"{S.DEV}/usr/lib/libother.dylib"
        bad = index_check.bad_files({**self.index, "entries": rows}, self.reader)
        self.assertEqual(bad, sorted([files[0]["path"], files[1]["path"]]))

    def test_cli_builds_the_testing_component_without_a_slice_or_previous_index(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            (tmp / "x.xip").write_bytes(self.xip.data)
            argv = ["--xip", str(tmp / "x.xip"), "--url", URL, "--component", "testing", "--out", str(tmp / "o.json")]
            with contextlib.redirect_stderr(io.StringIO()), contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(B.main(argv), 0)
            doc = json.loads((tmp / "o.json").read_text())
            self.assertEqual(doc, json.loads(B.canonical_bytes(self.index)))

    def test_cli_rejects_a_slice_for_the_testing_component(self):
        argv = ["--xip", "x", "--url", URL, "--component", "testing", "--slice-dir", "s", "--out", "o"]
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            B.main(argv)

    def test_a_missing_glob_target_is_reported_by_an_empty_selection(self):
        entries = [e for e in S.sample_entries() if "Testing" not in e[0]]
        xip = S.build_xip(entries, chunk_bytes=900)
        reader = X.BytesReader(xip.data)
        with self.assertRaisesRegex(B.IndexError_, "no Testing files"):
            B.build_testing_index(B.scan_xip(reader), reader, URL)


if __name__ == "__main__":
    unittest.main()
