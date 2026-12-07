"""Tests for scripts/check-forbidden-files.sh and the repository layout rules."""

import os
import re
import subprocess
import unittest

from helpers import ROOT, TempDir, write

SCRIPT = os.path.join(ROOT, "scripts", "check-forbidden-files.sh")

# Built at runtime so this file never contains a key-shaped string itself.
FAKE_OPENAI_KEY = "sk-" + "proj-" + "A1b2C3d4" * 6
FAKE_PRIVATE_KEY = "-----BEGIN " + "RSA PRIVATE KEY-----\nMIIB\n"
FAKE_GITHUB_TOKEN = "ghp" + "_" + "a" * 36
FAKE_BEARER = "Authorization: " + "Bearer " + "Zz9" * 12
FAKE_HF_TOKEN = "hf" + "_" + "Q" * 34


def git(repo, *args):
    subprocess.run(["git", "-c", "user.name=test", "-c", "user.email=test@example.invalid", *args], cwd=repo,
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


class ForbiddenFilesTest(unittest.TestCase):
    def check(self, files):
        with TempDir() as repo:
            git(repo, "init", "-q")
            write(repo, "README.md", "ok\n")
            for rel, text in files.items():
                write(repo, rel, text)
            git(repo, "add", "-f", ".")
            return subprocess.run(["bash", SCRIPT, repo], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                  universal_newlines=True)

    def assert_forbidden(self, files, fragment):
        result = self.check(files)
        self.assertEqual(1, result.returncode, result.stdout + result.stderr)
        self.assertIn(fragment, result.stderr)

    def test_clean_repo_passes(self):
        result = self.check({"sdk/a.lua": "return {}\n", "tools/build/x.py": "", "docs/x.json": '{"a": 1}\n',
                             ".env.example": "API_BASE_URL=http://127.0.0.1:8080\n"})
        self.assertEqual(0, result.returncode, result.stderr)
        self.assertIn("OK", result.stdout)

    def test_tts_save_json_by_content(self):
        self.assert_forbidden({"saves2/mygame.json": '{\n  "SaveName": "x",\n  "ObjectStates": []\n}\n'},
                              "looks like a Tabletop Simulator save")

    def test_tts_save_by_name_and_type(self):
        self.assert_forbidden({"TS_Save_12.json": "{}\n"}, "TS_Save_12.json")
        self.assert_forbidden({"game.bson": "x"}, "game.bson")

    def test_keys_and_env_files(self):
        self.assert_forbidden({".env": "X=1\n"}, ".env")
        self.assert_forbidden({"config/prod.env.local": "", "a/.env.local": "X=1\n"}, ".env.local")
        self.assert_forbidden({"deploy/server.pem": "x"}, "server.pem")
        self.assert_forbidden({"notes.md": "key: " + FAKE_OPENAI_KEY + "\n"}, "secret/key pattern")
        self.assert_forbidden({"k.txt": FAKE_PRIVATE_KEY}, "secret/key pattern")
        self.assert_forbidden({"sdk/x.lua": 'local t = "' + FAKE_GITHUB_TOKEN + '"\n'}, "secret/key pattern")
        # audit #65: long bearer tokens, Hugging Face tokens and the Connector's fallback key file
        self.assert_forbidden({"docs/curl.md": "curl -H '" + FAKE_BEARER + "'\n"}, "secret/key pattern")
        self.assert_forbidden({"x.py": "T = '" + FAKE_HF_TOKEN + "'\n"}, "secret/key pattern")
        self.assert_forbidden({"MeepleMesh Connector/keys.json": "{}\n"}, "keys.json")
        # short dummy bearer values used in tests and docs stay allowed
        result = self.check({"t.lua": 'local h = "Bearer mm-probe-dummy-not-a-key"\n'})
        self.assertEqual(0, result.returncode, result.stderr)

    def test_caches_build_outputs_and_rulebooks(self):
        self.assert_forbidden({"tools/__pycache__/x.cpython-313.pyc": "x"}, "__pycache__")
        self.assert_forbidden({"dist/meeplemesh-1.0.0.zip": "x"}, "dist/")
        self.assert_forbidden({"build/mod/global.lua": "x"}, "build/")
        self.assert_forbidden({"luacov.stats.out": "x"}, "luacov.stats.out")
        self.assert_forbidden({"docs/Root_Law.pdf": "x"}, "Root_Law.pdf")

    def test_this_repository_is_clean(self):
        result = subprocess.run(["bash", SCRIPT], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                universal_newlines=True, cwd=ROOT)
        self.assertEqual(0, result.returncode, result.stderr)


class GitignoreTest(unittest.TestCase):
    def test_generated_and_private_files_are_ignored(self):
        paths = ["dist/x.zip", "build/mod/global.lua", "luacov.stats.out", "tools/__pycache__/a.pyc", ".env",
                 ".env.local", "TS_Save_3.json", "saves/game.json", "secret.key", "rules/Root_Law.pdf"]
        result = subprocess.run(["git", "check-ignore", "--no-index", *paths], cwd=ROOT, stdout=subprocess.PIPE,
                                universal_newlines=True)
        self.assertEqual(sorted(paths), sorted(result.stdout.split()))

    def test_env_example_is_not_ignored(self):
        result = subprocess.run(["git", "check-ignore", "--no-index", ".env.example"], cwd=ROOT)
        self.assertEqual(1, result.returncode)


class LayoutTest(unittest.TestCase):
    MODULES = ("state", "agents", "providers", "ui", "board", "security")

    def test_module_directories_have_readme_stubs(self):
        for rel in ["sdk", "adapters", "tools", "tests", "tests/stubs", "mod"] + ["sdk/" + m for m in self.MODULES]:
            with self.subTest(path=rel):
                readme = os.path.join(ROOT, rel, "README.md")
                self.assertTrue(os.path.isfile(readme), readme)
                with open(readme, encoding="utf-8") as fh:
                    text = fh.read()
                if rel.startswith("sdk/"):
                    self.assertIn("**Owns:**", text)

    def test_sdk_is_game_independent(self):
        """sdk/ must not require adapters or mention flagship games in code."""
        game_words = re.compile(r"\b(adapters\.|ti4|twilight|root_|eyrie|vagabond|marquise|tic.?tac.?toe)", re.I)
        for dirpath, _dirs, files in os.walk(os.path.join(ROOT, "sdk")):
            for name in files:
                if not name.endswith(".lua"):
                    continue
                path = os.path.join(dirpath, name)
                with open(path, encoding="utf-8") as fh:
                    src = fh.read()
                with self.subTest(path=os.path.relpath(path, ROOT)):
                    self.assertIsNone(game_words.search(src))

    def test_stubs_are_labelled_as_mocks(self):
        stubs = os.path.join(ROOT, "tests", "stubs")
        for name in os.listdir(stubs):
            if name.endswith(".lua"):
                with open(os.path.join(stubs, name), encoding="utf-8") as fh:
                    self.assertTrue(fh.read().startswith("-- MOCK:"), name)


if __name__ == "__main__":
    unittest.main()
