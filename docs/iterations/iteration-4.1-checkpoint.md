# Iteration 4.1 checkpoint — Root playtest fixes

Status: **integrated on `iteration/4.1`; iteration PR into `main` open**.
Prepared: 2026-12-08 by the agent session (cloud container, no Tabletop Simulator).

These bugs were found by the owner in the first **real** in-game test of v1.5.0 with Root
(draft tickets: [iteration 4.1 tickets](../testing/iteration-4.1-tickets.md), filed as #85–#93).
Every fix below is tested with **mocked** TTS only. Each needs the owner's in-game re-check before
its issue closes.

## Fixes

| Issue | Fix | PR | Owner re-check in TTS |
| --- | --- | --- | --- |
| #85 MeepleMesh button unclickable | Button moved to top centre, below the menu bar (`UpperCenter`, `0 -110`) | #95 | The button opens the panel in the Root save |
| #86 Up to four permission prompts | The first port is tried twice at 30 s before any other port; a new probe abandons the old one | #96 | Only one prompt (127.0.0.1:47326) appears; Allow within 60 s finds the Connector |
| #87 "Not running" while the prompt is open | New "Waiting for Tabletop Simulator: click Allow…" state; "not running" only after a refusal | #96 | The message shows while the prompt is open; a stopped Connector gives "not running" |
| #88 Hidden window keeps its height | Hide shrinks the window to its title bar; Show restores it | #95 | The Permissions panel is uncovered when hidden |
| #89 AI can't press as its colour | Presses are handed to a person by default (chat names button, object and seat; `!done [Seat]` confirms); the per-button **AI presses** switch allows a direct press; never uses `getVar` | #97, #98 | Hand-off, `!done`, and the AI acting on the confirmed choice; no `getVar` error |
| #90 Blank buttons indistinguishable | Buttons listed as `#n (no label; tooltip …; function …)`; named by number, label, tooltip or function | #97 | Faction selectors are listed distinctly |
| #91 Settings lost after Save & Play | Host chat says after each load whether settings were restored or why they are defaults (Save & Play reloads without `onSave`, audit SP-6) | #94 | Normal save/load says "restored"; record what Save & Play shows |
| #92 Deploy can't script a fresh block | `make deploy-controller`; it stops and explains the one-line placeholder step when the block has no script | #95 | The placeholder step, then deploy, works on a fresh block |
| #93 AI reads chat and can talk | Feature: moved to iteration 5 with #18 | — | — |

Ticket 1's original fix (`work/4.1-toggle-position`, 61a350e) was never pushed to GitHub. It was
redone in #95 with the same position.

## Test evidence (actual runs)

Final `iteration/4.1` tree (`5ce077d`), local, 2026-12-08:

- `make check` exit 0:
    - forbidden-files scan OK (271 files); luacheck 0 warnings / 0 errors in 135 files;
    - **busted 902 tests, 0 failures, 0 errors** (875 at v1.5.0);
    - Python tooling 102 tests OK (1 skipped); packaging 19 OK;
    - Connector Go tests ok (89.1%);
    - tic-tac-toe harness unchanged and deterministic;
    - generic harness: 30 AI moves, 2 objections reverted, **leaks: 0**, deterministic;
    - bundle OK.
- `mkdocs build --strict` exit 0.
- Every PR (#94–#98) was green in CI before its squash merge. Before each merge, the latest
  `iteration/4.1` was merged into the PR branch and `make check` was re-run on the result.
- Mutation checks: each PR's new guards were broken one at a time and caught (listed in the PRs).

## Known limitations

- Nothing here is verified in TTS. Assumptions labelled UNVERIFIED in code and docs include:
    - whether a hung request calls back while the network prompt is open;
    - whether runtime `height` changes resize a panel;
    - whether the `getButtons` `tooltip` field exists;
    - whether `onChat` runs in an object script;
    - whether Save & Play keeps rewind state.
- A host who waits more than about 60 s on the first prompt, or a Connector on a non-default port, can
  still produce more prompts.
- Only one open question or press hand-off is tracked per seat. MeepleMesh cannot see whether a
  handed-off press happened; it relies on `!done`, the host's answer, or Skip.
- MeepleMesh cannot save the game itself: after setup, save it (Games > Save & Load > Save).
