#!/usr/bin/env python3
"""Inspect the release assets in dist/ and fail on anything unexpected.

    python3 .github/scripts/verify-release-zip.py [dist-dir] [version]

Checks:
  * dist/ holds exactly meeplemesh-<v>.zip, meeplemesh-<v>-INSTALL.md, SHA256SUMS.txt
    and, optionally, the MeepleMesh Connector assets (issue #37, EXTRA_DIST_PATTERNS)
  * every Connector archive holds exactly the program and THIRD_PARTY_NOTICES.txt, and the notices
    list the Go toolchain version and every module linked into that program (`go version -m`);
    third-party licences require the notices to ship with the binaries (issue #45)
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
import importlib.util
import re
import subprocess
import sys
import tarfile
import tempfile
import zipfile

# MeepleMesh Connector assets (#37, connector/scripts/release.sh) that may sit next to the ZIP.
# When any is present, all six platforms must be present.
EXTRA_DIST_PATTERNS = [
    "meeplemesh-connector-*-windows-x64.zip",
    "meeplemesh-connector-*-windows-arm64.zip",
    "meeplemesh-connector-*-macos-x64.zip",
    "meeplemesh-connector-*-macos-arm64.zip",
    "meeplemesh-connector-*-linux-x64.tar.gz",
    "meeplemesh-connector-*-linux-arm64.tar.gz",
]
CONNECTOR_PREFIX = "meeplemesh-connector-"
NOTICES_NAME = "THIRD_PARTY_NOTICES.txt"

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


def _notices_module():
    here = os.path.dirname(os.path.abspath(__file__))
    path = os.path.join(here, "..", "..", "connector", "scripts", "notices.py")
    spec = importlib.util.spec_from_file_location("connector_notices", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def linked_modules(binary):
    """(Go version, {(module, version)}) linked into the binary, from `go version -m`.

    Replaceable in tests (fake binaries are not real executables).
    """
    notices = _notices_module()
    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, "binary")
        with open(path, "wb") as fh:
            fh.write(binary)
        goversion, modules = notices.parse_build_info(notices.go_build_info(path))
    return goversion, set(modules)


def archive_members(path):
    """{member name: bytes} of a Connector .zip or .tar.gz."""
    if path.endswith(".zip"):
        with zipfile.ZipFile(path) as zf:
            return {i.filename: zf.read(i) for i in zf.infolist() if not i.is_dir()}
    out = {}
    with tarfile.open(path, "r:gz") as tf:
        for m in tf.getmembers():
            if m.isfile():
                out[m.name] = tf.extractfile(m).read()
    return out


def verify_connector_archive(path):
    """Errors for one Connector archive: layout, notices present, every linked module listed."""
    name = os.path.basename(path)
    errors = []
    try:
        members = archive_members(path)
    except (OSError, zipfile.BadZipFile, tarfile.TarError, EOFError) as exc:
        return ["%s: unreadable archive: %s" % (name, exc)]
    exe = "meeplemesh-connector.exe" if "-windows-" in name else "meeplemesh-connector"
    for member in sorted(set(members) - {exe, NOTICES_NAME}):
        errors.append("%s: unexpected member %s" % (name, member))
    if exe not in members:
        errors.append("%s: missing %s" % (name, exe))
    if NOTICES_NAME not in members:
        errors.append("%s: missing %s (third-party licence notices)" % (name, NOTICES_NAME))
    if errors:
        return errors
    notices = _notices_module()
    try:
        text = members[NOTICES_NAME].decode("utf-8")
    except UnicodeDecodeError:
        return ["%s: %s is not UTF-8" % (name, NOTICES_NAME)]
    listed_go, listed = notices.parse_notices(text)
    try:
        go_version, linked = linked_modules(members[exe])
    except Exception as exc:  # noqa: BLE001 - any failure here must fail the release
        return ["%s: cannot determine the modules linked into %s: %s" % (name, exe, exc)]
    if listed_go != go_version:
        errors.append("%s: notices name toolchain %s but the binary was built with %s" % (name, listed_go, go_version))
    for module, mod_version in sorted(linked - listed):
        errors.append("%s: linked module %s %s is missing from %s" % (name, module, mod_version, NOTICES_NAME))
    for module, mod_version in sorted(listed - linked):
        errors.append("%s: %s lists %s %s, which is not linked into the binary" % (name, NOTICES_NAME, module, mod_version))
    for module, mod_version in sorted(linked & listed):
        if not re.search(r"^=+\n%s %s \([^)]+\)\n=+\n\s*\S" % (re.escape(module), re.escape(mod_version)), text, re.M):
            errors.append("%s: no licence text for %s %s in %s" % (name, module, mod_version, NOTICES_NAME))
    return errors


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

    for n in connector:
        errors.extend(verify_connector_archive(os.path.join(dist, n)))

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
