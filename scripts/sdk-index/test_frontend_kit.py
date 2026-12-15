"""Tests for the frontend kit pin (frontend.json) and fetch_frontend_kit.sh (a fake `gh` stands in for GitHub).

Run: python3 -I -m unittest discover -s scripts/sdk-index
"""
import hashlib
import io
import json
import os
import re
import stat
import subprocess
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
FETCH = HERE / "fetch_frontend_kit.sh"
VERSION = "swiftlang-6.4.2.1.9"


class PinTests(unittest.TestCase):
    def test_the_pin_names_the_swift_version_the_app_ships(self):
        pin = json.loads((HERE / "frontend.json").read_text())
        build_args = (REPO / "host/EditRunKit/Sources/EditRunKit/BuildArgs.swift").read_text()
        app = re.search(r'swiftVersion\s*=\s*"(swiftlang-[\d.]+)"', build_args).group(1)
        self.assertEqual(pin["swiftVersion"], app, "a toolchain bump needs a new frontend kit: see docs/sdk-index-runner.md")
        self.assertEqual(pin["tag"], f"frontend-{app}")
        self.assertEqual(pin["asset"], f"frontend-kit-{app}.tar.gz")

    def test_the_pin_has_a_real_hash_and_size(self):
        pin = json.loads((HERE / "frontend.json").read_text())
        self.assertRegex(pin["sha256"], r"^[0-9a-f]{64}$")
        self.assertNotEqual(pin["sha256"], "0" * 64)
        self.assertGreater(pin["bytes"], 0)


def make_kit_tar(swift_version=VERSION, runnable=True, with_frontend=True):
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz") as tar:
        def add(name, data, mode=0o644):
            info = tarfile.TarInfo(name)
            info.size, info.mode = len(data), mode
            tar.addfile(info, io.BytesIO(data))
        add("KIT.json", json.dumps({"swiftVersion": swift_version}).encode())
        add("resource-dir/clang/include/stddef.h", b"")
        if with_frontend:
            add("bin/swift-frontend", b"#!/bin/sh\nexit %d\n" % (0 if runnable else 1), 0o755)
    return buf.getvalue()


class FetchTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        (self.dir / "bin").mkdir()
        self.env_file = self.dir / "github_env"
        self.dest = self.dir / "kit"

    def fake_gh(self, asset_bytes):
        """`gh release download TAG -R REPO -p ASSET -D DIR`: writes ASSET_BYTES, or nothing when None, or fails."""
        script = self.dir / "bin" / "gh"
        payload = self.dir / "payload"
        if asset_bytes == "fail":
            script.write_text("#!/bin/sh\necho 'release not found' >&2\nexit 1\n")
        else:
            if asset_bytes is not None:
                payload.write_bytes(asset_bytes)
            body = 'cp "%s" "$DIR/$ASSET"\n' % payload if asset_bytes is not None else ":\n"
            script.write_text('#!/bin/sh\nwhile [ $# -gt 0 ]; do case "$1" in -p) ASSET="$2"; shift;; -D) DIR="$2"; shift;; esac; shift; done\n' + body)
        script.chmod(script.stat().st_mode | stat.S_IXUSR)

    def pin(self, data, **over):
        pin = {"swiftVersion": VERSION, "tag": f"frontend-{VERSION}", "asset": f"frontend-kit-{VERSION}.tar.gz",
               "sha256": hashlib.sha256(data).hexdigest(), "bytes": len(data), **over}
        path = self.dir / "frontend.json"
        path.write_text(json.dumps(pin))
        return path

    def fetch(self, pin_path):
        env = {"PATH": f"{self.dir / 'bin'}:/usr/bin:/bin", "PIN_FILE": str(pin_path), "GITHUB_ENV": str(self.env_file),
               "TMPDIR": str(self.dir), "GH_TOKEN": "x", "KIT_REPO": "o/r"}
        proc = subprocess.run([str(FETCH), str(self.dest)], env=env, capture_output=True, text=True)
        written = dict(l.split("=", 1) for l in self.env_file.read_text().splitlines()) if self.env_file.exists() else {}
        return proc, written

    def assertUnavailable(self, pin_path, fragment):
        proc, env = self.fetch(pin_path)
        self.assertEqual(proc.returncode, 0, "a missing kit must not crash the job")
        self.assertNotIn("FRONTEND_KIT", env)
        self.assertIn(fragment, env["FRONTEND_KIT_ERROR"])
        self.assertNotIn("\n", env["FRONTEND_KIT_ERROR"])

    def test_a_good_asset_is_unpacked_and_its_path_exported(self):
        data = make_kit_tar()
        self.fake_gh(data)
        proc, env = self.fetch(self.pin(data))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(env, {"FRONTEND_KIT": str(self.dest)})
        self.assertTrue((self.dest / "bin/swift-frontend").exists())

    def test_a_failed_download_records_unavailable_instead_of_failing(self):
        self.fake_gh("fail")
        self.assertUnavailable(self.pin(make_kit_tar()), "could not be downloaded")

    def test_a_release_without_the_asset_records_unavailable(self):
        self.fake_gh(None)
        self.assertUnavailable(self.pin(make_kit_tar()), "is not in release")

    def test_a_hash_mismatch_records_unavailable_and_unpacks_nothing(self):
        data = make_kit_tar()
        self.fake_gh(data + b"x")  # same asset name, different bytes
        proc, env = self.fetch(self.pin(data, bytes=len(data) + 1))
        self.assertIn("sha256", env["FRONTEND_KIT_ERROR"])
        self.assertFalse(self.dest.exists())

    def test_a_size_mismatch_records_unavailable(self):
        data = make_kit_tar()
        self.fake_gh(data)
        self.assertUnavailable(self.pin(data, bytes=len(data) + 1), "different size")

    def test_a_kit_for_another_swift_version_is_unavailable(self):
        data = make_kit_tar(swift_version="swiftlang-6.5.0.1.1")
        self.fake_gh(data)
        self.assertUnavailable(self.pin(data), "does not name")

    def test_a_kit_whose_frontend_will_not_run_is_unavailable(self):
        data = make_kit_tar(runnable=False)
        self.fake_gh(data)
        self.assertUnavailable(self.pin(data), "does not run")

    def test_an_archive_without_a_frontend_is_unavailable(self):
        data = make_kit_tar(with_frontend=False)
        self.fake_gh(data)
        self.assertUnavailable(self.pin(data), "not a frontend kit")

    def test_a_missing_pin_is_unavailable(self):
        self.fake_gh(make_kit_tar())
        self.assertUnavailable(self.dir / "nope.json", "frontend.json")


if __name__ == "__main__":
    unittest.main()
