"""Tests for connector/scripts/package.py and the Connector rules in verify-release-zip.py.

Uses fake binaries (a few bytes each), not real builds. Run by `make test-connector`.
"""

import hashlib
import importlib.util
import os
import sys
import tarfile
import tempfile
import unittest
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


package = load("connector_package", os.path.join(HERE, "package.py"))
verify = load("verify_release_zip", os.path.join(ROOT, ".github", "scripts", "verify-release-zip.py"))
sys.path.insert(0, os.path.join(ROOT, "tools", "build"))
import bundle  # noqa: E402
import package_release  # noqa: E402


def quiet(*_args, **_kwargs):
    pass


def fake_bins(tmp):
    bin_dir = os.path.join(tmp, "bin")
    for goos, goarch, _label, _kind in package.TARGETS:
        d = os.path.join(bin_dir, "%s-%s" % (goos, goarch))
        os.makedirs(d)
        name = "meeplemesh-connector" + (".exe" if goos == "windows" else "")
        with open(os.path.join(d, name), "wb") as fh:
            fh.write(("binary for %s/%s" % (goos, goarch)).encode())
    return bin_dir


class PackageTest(unittest.TestCase):
    def setUp(self):
        package.print = quiet
        package_release.print = quiet
        self.tmp = tempfile.TemporaryDirectory()
        self.dist = os.path.join(self.tmp.name, "dist")
        build = os.path.join(self.tmp.name, "build")
        bundle.build(ROOT, build, "1.2.3", "stable", log=quiet)
        package_release.package(build, self.dist, "1.2.3")
        self.bins = fake_bins(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()
        del package.print
        del package_release.print

    def test_assets_checksums_and_permissions(self):
        names = package.package(self.bins, self.dist, "1.2.3")
        self.assertEqual(package.asset_names("1.2.3"), names)
        with open(os.path.join(self.dist, "SHA256SUMS.txt"), encoding="utf-8") as fh:
            lines = fh.read().splitlines()
        self.assertEqual(8, len(lines))
        self.assertEqual(sorted(lines, key=lambda l: l.split("  ")[1]), lines)
        for line in lines:
            digest, name = line.split("  ")
            with open(os.path.join(self.dist, name), "rb") as fh:
                self.assertEqual(hashlib.sha256(fh.read()).hexdigest(), digest)
        with zipfile.ZipFile(os.path.join(self.dist, "meeplemesh-connector-1.2.3-macos-arm64.zip")) as zf:
            info = zf.getinfo("meeplemesh-connector")
            self.assertEqual(0o755, (info.external_attr >> 16) & 0o777)
            self.assertEqual(b"binary for darwin/arm64", zf.read(info))
        with tarfile.open(os.path.join(self.dist, "meeplemesh-connector-1.2.3-linux-x64.tar.gz")) as tf:
            member = tf.getmember("meeplemesh-connector")
            self.assertEqual(0o755, member.mode)
            self.assertEqual(0, member.uid)
        self.assertEqual([], verify.verify(self.dist, "1.2.3"))

    def test_reproducible(self):
        package.package(self.bins, self.dist, "1.2.3")
        first = {n: verify.read_file(os.path.join(self.dist, n)) for n in os.listdir(self.dist)}
        package.package(self.bins, self.dist, "1.2.3")
        second = {n: verify.read_file(os.path.join(self.dist, n)) for n in os.listdir(self.dist)}
        self.assertEqual(first, second)

    def test_missing_binary(self):
        os.remove(os.path.join(self.bins, "linux-arm64", "meeplemesh-connector"))
        with self.assertRaises(package.PackageError):
            package.package(self.bins, self.dist, "1.2.3")

    def test_verify_catches_problems(self):
        package.package(self.bins, self.dist, "1.2.3")
        # Missing platform.
        os.remove(os.path.join(self.dist, "meeplemesh-connector-1.2.3-windows-arm64.exe"))
        errors = verify.verify(self.dist, "1.2.3")
        self.assertTrue(any("missing Connector asset" in e for e in errors), errors)
        # Wrong version and unlisted file.
        package.package(self.bins, self.dist, "1.2.3")
        with open(os.path.join(self.dist, "meeplemesh-connector-9.9.9-linux-x64.tar.gz"), "wb") as fh:
            fh.write(b"x")
        errors = verify.verify(self.dist, "1.2.3")
        self.assertTrue(any("another version" in e for e in errors), errors)
        os.remove(os.path.join(self.dist, "meeplemesh-connector-9.9.9-linux-x64.tar.gz"))
        # Tampered binary.
        with open(os.path.join(self.dist, "meeplemesh-connector-1.2.3-windows-x64.exe"), "ab") as fh:
            fh.write(b"tampered")
        errors = verify.verify(self.dist, "1.2.3")
        self.assertTrue(any("checksum mismatch" in e for e in errors), errors)

    def test_verify_without_connector_still_passes(self):
        self.assertEqual([], verify.verify(self.dist, "1.2.3"))


if __name__ == "__main__":
    unittest.main()
