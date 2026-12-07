#!/usr/bin/env python3
"""Package a built MeepleMesh bundle into release assets.

Reads the output of tools/build/bundle.py (default build/release/mod) and
writes to dist/:

  meeplemesh-<version>.zip          mod bundle + manifest + INSTALL.md
  meeplemesh-<version>-INSTALL.md   the installation notes, as a separate asset
  SHA256SUMS.txt                    `sha256sum -c` compatible checksums

The ZIP is reproducible: entries are sorted, timestamps fixed to 1980-01-01,
permissions fixed to 0644 and entries stored uncompressed, so the bytes do not
depend on the zlib version or the build machine.

Only files listed in the bundle manifest (plus the generated notes) go into
the ZIP; anything else in the build directory is ignored, and files that look
like saves or keys are refused.

Standard library only. Called by scripts/build-release.sh.
"""

import argparse
import hashlib
import io
import json
import os
import re
import sys
import zipfile

FIXED_DATE = (1980, 1, 1, 0, 0, 0)
ALLOWED_EXTENSIONS = (".lua", ".xml", ".json", ".md")
FORBIDDEN_NAME_RE = re.compile(r"(TS_Save_|\.env$|\.pem$|\.key$|credential|secret)", re.I)
TEMPLATE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "INSTALL.md.in")


class PackageError(Exception):
    pass


def sha256_bytes(data):
    return hashlib.sha256(data).hexdigest()


def render_install_notes(version, channel, files):
    with open(TEMPLATE, encoding="utf-8") as fh:
        template = fh.read()
    rows = "\n".join("| `%s` | %s |" % (name, desc) for name, desc in files)
    return (template.replace("@VERSION@", version).replace("@CHANNEL@", channel)
            .replace("@FILE_TABLE@", rows))


# What each target's script is for, in the install notes' file table.
TARGET_DESCRIPTIONS = {
    "global": "TTS Global script for games built for MeepleMesh (paste into the Global tab, section 3)",
    "controller": "TTS object script of the MeepleMesh controller, for an existing mod "
                  "(paste into one object's script, section 4)",
}


def describe_target(target):
    return TARGET_DESCRIPTIONS.get(target, "TTS %s script" % target)


def zip_bytes(entries):
    """entries: list of (archive_name, bytes). Returns deterministic ZIP bytes."""
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_STORED) as zf:
        for name, data in sorted(entries):
            info = zipfile.ZipInfo(name, date_time=FIXED_DATE)
            info.compress_type = zipfile.ZIP_STORED
            info.create_system = 3  # Unix, so external_attr means POSIX mode
            info.external_attr = (0o100644 & 0xFFFF) << 16
            zf.writestr(info, data)
    return buf.getvalue()


def package(build_dir, dist_dir, version=None):
    manifest_path = os.path.join(build_dir, "manifest.json")
    if not os.path.isfile(manifest_path):
        raise PackageError("%s not found; run tools/build/bundle.py first" % manifest_path)
    with open(manifest_path, "rb") as fh:
        manifest_bytes = fh.read()
    manifest = json.loads(manifest_bytes.decode("utf-8"))
    if version and manifest["version"] != version:
        raise PackageError("bundle was built for %s, not %s" % (manifest["version"], version))
    version, channel = manifest["version"], manifest["channel"]

    prefix = "meeplemesh-%s/" % version
    entries, described = [], []
    for target in manifest["targets"]:
        name = target["file"]
        if not name.endswith(ALLOWED_EXTENSIONS) or FORBIDDEN_NAME_RE.search(name) or "/" in name:
            raise PackageError("refusing to package %r" % name)
        with open(os.path.join(build_dir, name), "rb") as fh:
            data = fh.read()
        if sha256_bytes(data) != target["sha256"]:
            raise PackageError("%s does not match its manifest checksum; rebuild" % name)
        entries.append((prefix + name, data))
        described.append((name, describe_target(target["target"])))
        ui = target.get("ui")
        if ui:
            ui_name = ui["file"]
            if not ui_name.endswith(".xml") or FORBIDDEN_NAME_RE.search(ui_name) or "/" in ui_name:
                raise PackageError("refusing to package %r" % ui_name)
            with open(os.path.join(build_dir, ui_name), "rb") as fh:
                ui_data = fh.read()
            if sha256_bytes(ui_data) != ui["sha256"]:
                raise PackageError("%s does not match its manifest checksum; rebuild" % ui_name)
            entries.append((prefix + ui_name, ui_data))
            described.append((ui_name, "TTS %s UI XML (paste into the %s UI tab)" % (
                target["target"], target["target"].capitalize())))
    entries.append((prefix + "manifest.json", manifest_bytes))
    described.append(("manifest.json", "Build manifest: version, channel, sizes, SHA-256 per script"))
    described.append(("INSTALL.md", "These notes"))

    notes = render_install_notes(version, channel, described).encode("utf-8")
    entries.append((prefix + "INSTALL.md", notes))

    os.makedirs(dist_dir, exist_ok=True)
    outputs = {
        "meeplemesh-%s.zip" % version: zip_bytes(entries),
        "meeplemesh-%s-INSTALL.md" % version: notes,
    }
    for name, data in outputs.items():
        with open(os.path.join(dist_dir, name), "wb") as fh:
            fh.write(data)
    sums = "".join("%s  %s\n" % (sha256_bytes(outputs[name]), name) for name in sorted(outputs))
    with open(os.path.join(dist_dir, "SHA256SUMS.txt"), "w", encoding="utf-8", newline="\n") as fh:
        fh.write(sums)
    for name in sorted(outputs):
        print("packaged %-36s %8d bytes" % (name, len(outputs[name])))
    print("wrote SHA256SUMS.txt:\n" + sums.rstrip())
    return sorted(outputs) + ["SHA256SUMS.txt"]


def main(argv=None):
    parser = argparse.ArgumentParser(description="Package MeepleMesh release assets.")
    parser.add_argument("--build-dir", default="build/release/mod")
    parser.add_argument("--dist", default="dist")
    parser.add_argument("--version", help="expected version (fails if the bundle differs)")
    args = parser.parse_args(argv)
    try:
        package(args.build_dir, args.dist, args.version)
    except PackageError as exc:
        print("package error: %s" % exc, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
