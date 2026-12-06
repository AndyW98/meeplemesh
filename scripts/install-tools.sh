#!/usr/bin/env bash
# Install the MeepleMesh build/test toolchain on Debian/Ubuntu (CI: ubuntu-latest).
#
#   scripts/install-tools.sh          install what is missing (idempotent)
#   scripts/install-tools.sh --check  only report what is installed; exit 1 if anything is missing
#
# Installs: lua5.2 + luac5.2 (TTS dialect, audit D2), luarocks, and for Lua 5.2:
# busted, luacheck, luacov (pinned below; luacov >= 0.16 ships the HTML reporter). python3 is assumed
# (preinstalled on GitHub runners); the build and deploy tools use its
# standard library only.
set -euo pipefail

BUSTED_VERSION="2.2.0-1"
LUACHECK_VERSION="1.1.2-1"
LUACOV_VERSION="0.17.0-1"
# luacov.reporter.html requires datafile, but luacov's rockspec does not declare it.
DATAFILE_VERSION="0.11-1"
# datafile locates luacov's HTML assets through LuaRocks' own Lua modules. Some
# distro luarocks packages ship those only for their default Lua, not 5.2.
LUAROCKS_ROCK_VERSION="3.8.0-1"
APT_PACKAGES=(lua5.2 liblua5.2-dev luarocks build-essential unzip)

check_only=0
[[ "${1:-}" == "--check" ]] && check_only=1

sudo_cmd=()
if [[ $(id -u) -ne 0 ]]; then
    sudo_cmd=(sudo)
fi

missing=0
report() {
    local name="$1" ok="$2"
    if [[ "$ok" == 1 ]]; then echo "ok       $name"; else echo "missing  $name"; missing=1; fi
}

have() { command -v "$1" >/dev/null 2>&1; }
# On failure, show why (first lines of the Lua error) on stderr to make CI logs actionable.
lua_module() {
    local err
    if err=$(lua5.2 -e "require('$1')" 2>&1 >/dev/null); then return 0; fi
    printf '  require(%s) failed:\n%s\n' "$1" "$(printf '%s\n' "$err" | head -5 | sed 's/^/    /')" >&2
    return 1
}

check_all() {
    missing=0
    report "python3"      "$(have python3 && echo 1 || echo 0)"
    report "lua5.2"       "$(have lua5.2 && echo 1 || echo 0)"
    report "luac5.2"      "$(have luac5.2 && echo 1 || echo 0)"
    report "busted (5.2)" "$(have busted && have lua5.2 && lua_module busted.runner && echo 1 || echo 0)"
    report "luacheck"     "$(have luacheck && echo 1 || echo 0)"
    report "luacov (5.2)" "$(have lua5.2 && lua_module luacov.runner && echo 1 || echo 0)"
    report "luacov html" "$(have lua5.2 && lua_module luacov.reporter.html && echo 1 || echo 0)"
}

if [[ $check_only -eq 1 ]]; then
    check_all
    exit $missing
fi

if ! have lua5.2 || ! have luac5.2 || ! have luarocks; then
    echo "installing apt packages: ${APT_PACKAGES[*]}"
    "${sudo_cmd[@]}" apt-get update -q
    DEBIAN_FRONTEND=noninteractive "${sudo_cmd[@]}" apt-get install -y -q "${APT_PACKAGES[@]}"
fi

# Install rocks into the system tree so every user (e.g. the CI runner user, not
# root) finds the modules and executables: sudo luarocks otherwise defaults to
# root's per-user tree (~root/.luarocks), invisible to the invoking user.
ROCKS_TREE="/usr/local"

rock() {
    local name="$1" version="$2"
    if luarocks --lua-version=5.2 --tree="$ROCKS_TREE" show "$name" 2>/dev/null | grep -q "^$name ${version%-*}"; then
        echo "rock $name $version already installed"
    else
        echo "installing rock $name $version for Lua 5.2"
        "${sudo_cmd[@]}" luarocks --lua-version=5.2 --tree="$ROCKS_TREE" install "$name" "$version"
    fi
}

rock busted "$BUSTED_VERSION"
rock luacheck "$LUACHECK_VERSION"
rock luacov "$LUACOV_VERSION"
rock datafile "$DATAFILE_VERSION"
if ! lua_module luarocks.core.cfg 2>/dev/null; then
    rock luarocks "$LUAROCKS_ROCK_VERSION"
fi

check_all
exit $missing
