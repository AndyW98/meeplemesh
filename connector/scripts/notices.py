#!/usr/bin/env python3
"""Generate THIRD_PARTY_NOTICES.txt for one built MeepleMesh Connector binary.

    python3 connector/scripts/notices.py --binary build/connector/bin/linux-amd64/meeplemesh-connector \\
        --out build/connector/bin/linux-amd64/THIRD_PARTY_NOTICES.txt

The module list comes from the binary itself (`go version -m <binary>`), so it names exactly the
modules linked into that GOOS/GOARCH build (test-only modules never appear; Windows links
wincred and x/sys, Linux links godbus). Each module's licence text is read from the module
source in the Go module cache; the Go toolchain's own LICENSE comes from GOROOT.

The build fails (exit 1) when a linked module has no licence file, when its licence is not on the
allow-list (MIT, BSD-2-Clause, BSD-3-Clause, Apache-2.0, ISC) or cannot be identified, or when the
module is replaced by a local path. Licence detection is deliberately conservative: it matches
distinctive standard phrases and refuses anything ambiguous, so a new or changed dependency is
a conscious decision (add it here after reading its licence).

The output is deterministic (no timestamps). Standard library only.
"""

import argparse
import os
import re
import subprocess
import sys

NOTICES_NAME = "THIRD_PARTY_NOTICES.txt"
ALLOWED = ("MIT", "BSD-2-Clause", "BSD-3-Clause", "Apache-2.0", "ISC")
LICENCE_FILES = ("LICENSE", "LICENSE.txt", "LICENSE.md", "LICENCE", "LICENCE.txt", "COPYING", "COPYING.txt")
MODULE_LINE = re.compile(r"^Module: (\S+) (\S+) \(([^)]+)\)$", re.M)
TOOLCHAIN_LINE = re.compile(r"^Toolchain: (go\S+) \(([^)]+)\)$", re.M)


class NoticeError(Exception):
    pass


def parse_build_info(text):
    """Parse `go version -m` output into (go version, [(module path, version)])."""
    lines = text.splitlines()
    m = re.match(r"^\S.*: (go[0-9]\S*)\s*$", lines[0]) if lines else None
    if not m:
        raise NoticeError("not `go version -m` output (no Go version on the first line)")
    modules = []
    for line in lines[1:]:
        parts = line.split("\t")
        parts = [p for p in parts if p != ""]
        if len(parts) >= 3 and parts[0] == "dep":
            modules.append((parts[1], parts[2]))
        elif parts and parts[0] == "=>":
            raise NoticeError("replaced module is not supported: %s" % line.strip())
    return m.group(1), sorted(set(modules))


def escape_path(path):
    """Module cache directory escaping: uppercase letters become '!' + lowercase."""
    return re.sub(r"[A-Z]", lambda c: "!" + c.group(0).lower(), path)


def find_licence_file(module_dir):
    for name in LICENCE_FILES:
        candidate = os.path.join(module_dir, name)
        if os.path.isfile(candidate):
            return candidate
    return None


def norm(text):
    return re.sub(r"\s+", " ", text).strip().lower()


def classify(text):
    """Return the SPDX id of a licence text, or None when it is not clearly one allowed licence."""
    t = norm(text)
    if "advertising" in t:  # advertising clauses (old BSD, OpenSSL-style) are not on the allow-list
        return None
    found = []
    if "apache license" in t and "version 2.0, january 2004" in t and "terms and conditions for use, reproduction" in t:
        found.append("Apache-2.0")
    if ("permission is hereby granted, free of charge, to any person obtaining a copy" in t
            and "the above copyright notice and this permission notice shall be included" in t
            and 'the software is provided "as is"' in t):
        found.append("MIT")
    if ("permission to use, copy, modify, and/or distribute this software for any purpose with or without fee"
            in t and "the software is provided \"as is\"" in t):
        found.append("ISC")
    if "redistribution and use in source and binary forms, with or without modification, are permitted" in t:
        c1 = "redistributions of source code must retain the above copyright notice" in t
        c2 = "redistributions in binary form must reproduce the above copyright notice" in t
        c3 = "neither the name" in t and ("endorse or promote" in t)
        extra = "advertising materials" in t or "all advertising" in t
        if c1 and c2 and not extra:
            found.append("BSD-3-Clause" if c3 else "BSD-2-Clause")
            if not c3 and "endorse" in t:
                found.pop()  # odd wording: do not guess
    return found[0] if len(found) == 1 else None


def module_entry(modcache, path, version):
    mdir = os.path.join(modcache, escape_path(path) + "@" + version)
    if not os.path.isdir(mdir):
        raise NoticeError("module %s %s is not in the module cache (%s)" % (path, version, mdir))
    lic = find_licence_file(mdir)
    if not lic:
        raise NoticeError("no licence file found for linked module %s %s" % (path, version))
    with open(lic, encoding="utf-8", errors="strict") as fh:
        text = fh.read()
    spdx = classify(text)
    if spdx is None or spdx not in ALLOWED:
        raise NoticeError(
            "licence of linked module %s %s is not on the allow-list (%s) or could not be identified; "
            "read %s and decide consciously" % (path, version, ", ".join(ALLOWED), lic))
    return spdx, text


def generate(build_info_text, modcache, goroot):
    """Return the notices text for one binary."""
    goversion, modules = parse_build_info(build_info_text)
    toolchain_lic = os.path.join(goroot, "LICENSE")
    if not os.path.isfile(toolchain_lic):
        raise NoticeError("Go toolchain licence not found at %s" % toolchain_lic)
    with open(toolchain_lic, encoding="utf-8") as fh:
        go_text = fh.read()
    go_spdx = classify(go_text)
    if go_spdx not in ALLOWED:
        raise NoticeError("Go toolchain licence %s is not on the allow-list" % toolchain_lic)

    entries = [(path, version) + module_entry(modcache, path, version) for path, version in modules]

    out = []
    out.append("THIRD-PARTY NOTICES for the MeepleMesh Connector\n")
    out.append("The Connector binary in this archive contains the third-party software listed below, "
               "which is distributed under the licences reproduced after the list. The list was "
               "generated from the modules linked into this exact binary.\n\n")
    out.append("== Linked software ==\n")
    out.append("Toolchain: %s (%s)\n" % (goversion, go_spdx))
    out.append("  Go standard library and runtime, compiled into the binary.\n")
    for path, version, spdx, _text in entries:
        out.append("Module: %s %s (%s)\n" % (path, version, spdx))
    out.append("\n")
    sep = "=" * 78 + "\n"
    out.append(sep + "Go standard library and runtime (%s)\n" % goversion + sep + "\n")
    out.append(go_text.rstrip("\n") + "\n\n")
    for path, version, spdx, text in entries:
        out.append(sep + "%s %s (%s)\n" % (path, version, spdx) + sep + "\n")
        out.append(text.rstrip("\n") + "\n\n")
    return "".join(out)


def parse_notices(text):
    """(toolchain version or None, {(module, version)}) as listed in a notices file."""
    tc = TOOLCHAIN_LINE.search(text)
    return (tc.group(1) if tc else None), {(m.group(1), m.group(2)) for m in MODULE_LINE.finditer(text)}


def go_build_info(binary, go="go"):
    try:
        res = subprocess.run([go, "version", "-m", binary], capture_output=True, text=True, check=False)
    except OSError as exc:
        raise NoticeError("cannot run `%s version -m`: %s" % (go, exc))
    if res.returncode != 0:
        raise NoticeError("`go version -m %s` failed: %s" % (binary, res.stderr.strip()))
    return res.stdout


def go_env(name, go="go"):
    res = subprocess.run([go, "env", name], capture_output=True, text=True, check=False)
    if res.returncode != 0 or not res.stdout.strip():
        raise NoticeError("`go env %s` failed: %s" % (name, res.stderr.strip()))
    return res.stdout.strip()


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--binary", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--modcache", help="default: `go env GOMODCACHE`")
    parser.add_argument("--goroot", help="default: `go env GOROOT`")
    parser.add_argument("--go", default="go")
    args = parser.parse_args(argv)
    try:
        text = generate(go_build_info(args.binary, args.go),
                        args.modcache or go_env("GOMODCACHE", args.go),
                        args.goroot or go_env("GOROOT", args.go))
    except NoticeError as exc:
        print("notices error: %s" % exc, file=sys.stderr)
        return 1
    with open(args.out, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(text)
    _tc, mods = parse_notices(text)
    print("notices: %s (%d modules + Go toolchain)" % (args.out, len(mods)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
