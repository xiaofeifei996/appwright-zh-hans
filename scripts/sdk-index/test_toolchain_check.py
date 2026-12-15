"""Tests for toolchain_check.py: is the SDK's compiler newer than the app's pinned one?"""
import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import toolchain_check as T  # noqa: E402

FIX = Path(__file__).resolve().parent / "fixtures" / "toolchain"
REPO = Path(__file__).resolve().parents[2]
REAL_BUILD_ARGS = REPO / "host/EditRunKit/Sources/EditRunKit/BuildArgs.swift"
RELPATH = "usr/lib/swift/Swift.swiftmodule/arm64e-apple-ios.swiftinterface"


class ParseTests(unittest.TestCase):
    def test_reads_the_pinned_version_from_the_real_build_args(self):
        self.assertRegex(T.pinned_version(REAL_BUILD_ARGS.read_text()), r"^swiftlang-\d+(\.\d+)+$")

    def test_pinned_version_missing_raises(self):
        with self.assertRaises(T.ToolchainError):
            T.pinned_version("let x = 1")

    def test_reads_the_interface_header(self):
        self.assertEqual(T.interface_version((FIX / "Swift-newer.swiftinterface").read_text()), "swiftlang-6.5.0.2.4")

    def test_interface_without_header_is_none(self):
        self.assertIsNone(T.interface_version("// swift-interface-format-version: 1.0\n"))

    def test_versions_compare_numerically_not_textually(self):
        self.assertGreater(T.version_key("swiftlang-6.10.0.1.1"), T.version_key("swiftlang-6.9.9.9.9"))
        self.assertGreater(T.version_key("swiftlang-6.5.0.2.4"), T.version_key("swiftlang-6.4.2.1.9"))
        self.assertEqual(T.version_key("swiftlang-6.4.2.1.9"), T.version_key("swiftlang-6.4.2.1.9"))


class CheckTests(unittest.TestCase):
    def sdk(self, fixture):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        dest = Path(tmp.name) / RELPATH
        dest.parent.mkdir(parents=True)
        if fixture:
            shutil.copy(FIX / fixture, dest)
        return Path(tmp.name)

    def check(self, fixture):
        return T.check(self.sdk(fixture), (FIX / "BuildArgs.swift").read_text())

    def test_newer_sdk_compiler_is_flagged(self):
        r = self.check("Swift-newer.swiftinterface")
        self.assertEqual((r["status"], r["sdkCompiler"], r["appCompiler"]),
                         ("newer", "swiftlang-6.5.0.2.4", "swiftlang-6.4.2.1.9"))

    def test_equal_and_older_are_ok(self):
        self.assertEqual(self.check("Swift-same.swiftinterface")["status"], "ok")
        self.assertEqual(self.check("Swift-older.swiftinterface")["status"], "ok")

    def test_the_newest_across_interfaces_wins(self):
        sdk = self.sdk("Swift-older.swiftinterface")
        other = sdk / "usr/lib/swift/Foundation.swiftmodule/arm64e-apple-ios.swiftinterface"
        other.parent.mkdir(parents=True)
        shutil.copy(FIX / "Swift-newer.swiftinterface", other)
        self.assertEqual(T.check(sdk, (FIX / "BuildArgs.swift").read_text())["status"], "newer")

    def test_undeterminable_is_unknown_with_a_reason(self):
        for sdk in (self.sdk(None), Path("/nonexistent-sdk")):
            r = T.check(sdk, (FIX / "BuildArgs.swift").read_text())
            self.assertEqual(r["status"], "unknown")
            self.assertTrue(r["reason"])

    def test_unparseable_build_args_is_unknown(self):
        self.assertEqual(T.check(self.sdk("Swift-newer.swiftinterface"), "nothing")["status"], "unknown")

    def test_cli_writes_json(self):
        out = Path(tempfile.mkdtemp()) / "t.json"
        self.addCleanup(shutil.rmtree, out.parent)
        T.main(["--sdk-dir", str(self.sdk("Swift-newer.swiftinterface")), "--build-args", str(FIX / "BuildArgs.swift"),
                "--out", str(out)])
        self.assertEqual(json.loads(out.read_text())["status"], "newer")

    def run_cli(self, *extra):
        out = Path(tempfile.mkdtemp()) / "t.json"
        self.addCleanup(shutil.rmtree, out.parent)
        T.main(["--sdk-dir", str(self.sdk("Swift-same.swiftinterface")), "--build-args", str(FIX / "BuildArgs.swift"),
                "--out", str(out), *extra])
        return json.loads(out.read_text())

    def test_the_report_says_the_app_compiler_verified_only_when_told_so(self):
        r = self.run_cli("--verifier", "app")
        self.assertEqual((r["verifier"], r["verifierReason"]), ("app", ""))

    def test_the_report_defaults_to_the_kit_being_unavailable(self):
        r = self.run_cli()
        self.assertEqual(r["verifier"], "unavailable")
        self.assertTrue(r["verifierReason"])

    def test_an_unavailable_verifier_carries_its_reason_and_the_comparison_still_runs(self):
        r = self.run_cli("--verifier", "unavailable", "--verifier-reason", "hash mismatch")
        self.assertEqual((r["verifier"], r["verifierReason"], r["status"]), ("unavailable", "hash mismatch", "ok"))

    def test_an_unknown_comparison_still_records_the_verifier(self):
        r = T.check(Path("/nonexistent-sdk"), "", verifier="app")
        self.assertEqual((r["status"], r["verifier"]), ("unknown", "app"))


if __name__ == "__main__":
    unittest.main()
