#!/usr/bin/env python3
"""Package MeepleMesh Connector binaries as release assets and add their checksums.

    python3 connector/scripts/package.py --version 1.2.3 --bin-dir build/connector/bin --dist dist

--bin-dir holds <goos>-<goarch>/meeplemesh-connector[.exe] from connector/scripts/release.sh.
Writes to --dist:

  meeplemesh-connector-<v>-windows-x64.zip / -windows-arm64.zip    meeplemesh-connector.exe + notices
  meeplemesh-connector-<v>-macos-x64.zip / -macos-arm64.zip        ZIP keeps the executable bit
  meeplemesh-connector-<v>-linux-x64.tar.gz / -linux-arm64.tar.gz  tar keeps the executable bit

Every archive holds the program and THIRD_PARTY_NOTICES.txt (from notices.py, one per
<goos>-<goarch> directory next to the binary), because the licences of the linked third-party
code require the notices to accompany redistributed binaries. Windows ships as a ZIP rather than
a bare .exe for that reason.

and merges their SHA-256 lines into dist/SHA256SUMS.txt (`sha256sum -c` format, sorted by
name), keeping the mod bundle's lines. Archives are reproducible: fixed timestamps, owner
and permissions. Standard library only.
"""

import argparse
import gzip
import hashlib
import io
import os
import sys
import tarfile
import zipfile

BINARY = "meeplemesh-connector"
FIXED_DATE = (1980, 1, 1, 0, 0, 0)
FIXED_MTIME = 315532800  # 1980-01-01T00:00:00Z
NOTICES = "THIRD_PARTY_NOTICES.txt"

# (goos, goarch) -> (platform label, kind)
TARGETS = [
    ("windows", "amd64", "windows-x64", "zip"),
    ("windows", "arm64", "windows-arm64", "zip"),
    ("darwin", "amd64", "macos-x64", "zip"),
    ("darwin", "arm64", "macos-arm64", "zip"),
    ("linux", "amd64", "linux-x64", "tar.gz"),
    ("linux", "arm64", "linux-arm64", "tar.gz"),
]


class PackageError(Exception):
    pass


def asset_names(version):
    return ["%s-%s-%s.%s" % (BINARY, version, label, kind) for _os, _arch, label, kind in TARGETS]


def zip_bytes(files):
    """files: [(name, data, mode)]"""
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for name, data, mode in files:
            info = zipfile.ZipInfo(name, date_time=FIXED_DATE)
            info.compress_type = zipfile.ZIP_DEFLATED
            info.create_system = 3
            info.external_attr = ((0o100000 | mode) & 0xFFFF) << 16
            zf.writestr(info, data)
    return buf.getvalue()


def targz_bytes(files):
    raw = io.BytesIO()
    with tarfile.open(fileobj=raw, mode="w", format=tarfile.USTAR_FORMAT) as tf:
        for name, data, mode in files:
            info = tarfile.TarInfo(name)
            info.size = len(data)
            info.mode = mode
            info.mtime = FIXED_MTIME
            info.uid = info.gid = 0
            info.uname = info.gname = ""
            tf.addfile(info, io.BytesIO(data))
    out = io.BytesIO()
    with gzip.GzipFile(filename="", mode="wb", fileobj=out, mtime=0) as gz:
        gz.write(raw.getvalue())
    return out.getvalue()


def merge_sums(dist, new_names):
    path = os.path.join(dist, "SHA256SUMS.txt")
    entries = {}
    if os.path.isfile(path):
        with open(path, encoding="utf-8") as fh:
            for line in fh:
                line = line.rstrip("\n")
                if line:
                    digest, _, name = line.partition("  ")
                    entries[name] = digest
    for name in new_names:
        with open(os.path.join(dist, name), "rb") as fh:
            entries[name] = hashlib.sha256(fh.read()).hexdigest()
    with open(path, "w", encoding="utf-8", newline="\n") as fh:
        for name in sorted(entries):
            fh.write("%s  %s\n" % (entries[name], name))


def package(bin_dir, dist, version):
    os.makedirs(dist, exist_ok=True)
    written = []
    for goos, goarch, label, kind in TARGETS:
        exe = BINARY + (".exe" if goos == "windows" else "")
        src = os.path.join(bin_dir, "%s-%s" % (goos, goarch), exe)
        if not os.path.isfile(src):
            raise PackageError("missing binary %s; run connector/scripts/release.sh" % src)
        notices_src = os.path.join(bin_dir, "%s-%s" % (goos, goarch), NOTICES)
        if not os.path.isfile(notices_src):
            raise PackageError("missing %s; run connector/scripts/release.sh" % notices_src)
        with open(src, "rb") as fh:
            data = fh.read()
        with open(notices_src, "rb") as fh:
            notices = fh.read()
        files = [(exe, data, 0o755), (NOTICES, notices, 0o644)]
        name = "%s-%s-%s.%s" % (BINARY, version, label, kind)
        out = os.path.join(dist, name)
        with open(out, "wb") as fh:
            fh.write(zip_bytes(files) if kind == "zip" else targz_bytes(files))
        written.append(name)
        print("connector asset: %s (%d bytes)" % (name, os.path.getsize(out)))
    merge_sums(dist, written)
    return written


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--version", required=True)
    parser.add_argument("--bin-dir", required=True)
    parser.add_argument("--dist", default="dist")
    args = parser.parse_args(argv)
    try:
        package(args.bin_dir, args.dist, args.version)
    except PackageError as exc:
        print("package error: %s" % exc, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
