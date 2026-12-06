#!/usr/bin/env python3
"""Report where MeepleMesh probe markers appear in a TTS save file (issue #1).

Usage: python3 tools/probes/scan_save.py <path to save .json>

Prints the JSON path of every string that contains a probe marker
("MMPROBE-..."), plus the marker(s) found. Values themselves are not printed,
so this is safe to run on a save that might contain other private data.
Read-only: the save file is never modified.
"""

import json
import re
import sys

MARKER = re.compile(r"MMPROBE-[A-Z0-9-]+")


def walk(node, path, hits):
    if isinstance(node, dict):
        for key, value in node.items():
            walk(value, "%s.%s" % (path, key), hits)
    elif isinstance(node, list):
        for index, value in enumerate(node):
            walk(value, "%s[%d]" % (path, index), hits)
    elif isinstance(node, str):
        found = sorted(set(MARKER.findall(node)))
        if found:
            hits.append((path, found))


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    with open(sys.argv[1], encoding="utf-8-sig") as handle:
        data = json.load(handle)
    hits = []
    walk(data, "$", hits)
    if not hits:
        print("no MMPROBE markers found")
    for path, found in hits:
        print("%s: %s" % (path, ", ".join(found)))


if __name__ == "__main__":
    main()
