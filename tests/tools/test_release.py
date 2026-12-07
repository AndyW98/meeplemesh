"""Tests for tools/build/package_release.py and scripts/build-release.sh."""

import hashlib
import json
import os
import subprocess
import unittest
import zipfile

from helpers import ROOT, TempDir, quiet, read_bytes, write

import bundle
import package_release


def build_and_package(tmp, version="1.2.3", channel="stable"):
    build_dir = os.path.join(tmp, "build")
    dist = os.path.join(tmp, "dist")
    bundle.build(ROOT, build_dir, version, channel, log=quiet)
    package_release.package(build_dir, dist, version)
    return build_dir, dist


class PackageTest(unittest.TestCase):
    def setUp(self):
        package_release.print = quiet  # silence the module's progress output

    def tearDown(self):
        del package_release.print

    def test_assets_and_checksums(self):
        with TempDir() as tmp:
            _build, dist = build_and_package(tmp)
            self.assertEqual(["SHA256SUMS.txt", "meeplemesh-1.2.3-INSTALL.md", "meeplemesh-1.2.3.zip"],
                             sorted(os.listdir(dist)))
            sums = read_bytes(os.path.join(dist, "SHA256SUMS.txt")).decode("utf-8").splitlines()
            self.assertEqual(2, len(sums))
            for line in sums:
                digest, name = line.split("  ")
                self.assertEqual(hashlib.sha256(read_bytes(os.path.join(dist, name))).hexdigest(), digest)

    def test_zip_contents(self):
        with TempDir() as tmp:
            build_dir, dist = build_and_package(tmp)
            with zipfile.ZipFile(os.path.join(dist, "meeplemesh-1.2.3.zip")) as zf:
                self.assertEqual(["meeplemesh-1.2.3/INSTALL.md", "meeplemesh-1.2.3/controller.lua",
                                  "meeplemesh-1.2.3/global.lua", "meeplemesh-1.2.3/global.xml",
                                  "meeplemesh-1.2.3/manifest.json"], zf.namelist())
                self.assertEqual(read_bytes(os.path.join(build_dir, "controller.lua")),
                                 zf.read("meeplemesh-1.2.3/controller.lua"))
                self.assertEqual(read_bytes(os.path.join(build_dir, "global.xml")),
                                 zf.read("meeplemesh-1.2.3/global.xml"))
                self.assertEqual(read_bytes(os.path.join(build_dir, "global.lua")),
                                 zf.read("meeplemesh-1.2.3/global.lua"))
                notes = zf.read("meeplemesh-1.2.3/INSTALL.md").decode("utf-8")
                for info in zf.infolist():
                    self.assertEqual((1980, 1, 1, 0, 0, 0), info.date_time)
            self.assertIn("MeepleMesh 1.2.3 (stable)", notes)
            self.assertNotIn("@VERSION@", notes)
            self.assertIn("Never install MeepleMesh into a subscribed Workshop mod", notes)
            # issue #66: the controller path for existing mods, listed with its file
            self.assertIn("| `controller.lua` | TTS object script of the MeepleMesh controller", notes)
            self.assertIn("Add MeepleMesh to an existing mod (controller object)", notes)
            self.assertIn("Not yet checked in TTS", notes)
            self.assertNotIn("does not support merging", notes)
            self.assertEqual(notes.encode("utf-8"), read_bytes(os.path.join(dist, "meeplemesh-1.2.3-INSTALL.md")))

    def test_release_is_reproducible(self):
        with TempDir() as a, TempDir() as b:
            _x, dist_a = build_and_package(a)
            _y, dist_b = build_and_package(b)
            for name in sorted(os.listdir(dist_a)):
                self.assertEqual(read_bytes(os.path.join(dist_a, name)), read_bytes(os.path.join(dist_b, name)), name)

    def test_version_mismatch_is_refused(self):
        with TempDir() as tmp:
            build_dir = os.path.join(tmp, "build")
            bundle.build(ROOT, build_dir, "1.2.3", "stable", log=quiet)
            with self.assertRaises(package_release.PackageError):
                package_release.package(build_dir, os.path.join(tmp, "dist"), "9.9.9")

    def test_tampered_bundle_is_refused(self):
        for name in ("global.lua", "controller.lua"):
            with self.subTest(name=name), TempDir() as tmp:
                build_dir = os.path.join(tmp, "build")
                bundle.build(ROOT, build_dir, "1.2.3", "stable", log=quiet)
                with open(os.path.join(build_dir, name), "a", encoding="utf-8") as fh:
                    fh.write("-- extra\n")
                with self.assertRaises(package_release.PackageError) as ctx:
                    package_release.package(build_dir, os.path.join(tmp, "dist"))
                self.assertIn("checksum", str(ctx.exception))

    def test_unexpected_files_are_not_packaged(self):
        with TempDir() as tmp:
            build_dir = os.path.join(tmp, "build")
            bundle.build(ROOT, build_dir, "1.2.3", "stable", log=quiet)
            write(build_dir, "TS_Save_1.json", "{}")
            package_release.package(build_dir, os.path.join(tmp, "dist"))
            with zipfile.ZipFile(os.path.join(tmp, "dist", "meeplemesh-1.2.3.zip")) as zf:
                self.assertFalse(any("TS_Save" in n for n in zf.namelist()))

    def test_forbidden_target_names_are_refused(self):
        with TempDir() as tmp:
            build_dir = os.path.join(tmp, "build")
            bundle.build(ROOT, build_dir, "1.2.3", "stable", log=quiet)
            path = os.path.join(build_dir, "manifest.json")
            manifest = json.loads(read_bytes(path))
            manifest["targets"][-1]["file"] = "TS_Save_1.json"
            with open(path, "w", encoding="utf-8") as fh:
                json.dump(manifest, fh)
            with self.assertRaises(package_release.PackageError):
                package_release.package(build_dir, os.path.join(tmp, "dist"))

    def test_missing_build_is_reported(self):
        with TempDir() as tmp, self.assertRaises(package_release.PackageError):
            package_release.package(os.path.join(tmp, "nothing"), os.path.join(tmp, "dist"))


class BuildReleaseScriptTest(unittest.TestCase):
    """scripts/build-release.sh is the entry point semantic-release calls (#32)."""

    def run_script(self, *args, cwd=None):
        with TempDir() as tmp:
            # Work on a copy of the tracked sources so the real dist/ is untouched.
            files = subprocess.run(["git", "ls-files", "-co", "--exclude-standard"], cwd=ROOT, check=True,
                                   stdout=subprocess.PIPE, universal_newlines=True).stdout.split()
            for rel in files:
                src = os.path.join(ROOT, rel)
                if os.path.isfile(src):
                    dst = os.path.join(tmp, rel)
                    os.makedirs(os.path.dirname(dst), exist_ok=True)
                    with open(dst, "wb") as fh:
                        fh.write(read_bytes(src))
                    os.chmod(dst, os.stat(src).st_mode)
            env = dict(os.environ, MM_SYNTAX_CHECK="auto")
            result = subprocess.run(["bash", os.path.join(tmp, "scripts", "build-release.sh")] + list(args),
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True,
                                    env=env, cwd=cwd or tmp)
            dist = os.path.join(tmp, "dist")
            listing = {n: read_bytes(os.path.join(dist, n)) for n in os.listdir(dist)} if os.path.isdir(dist) else {}
            return result, listing

    def test_stable_release(self):
        result, dist = self.run_script("1.2.3")
        self.assertEqual(0, result.returncode, result.stdout)
        self.assertIn("bundle size:", result.stdout)
        self.assertEqual({"SHA256SUMS.txt", "meeplemesh-1.2.3.zip", "meeplemesh-1.2.3-INSTALL.md"}, set(dist))
        self.assertIn(b"(stable)", dist["meeplemesh-1.2.3-INSTALL.md"])

    def test_prerelease_defaults_to_beta(self):
        result, dist = self.run_script("1.3.0-beta.1", cwd="/")
        self.assertEqual(0, result.returncode, result.stdout)
        self.assertIn(b"(beta)", dist["meeplemesh-1.3.0-beta.1-INSTALL.md"])

    def test_bad_usage(self):
        result, dist = self.run_script()
        self.assertEqual(2, result.returncode)
        self.assertEqual({}, dist)
        result, _ = self.run_script("1.2.3-rc.1", "stable")
        self.assertNotEqual(0, result.returncode)


if __name__ == "__main__":
    unittest.main()
