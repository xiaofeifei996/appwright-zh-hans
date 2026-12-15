import importlib.util
import tempfile
import unittest
from pathlib import Path

SPEC = importlib.util.spec_from_file_location(
    "make_sdk_slice", Path(__file__).resolve().parents[1] / "make-sdk-slice.py")
mss = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(mss)

FW = "System/Library/Frameworks"


def overlay(module: str) -> str:
    return f"---\nversion: 1\nmodules:\n  - name: {module}\n"


def put(root: Path, rel: str, text: str = "x") -> None:
    f = root / rel
    f.parent.mkdir(parents=True, exist_ok=True)
    f.write_text(text)


class CrossImportClosure(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.sdk = Path(self.tmp.name)
        # AVKit: interface traced, overlay module traced too.
        put(self.sdk, f"{FW}/AVKit.framework/Modules/AVKit.swiftmodule/a.swiftinterface")
        put(self.sdk, f"{FW}/AVKit.framework/Modules/AVKit.swiftcrossimport/SwiftUI.swiftoverlay", overlay("_AVKit_SwiftUI"))
        self.avkit_interface = f"{FW}/AVKit.framework/Modules/AVKit.swiftmodule/a.swiftinterface"
        self.avkit_overlay = f"{FW}/_AVKit_SwiftUI.framework/Modules/_AVKit_SwiftUI.swiftmodule/a.swiftinterface"

    def tearDown(self):
        self.tmp.cleanup()

    def cross(self, rels: set[str]) -> set[str]:
        return mss.crossimport_closure(self.sdk, rels)

    def test_overlay_of_a_traced_framework_is_copied_when_its_module_is_in_the_slice(self):
        found = self.cross({self.avkit_interface, self.avkit_overlay})
        self.assertIn(f"{FW}/AVKit.framework/Modules/AVKit.swiftcrossimport/SwiftUI.swiftoverlay", found)

    def test_overlay_whose_declared_module_is_not_in_the_slice_is_left_out(self):
        # With cross-imports enabled the compiler would try to load _AVKit_SwiftUI and fail: "no such module".
        self.assertEqual(self.cross({self.avkit_interface}), set())

    def test_each_overlay_file_is_judged_on_its_own_declared_modules(self):
        base = f"{FW}/AVKit.framework/Modules/AVKit.swiftcrossimport"
        put(self.sdk, f"{base}/CoreData.swiftoverlay", overlay("_AVKit_CoreData"))
        found = self.cross({self.avkit_interface, self.avkit_overlay})
        self.assertIn(f"{base}/SwiftUI.swiftoverlay", found)
        self.assertNotIn(f"{base}/CoreData.swiftoverlay", found)

    def test_an_overlay_declaring_several_modules_needs_all_of_them(self):
        base = f"{FW}/AVKit.framework/Modules/AVKit.swiftcrossimport"
        put(self.sdk, f"{base}/Multi.swiftoverlay", overlay("_AVKit_SwiftUI") + "  - name: _AVKit_Missing\n")
        found = self.cross({self.avkit_interface, self.avkit_overlay})
        self.assertNotIn(f"{base}/Multi.swiftoverlay", found)

    def test_runtime_overlay_modules_under_usr_lib_swift_count_as_present(self):
        put(self.sdk, "usr/lib/swift/Foo.swiftmodule/a.swiftinterface")
        put(self.sdk, "usr/lib/swift/Foo.swiftcrossimport/SwiftUI.swiftoverlay", overlay("_Foo_SwiftUI"))
        rels = {"usr/lib/swift/Foo.swiftmodule/a.swiftinterface", "usr/lib/swift/_Foo_SwiftUI.swiftmodule/a.swiftinterface"}
        self.assertIn("usr/lib/swift/Foo.swiftcrossimport/SwiftUI.swiftoverlay", self.cross(rels))

    def test_a_modulemap_only_framework_still_gets_its_overlay(self):
        # CoreLocation ships Modules/module.modulemap and no .swiftmodule directory.
        base = f"{FW}/CoreLocation.framework/Modules"
        put(self.sdk, f"{base}/module.modulemap")
        put(self.sdk, f"{base}/CoreLocation.swiftcrossimport/SwiftUI.swiftoverlay", overlay("_CoreLocation_SwiftUI"))
        rels = {f"{base}/module.modulemap", f"{FW}/_CoreLocation_SwiftUI.framework/Modules/_CoreLocation_SwiftUI.swiftmodule/a.swiftinterface"}
        self.assertIn(f"{base}/CoreLocation.swiftcrossimport/SwiftUI.swiftoverlay", self.cross(rels))

    def test_frameworks_that_were_not_traced_add_nothing(self):
        put(self.sdk, f"{FW}/Vision.framework/Modules/Vision.swiftmodule/a.swiftinterface")
        self.assertEqual(self.cross({f"{FW}/Vision.framework/Modules/Vision.swiftmodule/a.swiftinterface"}), set())


if __name__ == "__main__":
    unittest.main()
