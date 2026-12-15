"""Tests for pins.py: the one reader/writer of the SDK pins in SDKCatalog.swift.

Run: python3 -I -m unittest discover -s scripts/sdk-index
"""
import contextlib
import hashlib
import io
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import pins as P  # noqa: E402

HERE = Path(__file__).resolve().parent
REAL = HERE.parents[1] / "host/EditRunKit/Sources/EditRunKit/SDK/Index/SDKCatalog.swift"
HEX_A, HEX_B, HEX_C = "a" * 64, "b" * 64, "c" * 64

CATALOG_TAIL = '''    /// Swift Testing for the same SDK.
    public static let testing = Pin(sdkName: "iphoneos", sdkVersion: "27.2",
                                    indexSHA256: "%s",
                                    resourceName: "iphoneos-27.2-testing")
}
''' % HEX_B

ENTRY_272 = '''        Pin(sdkName: "iphoneos", sdkVersion: "27.2",
            indexSHA256: "%s",
            resourceName: "iphoneos-27.2"),
''' % HEX_A
HEAD = "public enum SDKCatalog {\n    public static let iphoneos: [Pin] = [\n"
WITH_TESTING = HEAD + ENTRY_272 + "    ]\n" + CATALOG_TAIL
ONLY_SDK = HEAD + ENTRY_272 + "    ]\n}\n"
PIN_272 = P.Pin("iphoneos", "27.2", HEX_A, "iphoneos-27.2")


class PinsTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)

    def copy_of_real(self) -> Path:
        p = self.dir / "SDKCatalog.swift"
        p.write_text(REAL.read_text())
        return p

    def write(self, text: str) -> Path:
        p = self.dir / "SDKCatalog.swift"
        p.write_text(text)
        return p

    def run_cli(self, *argv):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
            code = P.main(list(argv))
        return code, out.getvalue()

    # -- reading

    def test_read_works_on_the_real_file_and_every_pin_matches_its_committed_index(self):
        pins = P.read_pins(self.copy_of_real())
        self.assertTrue(pins["iphoneos"])
        for pin in pins["iphoneos"]:
            self.assertEqual(pin.resource_name, f"iphoneos-{pin.sdk_version}")
            index = (HERE / f"{pin.resource_name}.json").read_bytes()
            self.assertEqual(hashlib.sha256(index).hexdigest(), pin.index_sha256)
        self.assertIn("testing", pins)  # present or absent, never an error

    def test_a_missing_testing_pin_is_absent_not_an_error(self):
        pins = P.read_pins(self.write(ONLY_SDK))
        self.assertIsNone(pins["testing"])
        self.assertEqual(pins["iphoneos"], [PIN_272])

    def test_the_list_is_read_newest_first_by_numeric_version(self):
        entries = "".join(
            f'        Pin(sdkName: "iphoneos", sdkVersion: "{v}", indexSHA256: "{HEX_A}", resourceName: "iphoneos-{v}"),\n'
            for v in ("27.9", "27.10", "26.4"))
        pins = P.read_pins(self.write(HEAD + entries + "    ]\n}\n"))
        self.assertEqual([p.sdk_version for p in pins["iphoneos"]], ["27.10", "27.9", "26.4"])

    # -- add

    def test_add_a_newer_version_goes_first_and_keeps_the_old_entry_untouched(self):
        path = self.write(WITH_TESTING)
        P.add_pin(path, "27.3", HEX_C, "iphoneos-27.3")
        pins = P.read_pins(path)
        self.assertEqual(pins["iphoneos"], [P.Pin("iphoneos", "27.3", HEX_C, "iphoneos-27.3"), PIN_272])
        self.assertIn(ENTRY_272, path.read_text())
        self.assertTrue(path.read_text().endswith(CATALOG_TAIL))  # nothing outside the list moved

    def test_add_sorts_numerically_not_lexically(self):
        path = self.write(WITH_TESTING)
        P.add_pin(path, "27.9", HEX_B, "iphoneos-27.9")
        P.add_pin(path, "27.10", HEX_C, "iphoneos-27.10")
        self.assertEqual([p.sdk_version for p in P.read_pins(path)["iphoneos"]], ["27.10", "27.9", "27.2"])

    def test_add_an_older_version_goes_last(self):
        path = self.write(WITH_TESTING)
        P.add_pin(path, "26.4", HEX_B, "iphoneos-26.4")
        self.assertEqual([p.sdk_version for p in P.read_pins(path)["iphoneos"]], ["27.2", "26.4"])

    def test_add_of_an_existing_version_replaces_its_hash_and_resource_and_adds_nothing(self):
        path = self.write(WITH_TESTING)
        P.add_pin(path, "27.2", HEX_C, "iphoneos-27.2-rc2")
        self.assertEqual(P.read_pins(path)["iphoneos"], [P.Pin("iphoneos", "27.2", HEX_C, "iphoneos-27.2-rc2")])
        self.assertEqual(path.read_text().count("Pin(sdkName"), 2)  # the list entry and the testing pin

    def test_add_works_on_the_real_file_and_leaves_the_existing_pins(self):
        path = self.copy_of_real()
        before = P.read_pins(path)["iphoneos"]
        P.add_pin(path, "99.0", HEX_B, "iphoneos-99.0")
        after = P.read_pins(path)["iphoneos"]
        self.assertEqual(after[0], P.Pin("iphoneos", "99.0", HEX_B, "iphoneos-99.0"))
        self.assertEqual(after[1:], before)

    def test_add_rejects_values_that_could_break_the_swift_literal(self):
        path = self.write(WITH_TESTING)
        for args in (('27.3"; evil', HEX_B, "r"), ("27.3", "short", "r"), ("27.3", HEX_B, 'r"x'), ("27.3", HEX_B, "")):
            with self.assertRaises(P.PinError):
                P.add_pin(path, *args)
        self.assertEqual(path.read_text(), WITH_TESTING)

    def test_an_unparseable_entry_fails_every_command_and_leaves_the_file_untouched(self):
        shapes = [
            WITH_TESTING.replace('sdkName: "iphoneos", sdkVersion: "27.2",', 'sdkVersion: "27.2", sdkName: "iphoneos",', 1),
            WITH_TESTING.replace('resourceName: "iphoneos-27.2"),', 'resourceName: "iphoneos-27.2", extra: 1),', 1),
            WITH_TESTING.replace('"%s"' % HEX_A, '"nothex"', 1),
            WITH_TESTING.replace('"iphoneos-27.2"),', 'name),', 1),
            # an extra, unrecognised Pin( outside the list
            WITH_TESTING.replace("}\n", '    static let other = Pin(sdkName: "x")\n}\n'),
        ]
        for text in shapes:
            path = self.write(text)
            with self.assertRaises(P.PinError):
                P.read_pins(path)
            with self.assertRaises(P.PinError):
                P.add_pin(path, "28.0", HEX_B, "iphoneos-28.0")
            self.assertEqual(path.read_text(), text)

    def test_a_missing_iphoneos_list_is_an_error(self):
        path = self.write("public enum SDKCatalog {\n}\n")
        with self.assertRaises(P.PinError):
            P.add_pin(path, "28.0", HEX_B, "iphoneos-28.0")

    # -- update (the testing pin)

    def test_update_changes_only_the_three_literals_of_the_testing_pin(self):
        path = self.write(WITH_TESTING)
        P.update_pin(path, "testing", "28.0", HEX_C, "iphoneos-28.0-testing")
        pins = P.read_pins(path)
        self.assertEqual(pins["iphoneos"], [PIN_272])
        self.assertEqual(pins["testing"], P.Pin("iphoneos", "28.0", HEX_C, "iphoneos-28.0-testing"))

    def test_update_of_a_missing_testing_pin_fails_instead_of_creating_it(self):
        path = self.write(ONLY_SDK)
        with self.assertRaisesRegex(P.PinError, "testing"):
            P.update_pin(path, "testing", "28.0", HEX_B, "iphoneos-28.0-testing")
        self.assertEqual(path.read_text(), ONLY_SDK)

    def test_update_does_not_touch_the_device_sdk_list(self):
        path = self.write(WITH_TESTING)
        with self.assertRaises(P.PinError):
            P.update_pin(path, "iphoneos", "28.0", HEX_B, "iphoneos-28.0")
        self.assertEqual(path.read_text(), WITH_TESTING)

    # -- CLI

    def test_cli_read_prints_the_newest_iphoneos_field_and_resources_lists_every_entry(self):
        path = self.write(WITH_TESTING)
        self.assertEqual(self.run_cli("add", "--sdk-version", "27.3", "--sha256", HEX_C,
                                      "--resource-name", "iphoneos-27.3", "--file", str(path))[0], 0)
        self.assertEqual(self.run_cli("read", "iphoneos", "resourceName", "--file", str(path)), (0, "iphoneos-27.3\n"))
        self.assertEqual(self.run_cli("read", "iphoneos", "sdkVersion", "--file", str(path)), (0, "27.3\n"))
        self.assertEqual(self.run_cli("resources", "--file", str(path)),
                         (0, "iphoneos-27.3\niphoneos-27.2\niphoneos-27.2-testing\n"))
        only = self.write(ONLY_SDK)
        self.assertEqual(self.run_cli("resources", "--file", str(only)), (0, "iphoneos-27.2\n"))
        self.assertEqual(self.run_cli("read", "testing", "resourceName", "--file", str(only))[0], 1)

    def test_cli_resources_on_the_real_file_names_an_index_that_exists_for_every_entry(self):
        code, out = self.run_cli("resources", "--file", str(self.copy_of_real()))
        self.assertEqual(code, 0)
        names = out.split()
        self.assertEqual(len(names), len(P.read_pins(REAL)["iphoneos"]) + (1 if P.read_pins(REAL)["testing"] else 0))
        for name in names:
            self.assertTrue((HERE / f"{name}.json").exists(), name)

    def test_cli_read_all_prints_the_list(self):
        code, out = self.run_cli("read", "--file", str(self.write(WITH_TESTING)))
        self.assertEqual(code, 0)
        self.assertIn('"iphoneos": [', out)

    def test_cli_resources_fails_when_no_iphoneos_entry_exists(self):
        path = self.write("public enum SDKCatalog {\n    public static let iphoneos: [Pin] = [\n    ]\n}\n")
        self.assertEqual(self.run_cli("resources", "--file", str(path))[0], 1)


if __name__ == "__main__":
    unittest.main()
