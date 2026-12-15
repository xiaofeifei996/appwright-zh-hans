import importlib.util
import pathlib
import plistlib
import unittest

SPEC = importlib.util.spec_from_file_location(
    "make_source", pathlib.Path(__file__).resolve().parents[1] / "make_source.py")
ms = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(ms)


def entry(build, version=None, **kw):
    return {"version": version or f"0.{build}", "buildVersion": str(build),
            "date": "2026-12-05T00:00:00Z", "localizedDescription": "n",
            "downloadURL": f"https://x/{build}.ipa", "size": 1, "minOSVersion": "17.0", **kw}


class EntitlementUnion(unittest.TestCase):
    def test_unions_across_bundles_and_drops_identity_keys(self):
        app = {"application-identifier": "T.a", "com.apple.developer.team-identifier": "T",
               "com.apple.developer.kernel.increased-memory-limit": True}
        appex = {"application-identifier": "T.b", "get-task-allow": True,
                 "com.apple.developer.kernel.increased-memory-limit": True}
        self.assertEqual(
            ms.union_entitlements([app, appex]),
            ["com.apple.developer.kernel.increased-memory-limit", "get-task-allow"])

    def test_empty_when_no_entitlements(self):
        self.assertEqual(ms.union_entitlements([{}]), [])


class PrivacyUnion(unittest.TestCase):
    def test_keeps_only_usage_descriptions_across_plists(self):
        a = {"NSCameraUsageDescription": "cam", "CFBundleName": "x"}
        b = {"NSCameraUsageDescription": "cam", "NSMicrophoneUsageDescription": "mic"}
        self.assertEqual(ms.union_privacy([a, b]),
                         {"NSCameraUsageDescription": "cam", "NSMicrophoneUsageDescription": "mic"})

    def test_conflicting_strings_keep_first_seen(self):
        self.assertEqual(ms.union_privacy([{"NSCameraUsageDescription": "a"},
                                           {"NSCameraUsageDescription": "b"}]),
                         {"NSCameraUsageDescription": "a"})


class HostPlistPrivacy(unittest.TestCase):
    def test_the_local_network_prompt_text_reaches_app_permissions_from_the_real_plists(self):
        host = pathlib.Path(__file__).resolve().parents[3] / "host"
        plists = [plistlib.loads((host / name).read_bytes()) for name in ("Info.plist", "LiveProcess/Info.plist")]
        privacy = ms.union_privacy(plists)
        self.assertIn("NSLocalNetworkUsageDescription", privacy)
        for plist in plists:
            self.assertIn("NSLocalNetworkUsageDescription", plist)


class Merge(unittest.TestCase):
    def test_prepends_newer_build(self):
        merged = ms.merge_versions([entry(2), entry(1)], entry(3))
        self.assertEqual([v["buildVersion"] for v in merged], ["3", "2", "1"])

    def test_same_build_replaces_in_place(self):
        merged = ms.merge_versions([entry(2), entry(1)], entry(2, downloadURL="new"))
        self.assertEqual([v["buildVersion"] for v in merged], ["2", "1"])
        self.assertEqual(merged[0]["downloadURL"], "new")

    def test_rejects_build_lower_than_newest(self):
        with self.assertRaises(ms.SourceError):
            ms.merge_versions([entry(5)], entry(4))

    def test_rejects_replacing_a_non_newest_build(self):
        with self.assertRaises(ms.SourceError):
            ms.merge_versions([entry(5), entry(4)], entry(4))

    def test_does_not_mutate_input(self):
        hist = [entry(1)]
        ms.merge_versions(hist, entry(2))
        self.assertEqual(len(hist), 1)

    def test_empty_history(self):
        self.assertEqual(len(ms.merge_versions([], entry(1))), 1)


class SourceDoc(unittest.TestCase):
    def test_build_source_shape(self):
        src = ms.build_source("https://h/p", "Name", "com.x", [entry(2), entry(1)],
                              ["e"], {"NSCameraUsageDescription": "c"})
        app = src["apps"][0]
        self.assertEqual(src["identifier"], "studio.blackpaw.source")
        self.assertEqual(src["website"], "https://apps.blackpaw.studio")
        self.assertEqual(src["sourceURL"], "https://h/p/source.json")
        self.assertTrue(src["description"])
        self.assertEqual(len(src["news"]), 1)
        self.assertEqual(src["news"][0]["appID"], "com.x")
        self.assertEqual(src["news"][0]["title"], "Name is open source")
        self.assertNotIn("screenshots", app)
        self.assertEqual(app["bundleIdentifier"], "com.x")
        self.assertEqual(app["developerName"], "Blackpaw Studio")
        self.assertEqual(app["category"], "developer")
        self.assertEqual(app["subtitle"], "Build SwiftUI apps on your iPhone")
        self.assertTrue(app["localizedDescription"].startswith("Name builds SwiftUI apps on your iPhone"))
        self.assertIn("AGPL-3.0", app["localizedDescription"])
        self.assertEqual(app["iconURL"], "https://h/p/icon.png")
        self.assertEqual(app["appPermissions"],
                         {"entitlements": ["e"], "privacy": {"NSCameraUsageDescription": "c"}})
        self.assertEqual(app["versions"][0]["buildVersion"], "2")


class Prune(unittest.TestCase):
    def test_keeps_the_newest_n(self):
        pruned = ms.prune_versions([entry(5), entry(4), entry(3)], 2)
        self.assertEqual([v["buildVersion"] for v in pruned], ["5", "4"])

    def test_fewer_versions_than_the_limit_are_all_kept(self):
        self.assertEqual(len(ms.prune_versions([entry(1)], 5)), 1)

    def test_rejects_a_limit_below_one(self):
        with self.assertRaises(ms.SourceError):
            ms.prune_versions([entry(1)], 0)


def png_bytes(width, height):
    import struct
    return (b"\x89PNG\r\n\x1a\n" + struct.pack(">I", 13) + b"IHDR" + struct.pack(">II", width, height)
            + b"\x08\x06\x00\x00\x00")


class Screenshots(unittest.TestCase):
    def test_lists_pngs_in_name_order_with_their_sizes_under_the_base(self):
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            pathlib.Path(d, "02-b.png").write_bytes(png_bytes(1206, 2622))
            pathlib.Path(d, "01-a.png").write_bytes(png_bytes(1206, 2622))
            pathlib.Path(d, "notes.txt").write_text("ignored")
            shots = ms.screenshot_entries(d, "https://h/shots/")
        self.assertEqual(shots, [{"imageURL": "https://h/shots/01-a.png", "width": 1206, "height": 2622},
                                 {"imageURL": "https://h/shots/02-b.png", "width": 1206, "height": 2622}])

    def test_a_missing_directory_means_no_screenshots(self):
        self.assertEqual(ms.screenshot_entries("/nonexistent-dir", "https://h"), [])

    def test_a_non_png_file_is_rejected(self):
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            pathlib.Path(d, "a.png").write_bytes(b"not a png at all, just text, long enough")
            with self.assertRaises(ms.SourceError):
                ms.screenshot_entries(d, "https://h")

    def test_the_source_carries_them_on_the_app(self):
        shot = {"imageURL": "https://h/a.png", "width": 1, "height": 2}
        src = ms.build_source("https://h/p", "N", "com.x", [entry(1)], [], {}, screenshots=[shot])
        self.assertEqual(src["apps"][0]["screenshots"], [shot])

    def test_the_committed_screenshots_are_all_valid_pngs(self):
        folder = pathlib.Path(__file__).resolve().parents[3] / "site" / "screenshots"
        self.assertTrue(ms.screenshot_entries(folder, "https://h"))


BASE = "https://pub-x.r2.dev/s3cretprefix"


class RelativeHistory(unittest.TestCase):
    def test_new_entry_stores_a_relative_object_path(self):
        e = ms.new_entry({"version": "0.1", "build": "1", "min_os": "17.0"}, "n", "A-0.1-1.ipa", 5, "t")
        self.assertEqual(e["downloadURL"], "ipa/A-0.1-1.ipa")

    def test_source_expands_relative_paths_with_the_base(self):
        src = ms.build_source(BASE + "/", "N", "com.x", [entry(1, downloadURL="ipa/a.ipa")], [], {})
        self.assertEqual(src["apps"][0]["versions"][0]["downloadURL"], BASE + "/ipa/a.ipa")

    def test_history_written_by_main_never_contains_the_base(self):
        import os, tempfile
        info = {"name": "N", "bundle_id": "com.x", "version": "0.1", "build": "1", "min_os": "17.0",
                "entitlements": ["e"], "privacy": {}}
        with tempfile.TemporaryDirectory() as d:
            ipa = pathlib.Path(d, "A-0.1-1.ipa"); ipa.write_bytes(b"x")
            hist = pathlib.Path(d, "versions.json"); hist.write_text("[]")
            out = pathlib.Path(d, "source.json")
            ms.inspect_ipa = lambda _p: info
            os.environ["SIDELOAD_PUBLIC_BASE"] = BASE
            ms.main(["--ipa", str(ipa), "--notes", "n", "--history", str(hist), "--out-source", str(out)])
            self.assertNotIn("s3cretprefix", hist.read_text())
            self.assertIn(BASE + "/ipa/A-0.1-1.ipa", out.read_text())

    def test_main_prunes_history_and_source_to_max_versions(self):
        import json, os, tempfile
        info = {"name": "N", "bundle_id": "com.x", "version": "0.4", "build": "4", "min_os": "17.0",
                "entitlements": [], "privacy": {}}
        with tempfile.TemporaryDirectory() as d:
            ipa = pathlib.Path(d, "A-0.4-4.ipa"); ipa.write_bytes(b"x")
            hist = pathlib.Path(d, "versions.json")
            hist.write_text(json.dumps([entry(3, downloadURL="ipa/3.ipa"), entry(2, downloadURL="ipa/2.ipa")]))
            out = pathlib.Path(d, "source.json")
            ms.inspect_ipa = lambda _p: info
            os.environ["SIDELOAD_PUBLIC_BASE"] = BASE
            ms.main(["--ipa", str(ipa), "--notes", "n", "--history", str(hist), "--out-source", str(out),
                     "--max-versions", "2", "--screenshots-dir", str(pathlib.Path(d, "none"))])
            self.assertEqual([v["buildVersion"] for v in json.loads(hist.read_text())], ["4", "3"])
            versions = json.loads(out.read_text())["apps"][0]["versions"]
            self.assertEqual([v["buildVersion"] for v in versions], ["4", "3"])

    def test_source_url_downloads_icon_and_screenshots_share_the_one_base(self):
        import json, os, tempfile
        base = "https://apps.blackpaw.studio"
        info = {"name": "N", "bundle_id": "com.x", "version": "0.1", "build": "1", "min_os": "17.0",
                "entitlements": [], "privacy": {}}
        with tempfile.TemporaryDirectory() as d:
            ipa = pathlib.Path(d, "A-0.1-1.ipa"); ipa.write_bytes(b"x")
            hist = pathlib.Path(d, "versions.json"); hist.write_text("[]")
            shots = pathlib.Path(d, "shots"); shots.mkdir()
            (shots / "a.png").write_bytes(png_bytes(10, 20))
            out = pathlib.Path(d, "source.json")
            ms.inspect_ipa = lambda _p: info
            os.environ["SIDELOAD_PUBLIC_BASE"] = base
            os.environ.pop("SIDELOAD_WEBSITE", None)
            ms.main(["--ipa", str(ipa), "--notes", "n", "--history", str(hist), "--out-source", str(out),
                     "--screenshots-dir", str(shots)])
            src = json.loads(out.read_text())
        app = src["apps"][0]
        self.assertEqual(src["sourceURL"], base + "/source.json")
        self.assertEqual(src["iconURL"], base + "/icon.png")
        self.assertEqual(app["versions"][0]["downloadURL"], base + "/ipa/A-0.1-1.ipa")
        self.assertEqual(app["screenshots"][0]["imageURL"], base + "/screenshots/a.png")

    def test_website_is_a_plain_metadata_field_that_the_environment_can_set(self):
        import json, os, tempfile
        info = {"name": "N", "bundle_id": "com.x", "version": "0.1", "build": "1", "min_os": "17.0",
                "entitlements": [], "privacy": {}}
        with tempfile.TemporaryDirectory() as d:
            ipa = pathlib.Path(d, "A-0.1-1.ipa"); ipa.write_bytes(b"x")
            hist = pathlib.Path(d, "versions.json"); hist.write_text("[]")
            out = pathlib.Path(d, "source.json")
            ms.inspect_ipa = lambda _p: info
            os.environ["SIDELOAD_PUBLIC_BASE"] = BASE
            os.environ["SIDELOAD_WEBSITE"] = "https://example.test/"
            try:
                ms.main(["--ipa", str(ipa), "--notes", "n", "--history", str(hist), "--out-source", str(out),
                         "--screenshots-dir", str(pathlib.Path(d, "none"))])
            finally:
                del os.environ["SIDELOAD_WEBSITE"]
            src = json.loads(out.read_text())
        self.assertEqual(src["website"], "https://example.test")
        self.assertTrue(src["sourceURL"].startswith(BASE))

    def test_base_is_required_in_the_environment(self):
        import os
        os.environ.pop("SIDELOAD_PUBLIC_BASE", None)
        with self.assertRaises(ms.SourceError):
            ms.main(["--ipa", "x", "--notes", "n", "--history", "h", "--out-source", "o"])


class CodesignFailure(unittest.TestCase):
    class R:
        def __init__(self, rc, out=b"", err=b""):
            self.returncode, self.stdout, self.stderr = rc, out, err

    def test_nonzero_exit_raises(self):
        with self.assertRaises(ms.SourceError):
            ms._signed_entitlements(pathlib.Path("/x.app"), run=lambda *a, **k: self.R(1, b"", b"not signed"))

    def test_success_with_no_output_is_no_entitlements(self):
        self.assertEqual(ms._signed_entitlements(pathlib.Path("/x.app"), run=lambda *a, **k: self.R(0)), {})

    def test_success_parses_the_plist(self):
        out = plistlib.dumps({"get-task-allow": True})
        self.assertEqual(ms._signed_entitlements(pathlib.Path("/x.app"), run=lambda *a, **k: self.R(0, out)),
                         {"get-task-allow": True})


class PlistConsistency(unittest.TestCase):
    def test_version_mismatch_between_bundles_is_rejected(self):
        a = plistlib.dumps({"CFBundleShortVersionString": "0.1", "CFBundleVersion": "1"})
        b = plistlib.dumps({"CFBundleShortVersionString": "0.1", "CFBundleVersion": "2"})
        with self.assertRaises(ms.SourceError):
            ms.check_versions_match([plistlib.loads(a), plistlib.loads(b)])

    def test_matching_versions_return_pair(self):
        p = {"CFBundleShortVersionString": "0.1", "CFBundleVersion": "1"}
        self.assertEqual(ms.check_versions_match([p, dict(p)]), ("0.1", "1"))


class SourceChannelName(unittest.TestCase):
    def test_the_public_source_keeps_the_studio_name(self):
        src = ms.build_source(ms.PUBLIC_BASE, "N", "com.x", [entry(1)], [], {})
        self.assertEqual(src["name"], "Blackpaw Studio")

    def test_any_other_base_is_named_as_the_dev_source(self):
        src = ms.build_source("https://pub-x.r2.dev/secret", "N", "com.x", [entry(1)], [], {})
        self.assertEqual(src["name"], "Blackpaw Studio (Dev)")
        self.assertIn("test builds", src["subtitle"].lower())

    def test_both_channels_keep_the_same_identifier(self):
        public = ms.build_source(ms.PUBLIC_BASE, "N", "com.x", [entry(1)], [], {})
        dev = ms.build_source("https://pub-x.r2.dev/secret", "N", "com.x", [entry(1)], [], {})
        self.assertEqual(public["identifier"], dev["identifier"])


if __name__ == "__main__":
    unittest.main()
