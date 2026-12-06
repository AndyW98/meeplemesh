#!/usr/bin/env bash
# Cross-compile the MeepleMesh Connector and add its release assets to dist/.
#
#   connector/scripts/release.sh <version> [dist-dir]
#
# Run after scripts/build-release.sh (which recreates dist/): this adds six assets
# (Windows/macOS/Linux, x64 and arm64), each with its THIRD_PARTY_NOTICES.txt generated from the
# modules linked into that binary (notices.py; fails on a missing or non-allow-listed licence),
# and merges their SHA-256 lines into dist/SHA256SUMS.txt. Static binaries (CGO_ENABLED=0), reproducible flags
# (-trimpath, no VCS stamp, empty build id). No code signing.
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
    echo "usage: $0 <version> [dist-dir]" >&2
    exit 2
fi
version="$1"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
dist="${2:-$root/dist}"
[[ "$dist" = /* ]] || dist="$root/$dist"
bin_dir="$root/build/connector/bin"
rm -rf "$bin_dir"

export CGO_ENABLED=0 GOFLAGS="-mod=readonly" GOTOOLCHAIN="${GOTOOLCHAIN:-local}"
cd "$root/connector"
for target in windows/amd64 windows/arm64 darwin/amd64 darwin/arm64 linux/amd64 linux/arm64; do
    goos="${target%/*}"
    goarch="${target#*/}"
    exe="meeplemesh-connector"
    [[ "$goos" == "windows" ]] && exe="$exe.exe"
    GOOS="$goos" GOARCH="$goarch" go build -trimpath -buildvcs=false \
        -ldflags "-s -w -buildid= -X main.version=$version" \
        -o "$bin_dir/$goos-$goarch/$exe" ./cmd/meeplemesh-connector
    python3 "$root/connector/scripts/notices.py" --binary "$bin_dir/$goos-$goarch/$exe" \
        --out "$bin_dir/$goos-$goarch/THIRD_PARTY_NOTICES.txt"
done
cd "$root"
python3 connector/scripts/package.py --version "$version" --bin-dir "$bin_dir" --dist "$dist"
