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


FAKE_MODULES = {"windows": [("example.com/a", "v1.0.0"), ("example.com/b", "v2.0.0")],
                "linux": [("example.com/a", "v1.0.0")], "darwin": []}


def fake_notices(goos, modules=None):
    """Notices text in the generator's format for fake modules (no licence lookup needed)."""
    lines = ["== Linked software ==", "Toolchain: go1.24.7 (BSD-3-Clause)"]
    mods = FAKE_MODULES[goos] if modules is None else modules
    lines += ["Module: %s %s (MIT)" % m for m in mods]
    sep = "=" * 78
    body = []
    for path, ver in mods:
        body += [sep, "%s %s (MIT)" % (path, ver), sep, "", "licence text", ""]
    return "\n".join(lines + [""] + body) + "\n"


def fake_linked_modules(binary):
    # MOCK: real binaries are not built here; the fake binary's text names its target.
    goos = binary.decode().split()[2].split("/")[0]
    return "go1.24.7", set(FAKE_MODULES[goos])


def fake_bins(tmp):
    bin_dir = os.path.join(tmp, "bin")
    for goos, goarch, _label, _kind in package.TARGETS:
        d = os.path.join(bin_dir, "%s-%s" % (goos, goarch))
        os.makedirs(d)
        name = "meeplemesh-connector" + (".exe" if goos == "windows" else "")
        with open(os.path.join(d, name), "wb") as fh:
            fh.write(("binary for %s/%s" % (goos, goarch)).encode())
        with open(os.path.join(d, package.NOTICES), "w", encoding="utf-8") as fh:
            fh.write(fake_notices(goos))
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
        self._linked = verify.linked_modules
        verify.linked_modules = fake_linked_modules

    def tearDown(self):
        verify.linked_modules = self._linked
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
        with zipfile.ZipFile(os.path.join(self.dist, "meeplemesh-connector-1.2.3-windows-x64.zip")) as zf:
            self.assertEqual(["meeplemesh-connector.exe", package.NOTICES], zf.namelist())
            self.assertEqual(b"binary for windows/amd64", zf.read("meeplemesh-connector.exe"))
        with zipfile.ZipFile(os.path.join(self.dist, "meeplemesh-connector-1.2.3-macos-arm64.zip")) as zf:
            info = zf.getinfo("meeplemesh-connector")
            self.assertEqual(0o755, (info.external_attr >> 16) & 0o777)
            self.assertEqual(b"binary for darwin/arm64", zf.read(info))
        with tarfile.open(os.path.join(self.dist, "meeplemesh-connector-1.2.3-linux-x64.tar.gz")) as tf:
            member = tf.getmember("meeplemesh-connector")
            self.assertEqual(0o755, member.mode)
            self.assertEqual(0, member.uid)
            self.assertEqual(["meeplemesh-connector", package.NOTICES], tf.getnames())
        self.assertEqual([], verify.verify(self.dist, "1.2.3"))

    def test_notices_in_every_archive(self):
        package.package(self.bins, self.dist, "1.2.3")
        for goos, goarch, label, kind in package.TARGETS:
            path = os.path.join(self.dist, "meeplemesh-connector-1.2.3-%s.%s" % (label, kind))
            members = verify.archive_members(path)
            self.assertIn(package.NOTICES, members, path)
            self.assertEqual(fake_notices(goos), members[package.NOTICES].decode(), path)

    def test_package_requires_notices(self):
        os.remove(os.path.join(self.bins, "linux-amd64", package.NOTICES))
        with self.assertRaises(package.PackageError):
            package.package(self.bins, self.dist, "1.2.3")

    def test_verify_requires_notices_and_every_linked_module(self):
        package.package(self.bins, self.dist, "1.2.3")
        # Archive without the notices file.
        path = os.path.join(self.dist, "meeplemesh-connector-1.2.3-linux-arm64.tar.gz")
        with open(path, "wb") as fh:
            fh.write(package.targz_bytes([("meeplemesh-connector", b"binary for linux/arm64", 0o755)]))
        errors = verify.verify_connector_archive(path)
        self.assertTrue(any("missing %s" % package.NOTICES in e for e in errors), errors)
        # Windows zip whose notices omit a linked module.
        path = os.path.join(self.dist, "meeplemesh-connector-1.2.3-windows-x64.zip")
        short = fake_notices("windows", FAKE_MODULES["windows"][:1])
        with open(path, "wb") as fh:
            fh.write(package.zip_bytes([("meeplemesh-connector.exe", b"binary for windows/amd64", 0o755),
                                        (package.NOTICES, short.encode(), 0o644)]))
        errors = verify.verify_connector_archive(path)
        self.assertTrue(any("linked module example.com/b v2.0.0 is missing" in e for e in errors), errors)
        # Notices that list a module but carry no licence text for it.
        no_text = fake_notices("windows").split("=" * 78)[0]
        with open(path, "wb") as fh:
            fh.write(package.zip_bytes([("meeplemesh-connector.exe", b"binary for windows/amd64", 0o755),
                                        (package.NOTICES, no_text.encode(), 0o644)]))
        errors = verify.verify_connector_archive(path)
        self.assertTrue(any("no licence text for example.com/a" in e for e in errors), errors)
        # Wrong toolchain version.
        wrong = fake_notices("windows").replace("go1.24.7", "go1.20.0")
        with open(path, "wb") as fh:
            fh.write(package.zip_bytes([("meeplemesh-connector.exe", b"binary for windows/amd64", 0o755),
                                        (package.NOTICES, wrong.encode(), 0o644)]))
        errors = verify.verify_connector_archive(path)
        self.assertTrue(any("toolchain" in e for e in errors), errors)
        # And the whole-dist check reports it.
        self.assertTrue(verify.verify(self.dist, "1.2.3"))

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
        os.remove(os.path.join(self.dist, "meeplemesh-connector-1.2.3-windows-arm64.zip"))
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
        with open(os.path.join(self.dist, "meeplemesh-connector-1.2.3-windows-x64.zip"), "ab") as fh:
            fh.write(b"tampered")
        errors = verify.verify(self.dist, "1.2.3")
        self.assertTrue(any("checksum mismatch" in e for e in errors), errors)

    def test_verify_without_connector_still_passes(self):
        self.assertEqual([], verify.verify(self.dist, "1.2.3"))


if __name__ == "__main__":
    unittest.main()
