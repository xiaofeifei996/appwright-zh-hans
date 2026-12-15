import importlib.util
import tempfile
import unittest
from pathlib import Path

SPEC = importlib.util.spec_from_file_location(
    "check_overlay_pairs", Path(__file__).resolve().parents[1] / "check-overlay-pairs.py")
cop = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(cop)

FW = "System/Library/Frameworks"


def put(root: Path, rel: str) -> None:
    f = root / rel
    f.parent.mkdir(parents=True, exist_ok=True)
    f.write_text("x")


class OverlayPairs(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.slice = Path(self.tmp.name)
        put(self.slice, f"{FW}/AVKit.framework/Modules/AVKit.swiftmodule/a.swiftinterface")
        put(self.slice, f"{FW}/AVKit.framework/Modules/AVKit.swiftcrossimport/SwiftUI.swiftoverlay")
        put(self.slice, f"{FW}/SwiftUI.framework/Modules/SwiftUI.swiftmodule/a.swiftinterface")
        put(self.slice, f"{FW}/CoreLocation.framework/Modules/module.modulemap")
        put(self.slice, f"{FW}/CoreLocation.framework/Modules/CoreLocation.swiftcrossimport/SwiftUI.swiftoverlay")
        put(self.slice, f"{FW}/AVKit.framework/Modules/AVKit.swiftcrossimport/Absent.swiftoverlay")

    def tearDown(self):
        self.tmp.cleanup()

    def test_every_overlay_file_is_a_pair_of_its_directory_module_and_its_file_name(self):
        pairs = {(x, y) for x, y, _ in cop.overlay_pairs(self.slice)}
        self.assertEqual(pairs, {("AVKit", "SwiftUI"), ("CoreLocation", "SwiftUI"), ("AVKit", "Absent")})

    def test_a_pair_is_checkable_when_both_modules_can_be_imported_from_the_slice(self):
        self.assertTrue(cop.importable(self.slice, "AVKit"))
        self.assertTrue(cop.importable(self.slice, "CoreLocation"))  # modulemap only
        self.assertFalse(cop.importable(self.slice, "Absent"))

    def test_pairs_with_a_module_missing_from_the_slice_are_skipped_not_failed(self):
        checkable, skipped = cop.split_checkable(self.slice, cop.overlay_pairs(self.slice))
        self.assertEqual({(x, y) for x, y, _ in checkable}, {("AVKit", "SwiftUI"), ("CoreLocation", "SwiftUI")})
        self.assertEqual({(x, y) for x, y, _ in skipped}, {("AVKit", "Absent")})


if __name__ == "__main__":
    unittest.main()
