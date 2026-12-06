#!/usr/bin/env python3
"""Inspect the release assets in dist/ and fail on anything unexpected.

    python3 .github/scripts/verify-release-zip.py [dist-dir] [version]

Checks:
  * dist/ holds exactly meeplemesh-<v>.zip, meeplemesh-<v>-INSTALL.md, SHA256SUMS.txt
    and, optionally, the MeepleMesh Connector assets (issue #37, EXTRA_DIST_PATTERNS)
  * SHA256SUMS.txt matches the files and lists every file in dist/
  * the ZIP holds only meeplemesh-<v>/{manifest.json,INSTALL.md} and the scripts listed in its own
    manifest, every entry hashes to the manifest, and no name looks like a save, key, credential,
    cache or absolute/parent path.

Standard library only. Used by CI (checks job) and by release.config.cjs (exec prepareCmd).
"""

import fnmatch
import hashlib
import json
import os
import re
import sys
import zipfile

# MeepleMesh Connector assets (#37, connector/scripts/release.sh) that may sit next to the ZIP.
# When any is present, all six platforms must be present.
EXTRA_DIST_PATTERNS = [
    "meeplemesh-connector-*-windows-x64.exe",
    "meeplemesh-connector-*-windows-arm64.exe",
    "meeplemesh-connector-*-macos-x64.zip",
    "meeplemesh-connector-*-macos-arm64.zip",
    "meeplemesh-connector-*-linux-x64.tar.gz",
    "meeplemesh-connector-*-linux-arm64.tar.gz",
]
CONNECTOR_PREFIX = "meeplemesh-connector-"

ALLOWED_EXT = (".lua", ".xml", ".json", ".md")
FORBIDDEN_RE = re.compile(
    r"(__pycache__|\.py[cod]$|\.(tts|bson|pem|key|p12|pfx|pdf|env)$|(^|/)\.env|TS_Save_|"
    r"id_(rsa|ed25519|ecdsa)|credential|secret|luacov|\.save\.json$|(^|/)saves?/)",
    re.I,
)


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def read_file(path):
    with open(path, "rb") as fh:
        return fh.read()


def verify(dist, version=None):
    errors = []
    if not os.path.isdir(dist):
        return ["%s does not exist" % dist]
    names = sorted(os.listdir(dist))
    zips = [n for n in names if re.fullmatch(r"meeplemesh-.+\.zip", n) and not n.startswith(CONNECTOR_PREFIX)]
    if len(zips) != 1:
        return ["expected exactly one meeplemesh-<version>.zip in %s, found %s" % (dist, zips)]
    zip_name = zips[0]
    ver = zip_name[len("meeplemesh-"):-len(".zip")]
    if version and ver != version:
        errors.append("ZIP version %s != expected %s" % (ver, version))
    expected_dist = {zip_name, "meeplemesh-%s-INSTALL.md" % ver, "SHA256SUMS.txt"}
    for n in names:
        if n not in expected_dist and not any(fnmatch.fnmatch(n, p) for p in EXTRA_DIST_PATTERNS):
            errors.append("unexpected file in dist/: %s" % n)
    for n in sorted(expected_dist - set(names)):
        errors.append("missing from dist/: %s" % n)
    connector = [n for n in names if n.startswith(CONNECTOR_PREFIX)]
    if connector:
        wanted = [p.replace("*", ver) for p in EXTRA_DIST_PATTERNS]
        for n in wanted:
            if n not in names:
                errors.append("missing Connector asset: %s" % n)
        for n in connector:
            if n not in wanted:
                errors.append("Connector asset for another version: %s" % n)
    if errors:
        return errors

    sums_path = os.path.join(dist, "SHA256SUMS.txt")
    listed = set()
    with open(sums_path, encoding="utf-8") as fh:
        for line in fh:
            if not line.strip():
                continue
            digest, _, name = line.rstrip("\n").partition("  ")
            listed.add(name)
            path = os.path.join(dist, name)
            if not os.path.isfile(path):
                errors.append("SHA256SUMS.txt lists missing file %s" % name)
            elif sha256(read_file(path)) != digest:
                errors.append("checksum mismatch for %s" % name)
    for n in names:
        if n != "SHA256SUMS.txt" and n not in listed:
            errors.append("SHA256SUMS.txt does not list %s" % n)

    prefix = "meeplemesh-%s/" % ver
    with zipfile.ZipFile(os.path.join(dist, zip_name)) as zf:
        bad = zf.testzip()
        if bad:
            errors.append("corrupt ZIP entry %s" % bad)
        entries = [i for i in zf.infolist()]
        for info in entries:
            name = info.filename
            if (name.startswith(("/", "\\")) or ".." in name.split("/") or ":" in name
                    or not name.startswith(prefix) or info.is_dir()):
                errors.append("bad entry path: %s" % name)
            elif FORBIDDEN_RE.search(name):
                errors.append("forbidden entry (save/key/cache?): %s" % name)
            elif not name.endswith(ALLOWED_EXT):
                errors.append("unexpected file type: %s" % name)
        try:
            manifest = json.loads(zf.read(prefix + "manifest.json").decode("utf-8"))
        except (KeyError, ValueError) as exc:
            errors.append("manifest.json missing or invalid: %s" % exc)
            return errors
        expected = {prefix + "manifest.json", prefix + "INSTALL.md"}
        for target in manifest.get("targets", []):
            # Each target ships its script and, optionally, its UI XML (manifest "ui").
            for item in (target, target.get("ui")):
                if not item:
                    continue
                entry = prefix + item["file"]
                expected.add(entry)
                if entry in zf.namelist() and sha256(zf.read(entry)) != item["sha256"]:
                    errors.append("%s does not match manifest checksum" % entry)
        actual = {i.filename for i in entries}
        for name in sorted(actual - expected):
            errors.append("not in expected file list: %s" % name)
        for name in sorted(expected - actual):
            errors.append("expected but missing: %s" % name)
        if len(actual) != len(entries):
            errors.append("duplicate ZIP entries")
        if not errors:
            print("release ZIP OK: %s (%d entries: %s)" % (
                zip_name, len(entries), ", ".join(sorted(n[len(prefix):] for n in actual))))
    return errors


def main(argv):
    dist = argv[1] if len(argv) > 1 else "dist"
    version = argv[2] if len(argv) > 2 else None
    errors = verify(dist, version)
    for err in errors:
        print("release verify error: %s" % err, file=sys.stderr)
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
