#!/usr/bin/env bash
# Build MeepleMesh release assets into dist/.
#
#   scripts/build-release.sh <version> [channel]
#
# <version>  semantic version without "v" (semantic-release: ${nextRelease.version})
# [channel]  stable | beta | dev; default: stable for X.Y.Z, beta for prereleases
#
# Produces dist/meeplemesh-<version>.zip, dist/meeplemesh-<version>-INSTALL.md
# and dist/SHA256SUMS.txt. Reproducible: the same commit and version give
# byte-identical files. Intended for semantic-release's exec plugin (#32):
#   prepareCmd: "scripts/build-release.sh ${nextRelease.version}"
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
    echo "usage: $0 <version> [stable|beta|dev]" >&2
    exit 2
fi

version="$1"
if [[ $# -eq 2 ]]; then
    channel="$2"
elif [[ "$version" == *-* ]]; then
    channel="beta"
else
    channel="stable"
fi

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

build_dir="build/release/mod"
rm -rf "$build_dir" dist
python3 tools/build/bundle.py --version "$version" --channel "$channel" --out "$build_dir" \
    --syntax-check "${MM_SYNTAX_CHECK:-on}"
python3 tools/build/package_release.py --build-dir "$build_dir" --dist dist --version "$version"
