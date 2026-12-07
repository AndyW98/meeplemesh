#!/usr/bin/env bash
# Fail if the git index holds files that must never be committed:
# TTS saves, keys/credentials (including the Connector's fallback
# keys.json), Python caches, build outputs or rulebooks.
#
#   scripts/check-forbidden-files.sh [repo-dir]
#
# Checks tracked (and staged) files only, so ignored local files are fine.
# Used by `make check` and, later, by CI (#32). Exit 0 = clean, 1 = found.
set -euo pipefail

repo="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
cd "$repo"

status=0
fail() {
    echo "forbidden: $*" >&2
    status=1
}

files="$(git ls-files --cached)"

# 1. Forbidden paths and file types.
path_re='(^|/)__pycache__/|(^|/)\.env($|\.)|(^|/)keys\.json(\.tmp)?$|^(build|dist)/|(^|/)luacov\.|\.py[cod]$|\.(tts|bson|pdf|pem|key|p12|pfx)$|(^|/)TS_Save_[^/]*$|(^|/)id_(rsa|ed25519|ecdsa)[^/]*$'
while IFS= read -r path; do
    [[ -z "$path" ]] && continue
    [[ "$path" == ".env.example" || "$path" == */.env.example ]] && continue
    fail "$path (path or file type is never committed: saves, keys, caches, build output, rulebooks)"
done < <(printf '%s\n' "$files" | grep -E "$path_re" || true)

# 2. JSON files that look like TTS saves (top-level save keys).
while IFS= read -r path; do
    [[ -z "$path" ]] && continue
    if grep -Eq '"(ObjectStates|SaveName|LuaScriptState|XmlUI)"[[:space:]]*:' "$path" 2>/dev/null; then
        fail "$path (looks like a Tabletop Simulator save)"
    fi
done < <(printf '%s\n' "$files" | grep -E '\.json$' || true)

# 3. Content that looks like a secret. Patterns are deliberately specific to
#    avoid false positives; add more as providers are supported. A long
#    bearer token (32+ characters) counts too, so a pasted Authorization
#    header is caught whatever the provider (audit #65, SA-9). Tests build
#    dummy keys at run time (e.g. "sk-" .. "proj-" .. ...) so they never match.
secret_re='-----BEGIN ([A-Z]+ )?PRIVATE KEY-----|[Bb]earer [A-Za-z0-9._~+/=-]{32,}|hf_[A-Za-z0-9]{34,}|sk-(ant-|or-v1-|proj-)?[A-Za-z0-9_-]{32,}|AKIA[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9]{36}|github_pat_[A-Za-z0-9_]{40,}|xox[abpr]-[A-Za-z0-9-]{10,}|AIza[0-9A-Za-z_-]{35}'
if [[ -n "$files" ]]; then
    while IFS= read -r path; do
        [[ -z "$path" ]] && continue
        fail "$path (content matches a secret/key pattern)"
    done < <(git grep --cached -I -l -E -e "$secret_re" -- . || true)
fi

if [[ $status -eq 0 ]]; then
    echo "check-forbidden-files: OK ($(printf '%s\n' "$files" | grep -c . || true) tracked files checked)"
fi
exit $status
