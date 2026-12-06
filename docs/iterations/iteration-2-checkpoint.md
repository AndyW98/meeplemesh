# Iteration 2 checkpoint — state, board, persistence, rules

Status: **integrated on `iteration/2`, merged to `main` 2026-12-06** (owner-directed).
Prepared: 2026-12-06 by the agent session (cloud container, x86-64 Linux, no Tabletop Simulator).

This page is written from **actual runs** (CI and local test executions on the dates shown). Every
claim carries a label: **verified** (run in CI or locally with evidence), **mocked** (ran against
stubs), **documented only** (primary source, not run), **blocked** (needs the owner's TTS
machine, not run).

## What iteration 2 delivered

- **Canonical state** (#6, `sdk/state`): game-independent entities with bounded plain data;
  `transact()` as the single authoritative mutation (all-or-nothing, full rollback); stale
  `expected_revision` and replayed idempotency keys rejected without mutation; reads return
  copies; the real revision counter (replacing the iteration 1 stub, same API); a seeded,
  serializable MINSTD RNG; a bounded, redacted metadata event log; snapshot serialize/restore
  primitives that never store runtime options (secrets, clock, limits).
- **Board mapping and reconciliation** (#7, `sdk/board`): strict one-to-one GUID ↔ entity
  registry with `rebind()`; a time-window guard that ignores events for objects the board moves
  itself; human object events treated as *proposals* — checked, interpreted and validated by the
  game adapter, then committed through one state transaction or reverted. TTS API audit
  section 11 (objects, GUIDs, object events; 31 rows labelled documented only or unverified) and
  in-game probe P10.
- **Secret-safe persistence** (#8, `sdk/state/persist.lua`, `mod/global.lua`): one versioned
  save envelope; legacy saves still load; a save from a newer MeepleMesh is never overwritten; a
  corrupt save starts with defaults and warns; a secret scan drops any section containing a key
  (the host is warned with the section name, never the value); a byte budget with droppable
  sections; a failed save keeps the previous save text. Also fixed over-eager `sk-` redaction.
- **Rulebook ingestion and manual adjudication** (#9): a host queue of disputed moves with a host
  panel section; Connector rulebook upload, sectioning and bounded keyword search served over
  loopback; an optional, bounded, untrusted `rules` block in agent prompts; the TTS rulebook
  client `sdk/connector/rules.lua` with a memory-only cache. Rulebook text, file names and
  queries are never logged or saved.
- **Third-party licence notices** (#45): every Connector release archive ships
  `THIRD_PARTY_NOTICES.txt` generated from the binary's embedded module list, with a licence
  allow-list that fails the build on unknown or missing licences; Windows assets are now `.zip`;
  the release inspector checks each archive for the notices. **v1.0.0 Connector binaries shipped
  without these notices**; v1.1.0 is the first release that includes them.

## Branch and merge flow (as executed)

```
main (1a4caad, v1.0.0)
 └─ iteration/2
     ├─ 2dc4135  feat(state): canonical state, revisions, event log, snapshots  -> #6
     ├─ 3d6aa38  feat(board): map board objects and reconcile human actions     -> #7
     ├─ 051d3da  feat(persistence): versioned, secret-safe save file            -> #8
     ├─ 6206a8c  fix(release): third-party licence notices (#46)                -> #45
     ├─ 2aed8c9  feat: adjudicate disputed moves and serve rulebook excerpts (#47) -> #9
     └─ (squash) docs: iteration 2 checkpoint (this page)
 └─ main  <- squash-merge of iteration/2, title "feat: ..." (highest bump = minor -> v1.1.0)
```

#6–#8 were integrated on the owner's other machine without PR pages. #9 was finished in this
session: the docs half came from its own work branch, step 4b (the TTS rulebook client) was
rebuilt here because the original files were never pushed, and `iteration/2` (with #45) was
merged into the #9 branch and fully re-validated before the squash.

## Issue reconciliation

| Issue | Landed as | Implementation evidence | In-game evidence |
| --- | --- | --- | --- |
| #6 Canonical state, revision, event log | `2dc4135` | state/revision/RNG/event-log specs incl. privacy negative controls and restore-option regressions (mocked); new modules 97.8–100% covered | n/a (no TTS glue yet) |
| #7 Board mapping and reconciliation | `3d6aa38` | 37 board specs; deliberate-bug checks for seven guards (mocked); 99–100% covered | probe P10 **blocked** |
| #8 Save/restore, secret-safe persistence | `051d3da` | persist, Global save/load integration and redaction-boundary specs (mocked); 100% line coverage of the touched modules | save/load in TTS **blocked** |
| #9 Rulebook ingestion, manual adjudication | PR #47 (`2aed8c9`) | adjudication, prompt-excerpt and 25 rules-client specs (mocked); Go rulebook tests (parsing, search ranking and byte/hit limits, save/load/delete); mutation checks listed in PR #47 | panel, C-10, T-10 **blocked** |
| #45 Licence notices | PR #46 (`6206a8c`) | notices generator tests; real 6-target release build passed the inspector; tampered archive without notices rejected | n/a (release tooling) |

## Test evidence (actual runs)

### GitHub CI (x64 runners, no TTS)

- PR #46 and PR #47 green on all four jobs (lint/tests/coverage/bundle, strict docs, PR title,
  release bump rules) before their merges — checked through the Actions API.
- CI on `main` and the semantic-release run happen on the merge to `main`; the outcome is
  recorded in the issue-closure comments (this page predates that merge).

### Local runs

Lua test count across the iteration (busted, 0 failures at every step):
340 (v1.0.0) → 382 (#6) → 419 (#7) → 444 (#8) → 493 (#9 adjudication and prompt excerpts)
→ 518 (#9 rulebook client).

On the #9 branch after merging `iteration/2` (the first tree with all five issues together):

- `make check` exit 0: luacheck 0 warnings / 0 errors in 70 files; **busted 518 tests,
  0 failures, 0 errors**; Python tooling 76 tests OK (1 skipped); Connector script tests 19 OK;
  Connector Go tests OK.
- `mkdocs build --strict` OK.
- #45: `scripts/build-release.sh` + `connector/scripts/release.sh` produced the six Connector
  archives, and `.github/scripts/verify-release-zip.py` accepted them (exit 0); the same
  inspector rejected a tar.gz with the notices removed (exit 1).
- On the `iteration/2` tip (`2aed8c9`) with this page added: `make check` exit 0 (busted 518 ok,
  0 not ok; luacheck 0/0 in 70 files; tooling 76 OK, 1 skipped; Connector scripts 19 OK),
  `make coverage` exit 0 (HTML report built), `mkdocs build --strict` exit 0.
- Mutation checks (a deliberate bug in a throwaway worktree, confirmed that a test fails) for
  every important guard in #6–#9 and the #45 allow-list; details are in the commit messages and
  PR #47.

**All of the above are mocked/CI runs.** Nothing on this page was executed inside Tabletop
Simulator.

## Known limitations and blocked checks

1. **In-game TTS verification: blocked.** No TTS on the agent machine; every in-game item below
   is unverified.
2. **No game adapter is wired yet.** `adjudicator` is nil in `mod/global.lua`, so the
   disputed-moves panel section is **hidden**, the board reconciler has no TTS event glue, and
   state/registry/queue snapshots are not saved. Iteration 3 (#10) wires the first adapter.
3. **Object-event behaviour is documented only** (audit section 11): whether events fire for
   scripted moves and whether GUIDs stay stable across load/copy is unverified until P10 runs.
4. **RNG draws are not journalled:** a rolled-back transaction cannot undo them. The agent
   queue still bumps the revision directly, so adapters must not double bump
   (`sdk/state/README.md`).
5. **The `script_state` size limit is undocumented**; the 60000-byte budget is a conservative
   guess (audit SP-5/D3).
6. **Rulebook lookups depend on plain HTTP to 127.0.0.1 from TTS** (probe P04, still unverified
   from iteration 1).
7. Iteration 1 limitations that still apply: live provider endpoints untested, Steam Workshop
   update source unverified, Connector binaries unsigned.

## Owner testing instructions (follow-up on the TTS machine)

Work from a local development save; never publish Workshop content without explicit approval.

1. **Install v1.1.0** from the Releases page (mod bundle + Connector for your platform); check
   that the Connector archive contains `THIRD_PARTY_NOTICES.txt`.
2. **Probe P04** (`tools/probes/p04_webrequest_basics.lua`): plain HTTP to localhost. Record the
   result in `docs/developer/tts-api-audit.md`; rulebook lookup and the Connector depend on it.
3. **Probe P10** (`tools/probes/p10_object_events.lua`): object events for human vs scripted
   moves and GUID stability across save/load and copy (EVT-15, EVT-16, EVT-18, OBJ-5, OBJ-6,
   OBJ-11, OBJ-13). Record the results in audit section 11.
4. **Persistence:** configure the host panel, save, reload; confirm settings persist and the
   save contains no key (`tools/probes/scan_save.py`). Paste a key-shaped value into a setting
   and confirm the host gets one warning naming the section and the key is not saved.
5. **Rulebook upload (C-10)** from `docs/developer/connector.md`: upload a `.md` rulebook on the
   Connector page, reload, remove it.
6. **Rulebook lookup (T-10)** and the **disputed-moves panel** need a wired adapter, so they move
   to iteration 3 (#10/#11) testing.
7. Record outcomes; **reopen** the matching issue with a comment if any check fails.

## Related

- [Iteration 1 checkpoint](iteration-1-checkpoint.md)
- [Agent queue and rulebook excerpts](../developer/agents.md)
- [Connector guide](../developer/connector.md) / [Add a rulebook](../user-guide/add-a-rulebook.md)
- [TTS API audit](../developer/tts-api-audit.md)
- [Releasing](../developer/releasing.md)
