# Iteration 4 checkpoint — generic foundation (Root compatibility test)

Status: **integrated on `iteration/4`; iteration PR into `main` open** (owner-directed: "continue
iteration 4 to completeness, then merge to main").
Prepared: 2026-12-07 by the agent session (cloud container, x86-64 Linux, no Tabletop Simulator).

Labels used on this page: **verified** (run in CI or locally, with evidence), **mocked** (ran
against stubs), **documented only** (primary source, not run), **not yet run** (needs the owner's
TTS machine or a real model).

!!! warning "Nothing in this iteration has run in Tabletop Simulator"
    Every result below comes from mocked TTS APIs, a synthetic fake table and scripted models. The
    TTS object, UI and chat calls the generic mode relies on are labelled **UNVERIFIED** in code and
    docs, and are checked by probes P11 and P12 on the owner's desktop. Issues that need TTS stay
    open.

## What iteration 4 delivered

The product moved from "one adapter per game" to a **game-agnostic AI seat at an existing TTS
table** ([Product intent](../PRODUCT_INTENT.md), #64).

- **Architecture and docs (#64, #62):** `docs/PRODUCT_INTENT.md`; rewritten README, roadmap and
  architecture; AGENTS.md invariants; PR and issue templates with a product-intent check;
  developer docs for optional adapter contracts and the generic sandbox (PR #68, PR #78).
- **Optional contracts:** the queue needs only `observe` and `apply`; `legalActions`, `validate`,
  `interpret` and `victory` are optional. Tic-tac-toe is kept as an optional reference adapter and
  regression test (PR #76).
- **Generic table reader (#14) and seat views (#15):** `sdk/sandbox/` reads every object, hand
  and zone; stable, name-free handles across save/load; text descriptors from runtime metadata;
  per-seat views (other hands: count only; hidden zones: left out; face-down: opaque; container
  contents: counts) with bounded size (PR #76).
- **Generic actions (#16):** move, flip, rotate, draw, play, take/put, press a host-allowed button,
  pass/end turn and **ask**; structural checks only; physical execution with a revert snapshot;
  plain-words announcements from public facts; objections into Disputed moves; SA-11 filter on
  model text (PR #80).
- **Controller object (#66):** MeepleMesh runs from an object script beside a mod's own Global
  script. The host panel is merged into the mod's Global UI without removing its elements (or
  shown on the object); `controller.lua` ships in the release (PR #79).
- **Generic mode wired end to end:** whose turn, Start/Pause, questions and answers, recent moves
  with Object/Revert, allowed buttons, `!object` / `!answer` chat commands, rulebook excerpts in
  Connector mode, saves (PR #82).
- **Security audit (#65):** data flow, threat model, findings SA-1..SA-13. The one high finding
  (SA-1) is fixed; follow-ups #71..#75 (PR #70).
- **PDF rulebooks (#67):** bounded PDF text extraction in the Connector (PR #81).
- **Probes and plans:** P11 object census (#13, PR #69), P12 controller checks C1..C11 (#66,
  PR #77, extended in PR #79), Root baseline test plan R1..R6 (#17, PR #77).

## Branch and merge flow (as executed)

```
main (8ce46a0, v1.4.0)
 └─ iteration/4
     ├─ 2f66d5b docs: codify the game-agnostic sandbox architecture (#68)            -> #64, #62
     ├─ 8c2091e test(probes): add the P11 object metadata census probe (#69)          -> #13
     ├─ 7ab2a11 fix(security): bind Connector custom keys ... (#70)                   -> #65
     ├─ a21a782 feat(sandbox): generic table reader, handles and per-seat views (#76) -> #14, #15
     ├─ 0894529 docs(testing): Root baseline plan and P12 controller probe (#77)      -> #17, #66
     ├─ 9d06b6e docs(developer): optional adapter contracts, generic sandbox (#78)    -> #62
     ├─ c4e2a09 feat(host): controller object beside an existing mod (#79)            -> #66
     ├─ 77728d4 feat(sandbox): generic AI actions as physical moves (#80)             -> #16
     ├─ d61dea4 feat(host): wire generic mode end to end (#82)                        -> #16, #15, #66
     ├─ 1075d77 feat(connector): PDF rulebooks (#81)                                  -> #67
     └─ (this page)
 └─ main <- squash-merge of iteration/4, title "feat: ..." (highest bump = minor)
```

**Integration incident:** #79 and #80 each passed CI on their own branches, but together they
broke two specs on `iteration/4` (#79's specs asserted the `apply` stub and sandbox save version 1
that #80 replaced). CI on `iteration/4` at `77728d4` was red until PR #82 rewrote the specs for the
real behaviour. From then on the full suite was re-run on the merged tree before each merge.

## Issue reconciliation

| Issue | Landed as | Implementation evidence (mocked) | In-game evidence | State |
| --- | --- | --- | --- | --- |
| #64 Codify architecture | PR #68 | docs, templates, AGENTS.md | n/a | close after merge |
| #62 Align docs | PR #68, #78 | strict docs build | n/a | close after merge |
| #65 Key security audit | PR #70 (+ SA-13 in #81) | leak specs with dummy keys, Go tests, mutation checks | Windows/macOS storage, TTS host checks **not yet run** | **open** (manual checks) |
| #13 Root mod census | PR #69 (probe) | receiver tests | P11 **not yet run** | **open** |
| #14 Descriptors and handles | PR #76 | sandbox specs, 15 mutations | P11 **not yet run** | **open** (TTS check) |
| #15 Seat observations | PR #76, #82 (rulebook hook) | privacy specs; harness leak count 0 | **not yet run** | **open** (TTS check) |
| #16 Generic actions | PR #80, #82 | action/execute/announce specs; generic harness | **not yet run** | **open** (TTS check) |
| #66 Controller object | PR #79, #82 | UI-merge specs, controller specs | P12 **not yet run** | **open** (P12 + in-game) |
| #17 Root baseline playtest | PR #77 (plan), #82 (headless harness) | generic harness on a synthetic table | R1..R6 **not yet run** | **open** |
| #67 PDF rulebooks | PR #81 | Go tests with self-made PDFs | no real rulebook tried | **open** for owner review (criteria met in mocked tests) |
| #56, #57, #58 Panel fixes | v1.3.0 | shipped earlier | **not yet run** | **open** |
| #61 Mapping file | not started (P2, after the baseline) | — | — | **open**, carried forward |
| #63 Epic | — | — | — | **open** until #17 |

No issue is closed by this checkpoint without its acceptance criteria verified. The
`iteration/4` → `main` PR uses `Refs`, not closing keywords.

## Test evidence (actual runs)

### Local run on the final `iteration/4` tree (`1075d77`, 2026-12-07)

- `make check` exit 0:
    - forbidden-files scan OK (268 tracked files); luacheck 0 warnings / 0 errors in 134 files;
    - **busted 872 tests, 0 failures, 0 errors** (mocked TTS; 685 at the start of the iteration);
    - Python tooling 94 tests OK (1 skipped); packaging tests 19 OK;
    - Connector Go tests ok (89.1% statement coverage, mock upstreams);
    - tic-tac-toe harness: 10 games, X 6 / O 2 / draws 2, 102 model requests, 21 scripted mistakes,
      10 save/load cycles, deterministic (identical to v1.4.0);
    - **generic harness** (controller on a synthetic fake table, scripted model): 6 rounds, 30 AI
      moves, 2 objections reverted, 41 model requests, 8 scripted mistakes, 1 save/load cycle,
      **leaks: 0**, deterministic;
    - bundle and release build OK.
- `mkdocs build --strict` exit 0.

### GitHub CI

Every iteration PR (#68, #69, #70, #76–#82) was green on all jobs (lint/tests/coverage/bundle,
strict docs, PR title, release bump rules) before its squash merge, checked through the Actions
API. CI on the `iteration/4` push of `77728d4` failed (integration incident above) and was fixed by
#82.

### Mutation checks

Each PR's agent broke the new guards one at a time in a throwaway worktree, and each break made a
test fail (listed in the PRs). The reviewer re-ran one per PR: `key_allowed` forced true (#70,
1 failure); another seat's hand visible (#76, 4 failures; on the wired tree the generic harness
reports 196 leaks and fails); private-string collection disabled (#80, 6 failures).

## Known limitations

- **Nothing has run in TTS.** All TTS calls in `sdk/sandbox` (reader, execute), the UI merge, object
  UI, `"<GUID>/fn"` routing and `onChat` in an object script are UNVERIFIED (P11, P12).
- Whether the merged panel is written into the save's Global UI is unknown (P12). The controller
  removes and re-adds its own wrapper on load.
- AI moves, disputes and the event log in generic mode are memory-only: after a load, earlier AI
  moves cannot be objected to. Spectators cannot object.
- Revert is best effort: button presses cannot be undone; drawn cards go back on top of the deck.
- Whose turn it is comes from the host (no game rules); the AI acts up to 8 actions per turn before
  the host must press Continue.
- PDF extraction: no OCR; multi-column layouts may come out jumbled; page decompression memory is
  not bounded (SA-13).
- Connector settings can still be changed by any local program (SA-3, #71).

## Owner testing instructions

1. Install the release ZIP's `controller.lua` into a **local copy** of the Root Workshop mod
   ([Add MeepleMesh to an existing mod](../user-guide/add-to-existing-mod.md)). Never upload.
2. Run probes in this order and record results in `tools/probes/README.md`: M1 (TTS version), P04
   (loopback HTTP), P11 (census, keep the dump private), P12 (controller checks C1..C11).
3. Follow the [Root baseline test plan](../testing/root-baseline.md): R1..R5 with no mapping.
4. Report capability gaps as new issues; record rule mistakes as evaluation findings only.
