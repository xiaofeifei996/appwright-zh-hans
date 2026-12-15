"""The --zip mode: the index's files from the user's own SDK, verified, in one deflated zip."""
import hashlib
import importlib.util
import json
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("make_sdk_slice", SCRIPTS / "make-sdk-slice.py")
mss = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(mss)
sys.path.insert(0, str(SCRIPTS / "sdk-index"))
import xip_synth as S  # noqa: E402

FIXTURE = SCRIPTS.parent / "host/EditRunKit/Tests/EditRunKitTests/Fixtures/SDKIndex/sample-index.json"


class SliceZip(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.sdk = self.root / "iPhoneOS.sdk"
        # An untransformed .tbd, as in Xcode: the zip must hold the transformed text.
        S.write_sample_slice(self.sdk, lambda text: text)
        self.index = json.loads(FIXTURE.read_text())
        self.out = self.root / "slice.zip"

    def tearDown(self):
        self.tmp.cleanup()

    def test_zip_holds_exactly_the_index_files_with_matching_hashes(self):
        mss.write_slice_zip(self.sdk, self.index, self.out)
        files = {e["path"]: e["sha256"] for e in self.index["entries"] if e["kind"] == "file"}
        with zipfile.ZipFile(self.out) as z:
            self.assertEqual(sorted(z.namelist()), sorted(files))
            for info in z.infolist():
                self.assertEqual(info.compress_type, zipfile.ZIP_DEFLATED)
                self.assertEqual(hashlib.sha256(z.read(info)).hexdigest(), files[info.filename], info.filename)

    def test_a_file_from_another_xcode_fails_and_leaves_no_zip(self):
        (self.sdk / "usr/lib/data.bin").write_bytes(b"different")
        with self.assertRaises(mss.SliceMismatch) as caught:
            mss.write_slice_zip(self.sdk, self.index, self.out)
        self.assertIn("usr/lib/data.bin", str(caught.exception))
        self.assertFalse(self.out.exists())

    def test_a_missing_file_fails(self):
        (self.sdk / "usr/lib/swift/Foo.swiftmodule").unlink()
        with self.assertRaises(mss.SliceMismatch):
            mss.write_slice_zip(self.sdk, self.index, self.out)


if __name__ == "__main__":
    unittest.main()
