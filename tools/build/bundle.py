#!/usr/bin/env python3
"""Bundle MeepleMesh Lua modules into one script per TTS target.

TTS (MoonSharp, Lua 5.2 based) has no runtime `require`, `load` or `io`
(audit LUA-2..LUA-4, decision D1). This tool resolves every
`require("module.name")` statically, starting from each entry script in
`mod/` (`mod/global.lua` -> target `global`), and writes one self-contained
script per target to the output directory, plus `manifest.json`. A target's
XML UI (`mod/<target>.xml`, e.g. `mod/global.xml`), if present, is copied
next to its script with LF line endings and listed under the target's `ui`
key in the manifest.

It also generates the module `sdk.build_info` holding the version and release
channel given on the command line (nobody edits a version in source) and,
for entry scripts that require it, `sdk.build_ui` holding the text of every
`mod/<target>.xml` (the controller object builds its panel from it, #66).

The output is reproducible: the same sources, version and channel give
byte-identical files (no timestamps, absolute paths, hostnames or random
ordering; modules are sorted by name; line endings are normalised to LF).
`tests/tools/test_bundle.py` checks this.

Standard library only (Python 3.8+), so CI needs nothing extra to build.

Usage:
  python3 tools/build/bundle.py [--version 1.2.3] [--channel stable]
                                [--out build/mod] [--root .]
"""

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys

PRODUCT = "MeepleMesh"
DEFAULT_VERSION = "0.0.0-dev"
DEFAULT_CHANNEL = "dev"
CHANNELS = ("dev", "beta", "stable")
BUILD_INFO_MODULE = "sdk.build_info"
# Generated module holding the text of every mod/<target>.xml, keyed by target,
# for scripts that build their UI at run time (the controller object, #66).
BUILD_UI_MODULE = "sdk.build_ui"
# Top-level directories that may hold bundled modules.
MODULE_ROOTS = ("sdk", "adapters")
ENTRY_DIR = "mod"

# Semantic Versioning 2.0.0, without a leading "v".
SEMVER_RE = re.compile(
    r"^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)"
    r"(?:-((?:0|[1-9]\d*|\d*[a-zA-Z-][0-9a-zA-Z-]*)(?:\.(?:0|[1-9]\d*|\d*[a-zA-Z-][0-9a-zA-Z-]*))*))?"
    r"(?:\+([0-9a-zA-Z-]+(?:\.[0-9a-zA-Z-]+)*))?$"
)
MODULE_NAME_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)*$")


class BuildError(Exception):
    """A problem in the sources or arguments; reported without a traceback."""


# ---------------------------------------------------------------------------
# Validation of injected values


def validate_version(version, channel):
    if not SEMVER_RE.match(version or ""):
        raise BuildError("version %r is not a semantic version (e.g. 1.2.3, 1.3.0-beta.1)" % version)
    if channel not in CHANNELS:
        raise BuildError("channel %r must be one of %s" % (channel, ", ".join(CHANNELS)))
    prerelease = SEMVER_RE.match(version).group(4)
    if channel == "stable" and prerelease:
        raise BuildError("stable channel needs a release version, got prerelease %r" % version)
    if channel == "dev" and not prerelease:
        raise BuildError("dev channel needs a prerelease version such as 0.0.0-dev, got %r" % version)


# ---------------------------------------------------------------------------
# Minimal Lua tokenizer: enough to find `require` calls outside strings and
# comments. Returns a list of (kind, value) with kind in name/string/op.

_LONG_OPEN_RE = re.compile(r"\[(=*)\[")
_NAME_RE = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
_NUMBER_RE = re.compile(r"0[xX][0-9a-fA-F.]+(?:[pP][+-]?\d+)?|\d*\.?\d+(?:[eE][+-]?\d+)?")
_ESCAPES = {"n": "\n", "t": "\t", "r": "\r", "\\": "\\", '"': '"', "'": "'", "a": "\a",
            "b": "\b", "f": "\f", "v": "\v", "\n": "\n"}


def tokenize(src, path):
    tokens, i, n, line = [], 0, len(src), 1

    def fail(msg):
        raise BuildError("%s:%d: %s" % (path, line, msg))

    while i < n:
        c = src[i]
        if c == "\n":
            line += 1
            i += 1
        elif c in " \t\r\f\v":
            i += 1
        elif src.startswith("--", i):
            m = _LONG_OPEN_RE.match(src, i + 2)
            if m:
                close = "]" + m.group(1) + "]"
                end = src.find(close, m.end())
                if end < 0:
                    fail("unterminated long comment")
                line += src.count("\n", i, end)
                i = end + len(close)
            else:
                end = src.find("\n", i)
                i = n if end < 0 else end
        elif c == "[" and _LONG_OPEN_RE.match(src, i):
            m = _LONG_OPEN_RE.match(src, i)
            close = "]" + m.group(1) + "]"
            end = src.find(close, m.end())
            if end < 0:
                fail("unterminated long string")
            value = src[m.end():end]
            if value.startswith("\n"):
                value = value[1:]
            tokens.append(("string", value, line))
            line += src.count("\n", i, end)
            i = end + len(close)
        elif c in "\"'":
            j, out = i + 1, []
            while True:
                if j >= n or src[j] == "\n":
                    fail("unterminated string")
                ch = src[j]
                if ch == c:
                    break
                if ch == "\\":
                    nxt = src[j + 1] if j + 1 < n else ""
                    out.append(_ESCAPES.get(nxt, nxt))
                    j += 2
                    continue
                out.append(ch)
                j += 1
            tokens.append(("string", "".join(out), line))
            i = j + 1
        elif _NAME_RE.match(src, i):
            m = _NAME_RE.match(src, i)
            tokens.append(("name", m.group(0), line))
            i = m.end()
        elif c.isdigit() or (c == "." and i + 1 < n and src[i + 1].isdigit()):
            m = _NUMBER_RE.match(src, i)
            i = m.end() if m and m.end() > i else i + 1
        else:
            for op in ("...", "..", "==", "~=", "<=", ">=", "::"):
                if src.startswith(op, i):
                    tokens.append(("op", op, line))
                    i += len(op)
                    break
            else:
                tokens.append(("op", c, line))
                i += 1
    return tokens


def find_requires(src, path):
    """Return (required, optional) module names; reject dynamic requires.

    Accepted forms:  require("a.b")   require "a.b"   pcall(require, "a.b")
    The pcall form marks an optional dependency (bundled only if it exists).
    """
    toks = tokenize(src, path)
    required, optional = [], []

    def tok(k):
        return toks[k] if 0 <= k < len(toks) else (None, None, None)

    for k, (kind, value, line) in enumerate(toks):
        if kind != "name" or value != "require":
            continue
        prev = tok(k - 1)
        if prev[0] == "op" and prev[1] in (".", ":"):
            continue  # field access such as foo.require
        if prev[0] == "name" and prev[1] in ("local", "function"):
            raise BuildError("%s:%d: redefining require is not allowed" % (path, line))
        nxt, nxt2, nxt3 = tok(k + 1), tok(k + 2), tok(k + 3)
        if nxt[0] == "string":
            required.append((nxt[1], line))
        elif nxt[1] == "(" and nxt2[0] == "string" and nxt3[1] == ")":
            required.append((nxt2[1], line))
        elif (prev[1] == "(" and tok(k - 2)[1] == "pcall" and nxt[1] == ","
              and nxt2[0] == "string" and nxt3[1] == ")"):
            optional.append((nxt2[1], line))
        else:
            raise BuildError(
                "%s:%d: require must be called with a string literal module name "
                "(TTS has no runtime require; the bundler resolves names at build time)" % (path, line))
    for name, line in required + optional:
        if not MODULE_NAME_RE.match(name):
            raise BuildError("%s:%d: invalid module name %r" % (path, line, name))
    return required, optional


# ---------------------------------------------------------------------------
# Source loading


def read_lua(root, rel_path):
    full = os.path.join(root, rel_path)
    with open(full, "rb") as fh:
        raw = fh.read()
    if raw.startswith(b"\xef\xbb\xbf"):
        raise BuildError("%s: remove the UTF-8 byte order mark" % rel_path)
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise BuildError("%s: not valid UTF-8 (%s)" % (rel_path, exc))
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    if text.startswith("#"):
        raise BuildError("%s: shebang lines are not valid in TTS scripts" % rel_path)
    if not text.endswith("\n"):
        text += "\n"
    return text


def read_xml(root, rel_path):
    """Read a UI XML file as UTF-8 text with LF line endings (no BOM)."""
    with open(os.path.join(root, rel_path), "rb") as fh:
        raw = fh.read()
    if raw.startswith(b"\xef\xbb\xbf"):
        raise BuildError("%s: remove the UTF-8 byte order mark" % rel_path)
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise BuildError("%s: not valid UTF-8 (%s)" % (rel_path, exc))
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    if not text.endswith("\n"):
        text += "\n"
    return text


def module_path(name):
    parts = name.split(".")
    if parts[0] not in MODULE_ROOTS:
        raise BuildError("module %r is outside %s" % (name, "/".join(MODULE_ROOTS)))
    return "/".join(parts) + ".lua"


def build_info_source(version, channel):
    # version and channel are validated, so no escaping is needed.
    return "return {\n    version = \"%s\",\n    channel = \"%s\",\n}\n" % (version, channel)


def lua_long_string(text):
    """`text` as a Lua long string literal whose brackets do not occur in it."""
    level = 0
    while ("]" + "=" * level + "]") in text:
        level += 1
    eq = "=" * level
    # A newline right after the opening bracket is skipped by Lua, so add one.
    return "[" + eq + "[\n" + text + "]" + eq + "]"


def build_ui_source(root):
    """Lua source of sdk.build_ui: { <target> = "<mod/<target>.xml text>" }."""
    entry_dir = os.path.join(root, ENTRY_DIR)
    names = sorted(f for f in os.listdir(entry_dir) if f.endswith(".xml")) if os.path.isdir(entry_dir) else []
    lines = ["return {\n"]
    for name in names:
        key = name[:-4]
        if not re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", key):
            raise BuildError("%s/%s: UI file names must be Lua identifiers" % (ENTRY_DIR, name))
        lines.append("    %s = %s,\n" % (key, lua_long_string(read_xml(root, ENTRY_DIR + "/" + name))))
    lines.append("}\n")
    return "".join(lines)


def collect_modules(root, entry_rel, version, channel):
    """Resolve the dependency closure of an entry script.

    Returns (entry_source, {module_name: (rel_path, source)}).
    """
    entry_src = read_lua(root, entry_rel)
    modules = {}
    pending = []
    stack_req, stack_opt = find_requires(entry_src, entry_rel)
    pending.extend((name, entry_rel, line, False) for name, line in stack_req)
    pending.extend((name, entry_rel, line, True) for name, line in stack_opt)
    while pending:
        name, from_path, line, is_optional = pending.pop(0)
        if name in modules:
            continue
        if name == BUILD_INFO_MODULE:
            modules[name] = ("generated by tools/build/bundle.py", build_info_source(version, channel))
            continue
        if name == BUILD_UI_MODULE:
            modules[name] = ("generated by tools/build/bundle.py from %s/*.xml" % ENTRY_DIR, build_ui_source(root))
            continue
        try:
            rel = module_path(name)
        except BuildError as exc:
            if is_optional:
                continue
            raise BuildError("%s:%d: %s" % (from_path, line, exc))
        if not os.path.isfile(os.path.join(root, rel)):
            if is_optional:
                continue
            raise BuildError("%s:%d: module %r not found (expected %s)" % (from_path, line, name, rel))
        src = read_lua(root, rel)
        modules[name] = (rel, src)
        req, opt = find_requires(src, rel)
        if rel.startswith("sdk/"):
            for dep, ln in req + opt:
                if dep.split(".")[0] == "adapters":
                    raise BuildError("%s:%d: sdk/ must not require adapters (keep the SDK "
                                     "game-independent)" % (rel, ln))
        pending.extend((n, rel, ln, False) for n, ln in req)
        pending.extend((n, rel, ln, True) for n, ln in opt)
    return entry_src, modules


# ---------------------------------------------------------------------------
# Bundle rendering

PRELUDE = """\
local __mm_modules, __mm_loaded, __mm_loading = {}, {}, {}
local function require(name)
    local value = __mm_loaded[name]
    if value ~= nil then return value end
    local loader = __mm_modules[name]
    if loader == nil then
        error("module '" .. tostring(name) .. "' is not in this bundle", 2)
    end
    if __mm_loading[name] then
        error("circular require of module '" .. name .. "'", 2)
    end
    __mm_loading[name] = true
    value = loader(name)
    __mm_loading[name] = nil
    if value == nil then value = true end
    __mm_loaded[name] = value
    return value
end
"""


def render_bundle(target, entry_rel, entry_src, modules, version, channel):
    names = sorted(modules)
    out = [
        "-- %s %s (%s): %s script bundle.\n" % (PRODUCT, version, channel, target),
        "-- GENERATED by tools/build/bundle.py from the MeepleMesh repository. Do not edit:\n",
        "-- change the sources and rebuild. Modules: %s\n" % (", ".join(names) or "(none)"),
        "-- luacheck: ignore\n",
        PRELUDE,
    ]
    for name in names:
        rel, src = modules[name]
        out.append("\n-- module %s (%s)\n" % (name, rel))
        out.append("__mm_modules[%s] = function(...)\n" % json.dumps(name))
        out.append(src)
        out.append("end\n")
    out.append("\n-- entry %s\n" % entry_rel)
    out.append(entry_src)
    return "".join(out)


def find_luac():
    for candidate in ("luac5.2", "luac"):
        path = shutil.which(candidate)
        if path:
            return path
    return None


def syntax_check(path, luac):
    result = subprocess.run([luac, "-p", path], stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            universal_newlines=True)
    if result.returncode != 0:
        raise BuildError("syntax check failed for %s:\n%s" % (path, result.stdout.strip()))


def discover_entries(root):
    entry_dir = os.path.join(root, ENTRY_DIR)
    if not os.path.isdir(entry_dir):
        raise BuildError("no %s/ directory with entry scripts" % ENTRY_DIR)
    entries = sorted(f for f in os.listdir(entry_dir) if f.endswith(".lua"))
    if not entries:
        raise BuildError("no entry scripts in %s/" % ENTRY_DIR)
    return [(f[:-4], ENTRY_DIR + "/" + f) for f in entries]


def build(root, out_dir, version=DEFAULT_VERSION, channel=DEFAULT_CHANNEL, syntax="auto", log=print):
    """Build every target. Returns the manifest dict."""
    validate_version(version, channel)
    luac = find_luac() if syntax != "off" else None
    if syntax == "on" and not luac:
        raise BuildError("luac5.2 not found; install it (scripts/install-tools.sh) or pass --syntax-check off")
    os.makedirs(out_dir, exist_ok=True)
    targets = []
    for target, entry_rel in discover_entries(root):
        entry_src, modules = collect_modules(root, entry_rel, version, channel)
        text = render_bundle(target, entry_rel, entry_src, modules, version, channel)
        data = text.encode("utf-8")
        file_name = target + ".lua"
        out_path = os.path.join(out_dir, file_name)
        with open(out_path, "wb") as fh:
            fh.write(data)
        if luac:
            syntax_check(out_path, luac)
        digest = hashlib.sha256(data).hexdigest()
        entry = {
            "target": target,
            "entry": entry_rel,
            "file": file_name,
            "bytes": len(data),
            "sha256": digest,
            "modules": sorted(modules),
        }
        log("built %-12s %8d bytes (%.1f KiB)  sha256 %s  modules: %s" % (
            file_name, len(data), len(data) / 1024.0, digest[:16], ", ".join(sorted(modules))))
        xml_rel = entry_rel[:-4] + ".xml"
        if os.path.isfile(os.path.join(root, xml_rel)):
            xml_data = read_xml(root, xml_rel).encode("utf-8")
            xml_name = target + ".xml"
            with open(os.path.join(out_dir, xml_name), "wb") as fh:
                fh.write(xml_data)
            xml_digest = hashlib.sha256(xml_data).hexdigest()
            entry["ui"] = {"source": xml_rel, "file": xml_name, "bytes": len(xml_data), "sha256": xml_digest}
            log("built %-12s %8d bytes (%.1f KiB)  sha256 %s  (UI XML)" % (
                xml_name, len(xml_data), len(xml_data) / 1024.0, xml_digest[:16]))
        targets.append(entry)
        if not luac:
            log("warning: %s not syntax-checked (luac5.2 not found)" % file_name)
    manifest = {
        "product": PRODUCT,
        "version": version,
        "channel": channel,
        "lua_dialect": "Lua 5.2 (MoonSharp in Tabletop Simulator)",
        "targets": targets,
    }
    with open(os.path.join(out_dir, "manifest.json"), "w", encoding="utf-8", newline="\n") as fh:
        json.dump(manifest, fh, indent=2, sort_keys=True)
        fh.write("\n")
    total = sum(t["bytes"] + t.get("ui", {}).get("bytes", 0) for t in targets)
    log("bundle size: %d bytes total in %d target(s); version %s, channel %s -> %s" % (
        total, len(targets), version, channel, out_dir))
    return manifest


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--version", default=DEFAULT_VERSION, help="semantic version (default %(default)s)")
    parser.add_argument("--channel", default=DEFAULT_CHANNEL, choices=CHANNELS,
                        help="release channel (default %(default)s)")
    parser.add_argument("--out", default="build/mod", help="output directory (default %(default)s)")
    parser.add_argument("--root", default=".", help="repository root (default %(default)s)")
    parser.add_argument("--syntax-check", choices=("auto", "on", "off"), default="auto",
                        help="compile-check bundles with luac5.2 (default %(default)s: if installed)")
    args = parser.parse_args(argv)
    try:
        build(args.root, args.out, args.version, args.channel, args.syntax_check)
    except BuildError as exc:
        print("build error: %s" % exc, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
