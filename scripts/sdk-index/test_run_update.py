"""Tests for run_update.sh's ordering and secret hygiene, with stub stages (no network, no Apple, no git).

The real run_update.sh and notify.sh are copied next to stubs for detect.py, with-apple-cookie and open_pr.py,
and a fake `op` that just runs its command.

Run: python3 -I -m unittest discover -s scripts/sdk-index
"""
import json
import os
import shutil
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
CANDIDATE = {"xcodeVersion": "27.3", "xcodeBuild": "27C47", "sdkVersion": "27.3", "ref": "27.3",
             "url": "https://download.developer.apple.com/Developer_Tools/Xcode_27.3/Xcode_27.3.xip"}


PY = ("import os, sys\n"
      "def log(m):\n    open(os.environ['CALLS_LOG'], 'a').write(m + '\\n')\n")


def script(path: Path, text: str) -> None:
    path.write_text(text)
    path.chmod(path.stat().st_mode | stat.S_IXUSR)


class RunUpdateTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.bin = self.root / "bin"
        self.si = self.root / "scripts/sdk-index"
        self.si.mkdir(parents=True)
        self.bin.mkdir()
        self.log = self.root / "calls.log"
        for name in ("run_update.sh", "notify.sh"):
            shutil.copy(HERE / name, self.si / name)
        script(self.bin / "op", '#!/bin/sh\nwhile [ "$1" != -- ]; do shift; done; shift; exec "$@"\n')
        self.stub_detect({})
        script(self.si / "with-apple-cookie", f'#!/bin/sh\necho "cookie $*" >> {self.log}\n'
                                              'APPLE_DOWNLOAD_COOKIE=secret exec "$@"\n')
        script(self.si / "build_verify.sh", f'#!/bin/sh\necho "build_verify $*" >> {self.log}\n'
                                            f'echo "cookie-in-build=$APPLE_DOWNLOAD_COOKIE" >> {self.log}\n'
                                            'exit "${BUILD_EXIT:-0}"\n')
        script(self.si / "open_pr.py", PY + "log('open_pr ' + ' '.join(sys.argv[1:]))\n"
                                           "log('cookie-in-pr=' + os.environ.get('APPLE_DOWNLOAD_COOKIE', 'unset'))\n")

    def stub_detect(self, result):
        script(self.si / "detect.py", PY + f"log('detect ' + ' '.join(sys.argv[1:]))\nprint({json.dumps(result)!r})\n")

    def run_it(self, *args, env=None):
        full = {"CALLS_LOG": str(self.log), "PATH": f"{self.bin}:/usr/bin:/bin", "HOME": str(self.root), "TMPDIR": str(self.root), **(env or {})}
        return subprocess.run(["bash", str(self.si / "run_update.sh"), *args], env=full, capture_output=True,
                              text=True, cwd=self.root)

    def calls(self):
        return self.log.read_text().splitlines() if self.log.exists() else []

    def test_no_new_release_mints_no_cookie_and_builds_nothing(self):
        r = self.run_it()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse(any(c.startswith(("cookie", "build_verify", "open_pr")) for c in self.calls()))
        self.assertIn("no new release", r.stdout)

    def test_a_release_mints_the_cookie_after_detect_and_only_around_the_build(self):
        self.stub_detect(CANDIDATE)
        r = self.run_it()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        kinds = [c.split()[0] for c in self.calls()]
        self.assertEqual(kinds, ["detect", "cookie", "build_verify", "cookie-in-build=secret", "open_pr",
                                 "cookie-in-pr=unset"])

    def test_a_forced_version_still_detects_first_then_mints(self):
        self.stub_detect(CANDIDATE)
        self.run_it("--version", "27.3", "--dry-run")
        calls = self.calls()
        self.assertIn("--version 27.3", calls[0])
        self.assertTrue(calls[1].startswith("cookie"))
        self.assertTrue(any(c.startswith("open_pr") and "--dry-run" in c for c in calls))

    def test_a_failed_build_notifies_once_and_opens_no_pr(self):
        self.stub_detect(CANDIDATE)
        r = self.run_it(env={"BUILD_EXIT": "1"})
        self.assertEqual(r.returncode, 1)
        out = r.stdout + r.stderr  # the script folds stderr into stdout to tee the job log
        self.assertEqual(out.count("NOTIFY: building the indexes failed"), 1, out)
        self.assertFalse(any(c.startswith("open_pr") for c in self.calls()))

    def test_a_failed_detect_notifies_and_fails(self):
        script(self.si / "detect.py", "import sys\nsys.exit(3)\n")
        r = self.run_it()
        self.assertEqual(r.returncode, 1)
        self.assertIn("NOTIFY: detect failed", r.stdout + r.stderr)

    def test_base_is_for_dry_runs_only(self):
        r = self.run_it("--base", "HEAD")
        self.assertEqual(r.returncode, 2)
        self.assertIn("--dry-run", r.stdout + r.stderr)
        self.assertFalse(self.calls())


if __name__ == "__main__":
    unittest.main()
