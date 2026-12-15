"""Tests for detect.py against a trimmed real capture of xcodereleases.com (fixtures/).

Run: python3 -I -m unittest discover -s scripts/sdk-index
"""
import contextlib
import copy
import io
import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import detect as D  # noqa: E402

FIXTURE = json.loads((Path(__file__).resolve().parent / "fixtures/xcodereleases-sample.json").read_text())
ROWS = FIXTURE["rows"]  # newest first: 27.3 rc1, 27.3 beta 2/1, 27.2 final, 27.2 rc, 27.1 final, ...
APPLE = "https://download.developer.apple.com/Developer_Tools"


def row(number, build, release, sdk=None, url=None):
    return {"name": "Xcode", "version": {"number": number, "build": build, "release": release},
            "date": {"year": 2026, "month": 12, "day": 20},
            "sdks": {"iOS": [{"number": sdk or number, "build": "x", "release": {"release": True}}]},
            "links": {"download": {"url": url or f"{APPLE}/Xcode_{number}/Xcode_{number}.xip"}}}


def detect(rows=ROWS, pinned="27.2", include_rc=False, has_pr=lambda ref: False, log=None, version=None,
           pinned_build=None, pinned_url=None):
    return D.detect(rows, pinned_sdk_version=pinned, include_rc=include_rc, has_pr=has_pr,
                    log=log or (lambda _m: None), force_version=version, pinned_build=pinned_build,
                    pinned_url=pinned_url)


class UntrustedFieldTests(unittest.TestCase):
    """Feed fields end up in a branch name, a PR body and a download URL: only plain shapes get through."""

    def bad(self, **kw):
        r = row(kw.get("number", "27.3"), kw.get("build", "27C47"), {"release": True}, sdk=kw.get("sdk"), url=kw.get("url"))
        with self.assertRaises(ValueError):
            D.parse_row(r)

    def test_a_build_must_be_short_and_alphanumeric(self):
        for build in ("27C47; rm -rf", "27C47\n", "", "A" * 17, "27 C47", "27C47/../x", "２７C"):
            self.bad(build=build)
        self.assertEqual(D.parse_row(row("27.3", "27C47", {"release": True})).xcode_build, "27C47")

    def test_versions_are_ascii_dotted_numbers(self):
        for v in ("27.3 ", " 27.3", "+27.3", "27.-3", "２７.３", "27..3", "27.", "", "27.3-rc1", "1_0"):
            self.bad(number=v)
            if v:  # the row() helper reads an empty sdk as "same as the Xcode version"
                self.bad(sdk=v)

    def test_a_url_has_no_query_fragment_or_userinfo(self):
        for suffix in ("?x=1", "#frag", "?"):
            self.bad(url=f"{APPLE}/Xcode_27.3/Xcode_27.3.xip{suffix}")
        self.bad(url="https://user@download.developer.apple.com/Developer_Tools/Xcode_27.3/Xcode_27.3.xip")


class DetectTests(unittest.TestCase):
    def test_the_fixture_is_a_dated_real_capture(self):
        self.assertRegex(FIXTURE["capturedAt"], r"^\d{4}-\d{2}-\d{2}$")
        self.assertGreater(len(ROWS), 10)

    def test_the_newest_final_release_beats_an_older_one(self):
        c = detect(pinned="27.0")
        self.assertEqual((c.xcode_version, c.sdk_version, c.xcode_build), ("27.2", "27.2", "27B52"))
        self.assertEqual(c.url, f"{APPLE}/Xcode_27.2/Xcode_27.2.xip")

    def test_a_beta_is_never_picked_and_an_rc_only_with_the_flag(self):
        self.assertIsNone(detect(pinned="27.2"))  # above the pin there is only an rc and betas
        c = detect(pinned="27.2", include_rc=True)
        self.assertEqual((c.xcode_version, c.ref), ("27.3", "27.3-rc1"))
        betas_only = [r for r in ROWS if "rc" not in r["version"]["release"]]
        self.assertIsNone(detect(betas_only, pinned="27.2", include_rc=True))

    def test_a_final_beats_its_own_rc(self):
        rows = [row("27.3", "27C50", {"release": True}), row("27.3", "27C47", {"rc": 1})] + list(ROWS)
        c = detect(rows, include_rc=True)
        self.assertEqual((c.xcode_build, c.ref), ("27C50", "27.3"))

    def test_a_newer_rc_beats_an_older_final_when_rcs_are_included(self):
        c = detect(pinned="27.1", pinned_build="27B1", include_rc=True)
        self.assertEqual(c.ref, "27.3-rc1")
        self.assertEqual(detect(pinned="27.1", pinned_build="27B1").ref, "27.2")

    def test_a_final_of_the_pinned_rcs_version_counts_as_newer(self):
        rows = [row("27.3", "27C50", {"release": True}), row("27.3", "27C47", {"rc": 1})]
        c = detect(rows, pinned="27.3", pinned_build="27C47", include_rc=True)
        self.assertEqual((c.xcode_build, c.ref), ("27C50", "27.3"))
        self.assertEqual(detect(rows, pinned="27.3", pinned_build="27C47").ref, "27.3")  # even with rcs excluded

    def test_a_newer_rc_of_the_pinned_rcs_version_counts_as_newer(self):
        rows = [row("27.3", "27C48", {"rc": 2}), row("27.3", "27C47", {"rc": 1})]
        self.assertEqual(detect(rows, pinned="27.3", pinned_build="27C47", include_rc=True).ref, "27.3-rc2")
        self.assertIsNone(detect(rows, pinned="27.3", pinned_build="27C47"))  # rcs excluded

    def test_a_pinned_final_never_goes_back_to_an_rc_of_its_version(self):
        rows = [row("27.3", "27C50", {"release": True}), row("27.3", "27C47", {"rc": 1})]
        self.assertIsNone(detect(rows, pinned="27.3", pinned_build="27C50", include_rc=True))

    def test_the_pinned_build_itself_or_an_older_rc_gives_nothing(self):
        rows = [row("27.3", "27C48", {"rc": 2}), row("27.3", "27C47", {"rc": 1})]
        self.assertIsNone(detect(rows, pinned="27.3", pinned_build="27C48", include_rc=True))

    def test_a_pinned_build_missing_from_the_feed_falls_back_to_the_sdk_compare(self):
        rows = [row("27.3", "27C50", {"release": True})]
        self.assertIsNone(detect(rows, pinned="27.3", pinned_build="27CGONE"))

    def test_the_final_gets_its_own_pr_even_when_the_rc_has_one(self):
        rows = [row("27.3", "27C50", {"release": True}), row("27.3", "27C47", {"rc": 1})]
        asked = []
        c = detect(rows, pinned="27.3", pinned_build="27C47", include_rc=True,
                   has_pr=lambda ref: asked.append(ref) or ref == "27.3-rc1")
        self.assertEqual((c.ref, asked), ("27.3", ["27.3"]))

    def test_an_rc_and_final_sharing_a_build_are_told_apart_by_the_pinned_url(self):
        rows = [r for r in ROWS if r["version"]["number"] == "27.1" and ("rc" in r["version"]["release"]
                                                                       or r["version"]["release"].get("release"))]
        self.assertEqual([r["version"]["build"] for r in rows], ["27A9275", "27A9275"])
        self.assertTrue(rows[0]["version"]["release"].get("release"), "real feed order: the final comes first")
        rc_url = next(r["links"]["download"]["url"] for r in rows if "rc" in r["version"]["release"])
        final_url = next(r["links"]["download"]["url"] for r in rows if r["version"]["release"].get("release"))
        c = detect(rows, pinned="27.1", pinned_build="27A9275", pinned_url=rc_url)
        self.assertEqual((c.ref, c.url), ("27.1", final_url))
        self.assertIsNone(detect(rows, pinned="27.1", pinned_build="27A9275", pinned_url=final_url, include_rc=True))
        # no url: build-only match, as before
        self.assertIsNone(detect(rows, pinned="27.1", pinned_build="27A9275"))

    def test_a_same_sdk_point_release_counts_as_newer(self):
        rows = [row("27.2.1", "27B60", {"release": True}, sdk="27.2")] + list(ROWS)
        c = detect(rows, pinned="27.2", pinned_build="27B52")
        self.assertEqual((c.ref, c.xcode_build), ("27.2.1", "27B60"))

    def test_an_equal_or_older_sdk_gives_nothing(self):
        self.assertIsNone(detect(pinned="27.2"))
        self.assertIsNone(detect(pinned="27.10"))  # numeric, not lexical: 27.10 > 27.3

    def test_versions_compare_numerically(self):
        rows = [row("27.10", "27J1", {"release": True}), row("27.9", "27I1", {"release": True})]
        self.assertEqual(detect(rows, pinned="27.2").xcode_version, "27.10")

    def test_a_malformed_row_is_skipped_and_logged(self):
        bad = [{"name": "Xcode"}, {"version": {"number": "27.9"}}, "nonsense",
               {**row("27.8", "b", {"release": True}), "sdks": {}}]
        logs = []
        c = detect(bad + list(ROWS), pinned="27.0", log=logs.append)
        self.assertEqual(c.xcode_version, "27.2")
        self.assertEqual(len(logs), 1, "one summary line, not one per row")
        self.assertIn("27.9", logs[0])

    def test_a_non_apple_or_plain_http_url_is_rejected(self):
        for url in ("http://download.developer.apple.com/Developer_Tools/Xcode_27.9/Xcode_27.9.xip",
                    "https://evil.example/Xcode_27.9.xip",
                    "https://download.developer.apple.com.evil.example/Xcode_27.9.xip",
                    "https://download.developer.apple.com/Developer_Tools/Xcode_27.9/Xcode_27.9.dmg",
                    "https://user@download.developer.apple.com/x.xip"):
            logs = []
            rows = [row("27.9", "27I1", {"release": True}, url=url)] + list(ROWS)
            self.assertEqual(detect(rows, pinned="27.2", log=logs.append), None, url)
            self.assertTrue(any("27.9" in m for m in logs), url)

    def test_an_existing_pr_gives_nothing(self):
        asked = []

        def has_pr(ref):
            asked.append(ref)
            return True

        self.assertIsNone(detect(pinned="27.0", has_pr=has_pr))
        self.assertEqual(asked, ["27.2"])

    def test_a_schema_with_no_usable_rows_raises(self):
        for rows in ([], {}, None, "x", [{"name": "Xcode"}], ["x"]):
            with self.assertRaises(D.DetectError, msg=repr(rows)):
                detect(rows)

    def test_the_error_names_the_fixture_date_so_a_schema_change_is_traceable(self):
        with self.assertRaisesRegex(D.DetectError, FIXTURE["capturedAt"]):
            detect([])

    def test_force_version_picks_that_release_regardless_of_pin_and_pr(self):
        c = detect(pinned="27.2", has_pr=lambda _r: True, version="27.2")
        self.assertEqual((c.xcode_version, c.xcode_build, c.ref), ("27.2", "27B52", "27.2"))
        with self.assertRaisesRegex(D.DetectError, "27.9"):
            detect(version="27.9")

    def test_the_json_is_the_four_fields_plus_the_branch_ref(self):
        c = detect(pinned="27.0")
        self.assertEqual(json.loads(D.to_json(c)), {
            "xcodeVersion": "27.2", "xcodeBuild": "27B52", "sdkVersion": "27.2", "ref": "27.2",
            "url": f"{APPLE}/Xcode_27.2/Xcode_27.2.xip"})
        self.assertEqual(D.to_json(None), "{}")

    def test_cli_prints_the_candidate_or_an_empty_object_and_exits_zero(self):
        raw = json.dumps(ROWS).encode()
        for argv, want in ((["--pinned-sdk-version", "27.0"], "27.2"), (["--pinned-sdk-version", "27.2"], None)):
            out = io.StringIO()
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
                code = D.main(argv, fetch=lambda: raw, has_pr=lambda _r: False)
            self.assertEqual(code, 0)
            self.assertEqual(json.loads(out.getvalue()).get("xcodeVersion"), want)

    def test_cli_reads_the_pinned_build_so_an_rc_pin_upgrades_to_its_final(self):
        raw = json.dumps([row("27.3", "27C50", {"release": True}), row("27.3", "27C47", {"rc": 1})]).encode()
        for build, want in (("27C47", "27.3"), ("27C50", None)):
            out = io.StringIO()
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
                D.main(["--pinned-sdk-version", "27.3", "--pinned-build", build], fetch=lambda: raw,
                       has_pr=lambda _r: False)
            self.assertEqual(json.loads(out.getvalue()).get("xcodeVersion"), want)

    def test_the_default_pin_is_the_newest_entry_of_the_catalog_list(self):
        import tempfile
        import pins
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "SDKCatalog.swift"
            path.write_text(pins.DEFAULT_FILE.read_text())
            pins.add_pin(path, "27.3", "b" * 64, "iphoneos-27.3")
            pins.add_pin(path, "26.4", "c" * 64, "iphoneos-26.4")
            self.assertEqual(D.default_pin(path).sdk_version, "27.3")

    def test_cli_fails_loudly_on_an_unusable_feed(self):
        err = io.StringIO()
        with contextlib.redirect_stderr(err), contextlib.redirect_stdout(io.StringIO()):
            code = D.main(["--pinned-sdk-version", "27.2"], fetch=lambda: b"[]", has_pr=lambda _r: False)
        self.assertEqual(code, 1)
        self.assertIn("xcodereleases", err.getvalue())

    def test_the_input_rows_are_not_modified(self):
        before = copy.deepcopy(ROWS)
        detect(pinned="27.0")
        self.assertEqual(ROWS, before)


if __name__ == "__main__":
    unittest.main()
