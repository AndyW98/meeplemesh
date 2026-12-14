#!/usr/bin/env python3
"""Scan git history and release archives for key-shaped content (audit SA-9, #75).

    scripts/scan_secrets.py history [REV ...]   # default: HEAD (every commit reachable from it)
    scripts/scan_secrets.py archives DIST        # every file in DIST, and every member of .zip/.tar.gz

The patterns are the forbidden-files check's `secret_re` (scripts/check-forbidden-files.sh),
read from that script so the two never drift apart. A finding names the commit and path
(or archive and member) only: the matched text is never printed, so a real key found
in history does not end up in a CI log. Exit 0 = clean, 1 = findings, 2 = usage error.
"""

import os
import re
import subprocess
import sys
import tarfile
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def secret_pattern():
    with open(os.path.join(ROOT, "scripts", "check-forbidden-files.sh"), encoding="utf-8") as fh:
        for line in fh:
            m = re.match(r"^secret_re='(.*)'$", line.rstrip("\n"))
            if m:
                # POSIX ERE as used there; the constructs it uses mean the same in Python.
                return re.compile(m.group(1).encode("ascii"))
    raise SystemExit("secret_re not found in scripts/check-forbidden-files.sh")


def scan_history(revs, pattern):
    """(commit, path) pairs whose added lines match."""
    cmd = ["git", "log", "-p", "--no-color", "--no-ext-diff", "--no-renames", "--format=commit %H"] + (revs or ["HEAD"])
    repo = os.environ.get("SCAN_REPO", ROOT)  # tests point this at a temporary repository
    out = subprocess.run(cmd, cwd=repo, check=True, stdout=subprocess.PIPE).stdout
    found, commit, path = [], None, None
    for line in out.split(b"\n"):
        if line.startswith(b"commit ") and len(line) == 47:
            commit, path = line[7:].decode(), None
        elif line.startswith(b"+++ "):
            path = line[4:].decode("utf-8", "replace")
            path = path[2:] if path.startswith("b/") else path
        elif line.startswith(b"+") and pattern.search(line):
            if (commit, path) not in found:
                found.append((commit, path))
    return found


def archive_members(path):
    if path.endswith(".zip"):
        with zipfile.ZipFile(path) as zf:
            for info in zf.infolist():
                if not info.is_dir():
                    yield info.filename, zf.read(info)
    elif path.endswith((".tar.gz", ".tgz")):
        with tarfile.open(path, "r:gz") as tf:
            for member in tf.getmembers():
                if member.isfile():
                    yield member.name, tf.extractfile(member).read()


def scan_archives(dist, pattern):
    """(file, member) pairs whose content matches; member is "" for a plain file."""
    found = []
    for name in sorted(os.listdir(dist)):
        path = os.path.join(dist, name)
        if not os.path.isfile(path):
            continue
        with open(path, "rb") as fh:
            if pattern.search(fh.read()):
                found.append((name, ""))
        for member, data in archive_members(path):
            if pattern.search(data):
                found.append((name, member))
    return found


def main(argv):
    if len(argv) < 2 or argv[1] not in ("history", "archives") or (argv[1] == "archives" and len(argv) != 3):
        print(__doc__.strip().split("\n\n")[1], file=sys.stderr)
        return 2
    pattern = secret_pattern()
    if argv[1] == "history":
        found = scan_history(argv[2:], pattern)
        for commit, path in found:
            print("key-shaped content added in commit %s, file %s (text not shown)" % (commit, path), file=sys.stderr)
        if not found:
            print("history scan: no key-shaped content in %s" % (" ".join(argv[2:]) or "HEAD"))
    else:
        found = scan_archives(argv[2], pattern)
        for name, member in found:
            where = "%s, member %s" % (name, member) if member else name
            print("key-shaped content in %s (text not shown)" % where, file=sys.stderr)
        if not found:
            print("archive scan: no key-shaped content in %s" % argv[2])
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
