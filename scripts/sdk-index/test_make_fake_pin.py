"""Tests for make_fake_pin.py: the Debug-only second catalog entry's index.

Run: python3 -I -m unittest discover -s scripts/sdk-index
"""
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
SCRIPT = HERE / "make_fake_pin.py"
SOURCE = {"format": 1, "sdkName": "iphoneos", "sdkVersion": "27.2", "xip": {"url": "u"}, "entries": [{"p": "a"}, {"p": "b"}]}


class MakeFakePinTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        self.src = self.dir / "iphoneos-27.2.json"
        self.src.write_text(json.dumps(SOURCE))

    def run_script(self, *extra):
        return subprocess.run([sys.executable, "-I", str(SCRIPT), str(self.src), str(self.dir / "fake.json"), *extra],
                              capture_output=True, text=True)

    def test_rewrites_only_the_version(self):
        self.assertEqual(self.run_script("27.1").returncode, 0)
        out = json.loads((self.dir / "fake.json").read_text())
        self.assertEqual(out["sdkVersion"], "27.1")
        self.assertEqual({k: v for k, v in out.items() if k != "sdkVersion"},
                         {k: v for k, v in SOURCE.items() if k != "sdkVersion"})

    def test_leaves_the_source_alone(self):
        self.run_script("27.1")
        self.assertEqual(json.loads(self.src.read_text()), SOURCE)

    def test_refuses_the_source_version(self):
        result = self.run_script("27.2")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.dir / "fake.json").exists())

    def test_refuses_a_missing_source(self):
        self.src.unlink()
        self.assertNotEqual(self.run_script("27.1").returncode, 0)


if __name__ == "__main__":
    unittest.main()
