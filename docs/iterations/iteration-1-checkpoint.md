# Iteration 1 checkpoint — SDK foundation

Status: **integrated on `iteration/1`, merged to `main` 2026-12-06** (owner-directed, git-only flow).
Prepared: 2026-12-06 by the agent session on the owner's machine (aarch64 Linux, no Tabletop
Simulator installed).

This page is written from **actual runs** (CI and local test executions on the dates shown). Every
claim carries a label from the acceptance criteria: **verified** (run in TTS or CI with evidence),
**mocked** (ran against stubs), **documented only** (primary source, not run), **blocked** (needs
the owner's TTS machine, not run).

## What iteration 1 delivered

The complete SDK foundation for MeepleMesh, per the
[iteration 1 acceptance criteria](iteration-1-acceptance-criteria.md) (copied into issues #1–#5,
#32–#34, 2026-12-06):

- **TTS API audit** with runnable in-game probes (`docs/developer/tts-api-audit.md`,
  `tools/probes/`) and a recorded decisions list.
- **Lua SDK** (`sdk/` — state, agents, providers, ui, board, security, connector, updates) with a
  reproducible bundling build, version stamping, luacheck with TTS globals, busted test runner on
  Lua 5.2, LuaCov HTML coverage, local deploy script and a CI check against committed saves/keys.
- **OpenAI-compatible inference provider** with typed errors, bounded retries, structured-output
  validation (no model-generated Lua, ever), key redaction and a recording mock transport.
- **Host configuration panel and per-seat model setup** (host-only, connection test, validation,
  persistence with no key in the save).
- **Agent decision queue** with request tagging, idempotency, timeouts, pause/resume/cancel and
  isolated per-seat observations (sealing, negative-control leak test).
- **CI + automated semantic releases** (`ci.yml`, `release.yml` with a `repair_tag` path,
  `release.config.cjs`), Conventional Commits gating via PR title check, release ZIP inspection
  for saves/keys/proprietary assets, no Workshop publishing.
- **In-mod version tracking and update notifications** (GitHub source; Steam Workshop source
  implemented but unverified and off unless configured; caching, minimum intervals and
  rate-limit back-off).
- **Documentation site and test reports** (MkDocs Material, strict builds in CI, `pages.yml`
  deploy on `main`, reports published from CI artifacts, labelled as mocked).
- **MeepleMesh Connector** (issue #37): a Go companion app that keeps cloud provider API keys out
  of TTS — loopback-only HTTP server with Host/Origin and CSRF guards, fixed per-provider upstream
  (no open relay, redirects not followed), rebuilt upstream headers, key redaction, OS credential
  store with a 0600 file fallback, request/token caps, browser settings page, autostart toggle
  (off by default), redacted diagnostics — plus the in-TTS **guided "Connect a model" flow** and
  six cross-compiled release assets (Windows/macOS/Linux × x64/arm64) with SHA-256 checksums.

## Branch and merge flow (as executed)

Per the owner's 2026-12-06 decision this iteration finished **git-only**: no further PR pages,
local merges and pushes. The issue closures and their reconciliation comments were posted through
the GitHub API with an owner-supplied token during the session (the session itself had git/SSH
push access only until then).

```
main (d2ca27c)
 └─ iteration/1
     ├─ d951093  docs: add iteration 1 acceptance criteria (#35)   <- governance doc, no issue
     ├─ d1a562c  docs: audit TTS APIs and add in-game probes (#36)         -> #1
     ├─ 4616902  feat: establish Lua SDK layout and build tooling (#38)    -> #2
     ├─ de5f9ba  feat(providers): ... mock transport (#40)                 -> #3
     ├─ dcafa62  feat(ui): host configuration panel (#41)                  -> #4
     ├─ 220e3cc  ci: validation workflow and semantic releases (#39)       -> #32
     ├─ 998706e  feat(agents): decision queue ... (#43)                    -> #5
     ├─ 43e0d4e  docs: documentation site and reports (#42)                -> #34
     ├─ 7e56a7e  feat(updates): version tracking (#44)                     -> #33
     └─ 21d5009  feat(connector): loopback credential proxy ...            -> #37
                 (squash-merge of work/1-37-connector after merging
                  iteration/1 into it; the branch never had a PR — git-only flow)
 └─ main  <- squash-merge of iteration/1, title "feat: ..." (highest bump = minor)
```

The Connector work branch was cut after #41 and was 3 commits behind (#42–#44) when it was
finished; `iteration/1` was merged into it first (repo pattern from `work/1-33`), the only
overlap file `docs/developer/providers.md` auto-merged, and the merged tree was fully re-validated
before the squash (numbers below).

## Issue reconciliation

| Issue | Landed as | Implementation evidence | In-game evidence |
| --- | --- | --- | --- |
| #1 Audit TTS APIs and editor bridge | PR #36 (`d1a562c`) | audit doc + probes P01–P09 in repo; CI green | probes **blocked** (owner's machine) |
| #2 SDK layout and build tooling | PR #38 (`4616902`) | reproducible-build tests, luacheck, busted, LuaCov, deploy script, forbidden-file CI check; CI green | n/a (tooling) |
| #3 Inference provider + mock | PR #40 (`de5f9ba`) | provider/mock unit tests (mocked); CI green | live endpoints **untested** (documented) |
| #4 Host config + per-seat UI | PR #41 (`dcafa62`) | config/validation/persistence tests incl. "never saves key-like fields" (mocked); CI green | panel visibility **blocked** |
| #5 Agent queue, timeouts, isolation | PR #43 (`998706e`) | queue/timeout/isolation/observation specs incl. negative-control leak test (mocked); CI green | play-through **blocked** |
| #32 CI + semantic releases | PR #39 (`220e3cc`) | workflows + config in repo; release flow exercised locally (see below); CI green | n/a |
| #33 Version tracking + updates | PR #44 (`7e56a7e`) | checker specs: caching, intervals, rate-limit back-off (mocked); CI green | update toast **blocked** |
| #34 Docs site + reports | PR #42 (`43e0d4e`) | strict MkDocs build in CI; pages workflow; reports from artifacts | Pages deploy: first runs on the `main` merge |
| #37 MeepleMesh Connector | squash `21d5009` | Go tests (32 test functions, **86.3%** statement coverage, mock upstreams), TTS client + connect-flow specs, packaging tests, 6-target cross-compile + `verify-release-zip.py` pass; CI green | setup flow **blocked** |

All nine issues are closed by the owner's iteration-1 completion decision (2026-12-06) with the
in-game limitation below accepted. Reopen any of them if an in-game check on the owner's TTS
machine fails.

## Test evidence (actual runs)

### GitHub CI (x64 runners, no TTS)

- Green on every `iteration/1` commit from `d951093` through `7e56a7e`, and on the Connector
  squash `21d5009` (run 47684730869) — verified via the Actions API before this page was written.
- `ci.yml` runs lint, forbidden-file check, Lua + Python + Go tests, coverage, bundle build and
  the strict docs build; artifacts upload test reports and the bundle.
- CI on `main` and the first semantic-release run happen on the merge to `main`; the outcome is
  recorded in the issue-closure comments (this page predates that merge).

### Local runs on the agent machine (aarch64 Linux, 2026-12-06)

Toolchains: Lua 5.2 + busted 2.2.0 + luacheck 1.1.2 + luacov 0.17 (distro packages), Go 1.27.4
(direct download), Python 3.11, MkDocs 1.6.1 + Material 9.8.2 (venv). No TTS, no Node on the
machine — the semantic-release step itself runs only in CI.

On the merged tree (Connector + #42–#44 together, the first time they coexisted):

- **Lua:** 340 busted specs, 0 failures, 0 errors (`build/reports/tests/lua-junit.xml`),
  including 32 connector/connect-flow specs.
- **Python tooling:** 76 tests, 0 failures (`build/reports/tests/tools-junit.xml`).
- **Go (Connector):** `gofmt`/`go vet` clean for host + `GOOS=windows` + `GOOS=darwin`;
  `go test -count=1 -cover ./...` — 32 test functions against mock upstreams,
  **86.3% statement coverage** of `internal/connector`.
- **Lint:** luacheck clean across the tree (TTS globals configured).
- **Build:** reproducible bundle build (`make build`), then the full release flow locally:
  `scripts/build-release.sh 0.0.0-ci` + `connector/scripts/release.sh 0.0.0-ci` produced the mod
  ZIP, INSTALL notes, SHA256SUMS and exactly the six Connector assets;
  `.github/scripts/verify-release-zip.py` passed (no saves/keys/proprietary content, checksums
  match).
- **Docs:** `mkdocs build --strict` passes (including the Connector pages and this page).
- Pre-merge baseline on `work/1-37-connector` alone: 246 Lua + 73 tooling tests, Go 86.3% —
  `make check` exit 0.

**All of the above are mocked/CI runs.** Nothing on this page was executed inside Tabletop
Simulator; the in-game rows in the reconciliation table are **blocked**.

## Known limitations and blocked checks

1. **In-game TTS verification: blocked, owner-accepted.** The agent machine has no Tabletop
   Simulator. Every in-game acceptance criterion (panel visibility in multiplayer, connection
   test, one AI decision in play, save/load behavior, update notifications, the Connector setup
   flow end to end) is unverified. The owner directed the iteration merge on 2026-12-06 and
   accepted this limitation; the checklist below is the follow-up. Issue #37's criteria state the
   in-game check keeps it open without owner recording — the owner's decision overrides that for
   iteration 1 and is recorded here.
2. **Plain HTTP to `127.0.0.1` from TTS (audit D9, probe P04) is unverified.** The TTS Connector
   client detects "blocked" from error text heuristically until P04 records the real error
   strings; loopback HTTPS fallback was the documented contingency.
3. **Probe P09 (open URL in the system browser) is unverified in game.** The connect flow offers
   the "Open download page" button accordingly; if P09 fails in TTS the button is documented as
   best-effort.
4. **Live provider endpoints: untested.** The providers table labels every real endpoint
   **untested**; all provider behavior is proven against the mock transport only.
5. **State revision is a minimal stub** until issue #6 (iteration 2), as the #5 criteria allow;
   the limitation is documented in the agent code.
6. **Steam Workshop update source is unverified** (no keyless metadata confirmation from a
   primary source yet): the checker only *reports*, and Workshop checks stay off unless an item
   id and fetcher are configured. GitHub-based update checks are the supported path.
7. **Connector binaries are unsigned.** Windows SmartScreen and macOS Gatekeeper warnings are
   documented step by step in the user guide; code signing/notarization options are written up
   for an owner decision (no certificates committed).
8. **Published test reports are mocked-only** by construction (`docs/reports/index.md` says so);
   in-game results will appear only on future checkpoint pages written from actual runs.

## Owner testing instructions (follow-up on the TTS machine)

Work from a local development save; never publish Workshop content without explicit approval.

1. **Install:** download the newest release from the repo's Releases page, follow
   `docs/user-guide/install.md`, and deploy the bundle into a local save
   (`scripts/deploy-local.sh`, localhost-only, never touches the subscribed original).
2. **Connector setup:** download the Connector for the platform from the same release (six
   assets + `SHA256SUMS.txt`), run it, and complete the guided flow in the host panel:
   *Connect a model → Cloud provider*. Verify: the settings page opens in the browser, a key can
   be added, the panel detects the Connector, configured providers appear (no key values),
   "Test connection" succeeds, and a returning run skips to "Connected".
3. **Play one AI decision** with a cloud model through the Connector; watch the Connector's
   redacted log and the in-mod log for key leakage.
4. **Host-only visibility:** join as a second player (or ask a friend); confirm the panel and its
   values are hidden for non-host clients.
5. **Persistence:** save and reload; confirm settings persist and the save contains no API key.
6. **Update notification:** with an older version installed, confirm the update check reports the
   newer release (GitHub source) and respects the minimum interval.
7. **Probes:** run `tools/probes/` P04 (plain HTTP to localhost) and P09 (open URL in browser) in
   the local save and record the results in `docs/developer/tts-api-audit.md`.
8. Record the outcomes; **reopen** the corresponding issue (with a comment) if any check fails.

## Related

- [Iteration 1 acceptance criteria](iteration-1-acceptance-criteria.md)
- [Connector guide and threat model](../developer/connector.md)
- [TTS API audit](../developer/tts-api-audit.md)
- [Releasing](../developer/releasing.md) / [CI and Pages](../developer/ci-and-pages.md)
- [Test & coverage reports](../reports/index.md)