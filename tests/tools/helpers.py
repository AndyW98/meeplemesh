"""Shared helpers for tooling tests."""

import os
import shutil
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
for sub in ("tools/build", "tools/deploy"):
    path = os.path.join(ROOT, sub)
    if path not in sys.path:
        sys.path.insert(0, path)


class TempDir:
    def __enter__(self):
        self.path = tempfile.mkdtemp(prefix="mm-test-")
        return self.path

    def __exit__(self, *exc):
        shutil.rmtree(self.path, ignore_errors=True)


def write(root, rel, text):
    full = os.path.join(root, rel)
    os.makedirs(os.path.dirname(full), exist_ok=True)
    with open(full, "w", encoding="utf-8", newline="") as fh:
        fh.write(text)
    return full


def read_bytes(path):
    with open(path, "rb") as fh:
        return fh.read()


def quiet(*_args, **_kwargs):
    pass
