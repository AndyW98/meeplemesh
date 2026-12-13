"""Tests for scripts/scan_secrets.py: history and release-archive scans (audit SA-9, #75)."""

import io
import os
import subprocess
import tarfile
import unittest
import zipfile

from helpers import ROOT, TempDir, write

SCRIPT = os.path.join(ROOT, "scripts", "scan_secrets.py")

# Built at runtime so this file never contains a key-shaped string itself.
FAKE_KEY = "sk-" + "proj-" + "A1b2C3d4" * 6


def git(repo, *args):
    subprocess.run(["git", "-c", "user.name=test", "-c", "user.email=test@example.invalid", *args], cwd=repo,
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def run(*args, env=None):
    return subprocess.run(["python3", SCRIPT, *args], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          universal_newlines=True, env=dict(os.environ, **(env or {})))


class HistoryScanTest(unittest.TestCase):
    def test_finds_a_key_removed_later_and_never_prints_it(self):
        with TempDir() as repo:
            git(repo, "init", "-q")
            write(repo, "README.md", "ok\n")
            git(repo, "add", ".")
            git(repo, "commit", "-q", "-m", "clean")
            self.assertEqual(0, run("history", env={"SCAN_REPO": repo}).returncode)
            write(repo, "config.lua", 'local key = "%s"\n' % FAKE_KEY)
            git(repo, "add", ".")
            git(repo, "commit", "-q", "-m", "oops")
            write(repo, "config.lua", "local key = nil\n")
            git(repo, "add", ".")
            git(repo, "commit", "-q", "-m", "remove it")
            result = run("history", env={"SCAN_REPO": repo})
            self.assertEqual(1, result.returncode, result.stdout + result.stderr)
            self.assertIn("config.lua", result.stderr)
            self.assertNotIn(FAKE_KEY, result.stdout + result.stderr)
            self.assertNotIn(FAKE_KEY[:12], result.stdout + result.stderr)

    def test_this_repositorys_history_is_clean(self):
        result = run("history")
        self.assertEqual(0, result.returncode, result.stderr)

    def test_usage(self):
        self.assertEqual(2, run().returncode)
        self.assertEqual(2, run("archives").returncode)


class ArchiveScanTest(unittest.TestCase):
    def test_finds_keys_inside_zip_and_tar_members_and_plain_files(self):
        with TempDir() as dist:
            with zipfile.ZipFile(os.path.join(dist, "meeplemesh-1.0.0.zip"), "w", zipfile.ZIP_DEFLATED) as zf:
                zf.writestr("meeplemesh-1.0.0/controller.lua", "return 1\n")
                zf.writestr("meeplemesh-1.0.0/global.lua", "local k = '%s'\n" % FAKE_KEY)
            data = ("token " + FAKE_KEY).encode()
            with tarfile.open(os.path.join(dist, "meeplemesh-connector-1.0.0-linux-x64.tar.gz"), "w:gz") as tf:
                info = tarfile.TarInfo("meeplemesh-connector")
                info.size = len(data)
                tf.addfile(info, io.BytesIO(data))
            write(dist, "meeplemesh-1.0.0-INSTALL.md", "key: %s\n" % FAKE_KEY)
            result = run("archives", dist)
            self.assertEqual(1, result.returncode, result.stdout + result.stderr)
            self.assertIn("meeplemesh-1.0.0.zip, member meeplemesh-1.0.0/global.lua", result.stderr)
            self.assertIn("linux-x64.tar.gz, member meeplemesh-connector", result.stderr)
            self.assertIn("meeplemesh-1.0.0-INSTALL.md", result.stderr)
            self.assertNotIn("controller.lua", result.stderr)
            self.assertNotIn(FAKE_KEY, result.stdout + result.stderr)

    def test_clean_dist_passes(self):
        with TempDir() as dist:
            with zipfile.ZipFile(os.path.join(dist, "meeplemesh-1.0.0.zip"), "w") as zf:
                zf.writestr("meeplemesh-1.0.0/controller.lua", "-- redaction pattern: sk%-[%w_%-]+\n")
            self.assertEqual(0, run("archives", dist).returncode)


if __name__ == "__main__":
    unittest.main()
