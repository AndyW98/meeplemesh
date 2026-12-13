# Iteration 5 checkpoint — Advanced agents

Status: **integrated on `iteration/5`; iteration PR into `main` open, not merged**: it waits
for the owner's in-game checks and review.
Prepared: 2026-12-13 by the agent session (cloud container, no Tabletop Simulator).

Iteration 5 had three parts:

- fixes for the owner's desktop test of v1.6.0
  ([desktop bug report](../testing/desktop-bug-report.md), filed as #103–#108);
- the generic table-talk, memory and takeover features (#93, #18, #19, #20);
- the credential-audit follow-ups (#71–#75).

Everything below is tested with **mocked** TTS, mock HTTP upstreams and, for the Connector, one
local run of the real binary on Linux. **Nothing was run in Tabletop Simulator.**

## Work integrated

| Issue | Change | PR | Verified here | Still needs |
| --- | --- | --- | --- | --- |
| #106 Harness schedules objection and reload in one round | `check_schedule` refuses overlapping schedules with a clear error (exit 2); both checks kept | #110 | regression spec; repro command now exits 2 with the reason | — |
| #107 Harness leaves a seat holding the turn | Diagnosed as a **harness** limitation, not a product deadlock. The harness now recovers every blocked seat: Retry must send a request, Next seat must move the turn | #110 | regression spec; seeds 1–5 × mistakes 0/15/40/70: 20/20 pass | — |
| #108 TTS mock leaks file handles | The stub closes its `io.tmpfile()` handle at once | #110 | spec with many objects in one process | — |
| #103 Failed test still shows "ready" | Status separates "seats ready" from "connection verified"; a failure says it, and a timeout points to the shield icon with host and port | #111 | host panel, global UI, wiring and generic-mode specs | owner: failed and timed-out test in TTS |
| #104 O pawn tips over | Home slots 2.0 apart (was 1.5); pieces that tip more than 20° are set upright again after 2 s (two tries; held pieces skipped) | #112 | board and TTS-board specs, harness world | owner: spawn and New game on a live table |
| #105 Successive Connector prompts | A first port that only timed out ends the search, so no prompts for other ports; timer polls are quick. The Connector names why each port failed (in use, access denied or a Windows reserved range). After 10 s an AI seat shows "AI thinking (Red) for N s … allow 127.0.0.1:47326" | #113 | Lua specs, Go `TestBindReasonAndHelp` | owner: Root controller path in TTS, one prompt only, the wait message |
| #93 AI reads table chat and can talk | Bounded, redacted table talk in the observation; `@Seat` messages; `say` action | #114 | 9 end-to-end specs, talk spec, harness talk rounds | owner review; TTS chat path (`onChat` in an object script is UNVERIFIED) |
| #18 Public/private diplomacy | Private AI-to-AI and AI-to-person messages; replies to replies queue nothing | #114 | privacy specs (prompts, chat, save); harness fails on any leak | owner review (the issue asks for it) |
| #19 Bounded memory and interruptions | Per-seat notes (12, 4 kept, compaction, recall); off-turn reply decisions limited to say, note or pass; versioned save (sandbox v3) | #114 | memory spec; notes across save/load and a model change; prompt-injection spec | owner review |
| #20 Pause, takeover, spectator, override | Takeover and hand-back announced, with a catch-up note; people's moves recorded as public facts (hidden objects by label only); spectators ignored | #114 | takeover and spectator specs | owner review; `onObjectDrop` in an object script is UNVERIFIED |
| #71 (SA-3) Settings changes from any local program | Six-digit settings code shown only in the Connector window; settings changes need the unlocked-browser cookie | #115 | Go tests; real binary on Linux with curl (locked → unlocked → saved) | owner: a real browser on Windows and macOS (connector.md C-12) |
| #72 (SA-5) Leftover `keys.json` | All-or-nothing migration into the OS store; the file is wiped and deleted | #115 | Go tests with a mocked store; mutation check | real OS stores (C-11), labelled UNVERIFIED |
| #73 (SA-7) Redirect with `Authorization` | Probe written: `/redirect/<code>/<same\|other>` and P04 redirect requests | #115 | probe-server tests | **the owner runs P04 in TTS**; record WR-20 |
| #74 (SA-10) Short keys | Keys under 20 characters and example keys refused | #115 | Go tests | — |
| #75 (SA-9) Secret scans | History and release-archive scans in CI and in the release job | #115 | Python tests; real release build scanned with no false positives | — |

Not in the milestone, but titled [I5]:

- **#101 One-click local AI** is not started. It needs licensing decisions for model downloads and
  real hardware benchmarks, so the owner must decide first.
- **#102 Strategic planning** is not started. It builds on #19's memory substrate, which now exists.

## Test evidence (actual runs)

Local, on the `iteration/5` tree after #115 (`e3cbf46`) plus this checkpoint:

- `make check` exit 0:
    - forbidden-files scan OK;
    - luacheck 0 warnings / 0 errors;
    - busted 943 tests, 0 failures (902 at v1.6.0);
    - Python tooling 110 tests OK (1 skipped);
    - Connector `go vet` and `go test` OK;
    - tic-tac-toe harness deterministic;
    - generic harness with one talk round: **leaks: 0**, deterministic;
    - bundle OK.
- `mkdocs build --strict` exit 0.
- `scripts/scan_secrets.py history`: clean.
- The release build (`build-release.sh 0.0.0-ci` plus the Connector cross-compile for six targets)
  passes `verify-release-zip.py` and `scan_secrets.py archives dist`.
- Every PR (#109–#115) was green in CI (lint/tests/coverage/bundle, strict docs, PR title, release
  config) before its squash merge.
- Mutation checks for #105, #106, #107, #108 and #72 are listed in their PRs.

## Known limitations

- **Nothing is verified in TTS.** UNVERIFIED assumptions include:
    - `onChat` and `onObjectDrop` in an object script (P10, P12);
    - whether TTS fires `onObjectDrop` for scripted moves (EVT-15);
    - `printToColor` delivery of private messages;
    - whether a pending network prompt holds requests;
    - the pawn settle timing on real physics.
- Messages from people to the AI are ordinary TTS chat, so everyone sees them. Only the AI's own
  private messages are private.
- A hidden name in an AI note becomes `[hidden]` in saves.
- Memory is plain notes with word-overlap recall; there is no long-term plan (#102).
- The settings code adds one setup step. A future Connector build without a console window must
  show the code somewhere only the user sees.
- `keys.json` deletion overwrites before deleting, but SSDs and copy-on-write file systems may keep
  old blocks.
- SA-7 stays open until P04's redirect lines are run. In-TTS key entry stays off.
- The merged work branch `work/5-93-18-19-20-talk-memory-takeover` still exists on GitHub. One of
  its commits held a dummy key-shaped test string (not a real key), which the new history scan
  reports if that branch is scanned. The cloud session could not delete remote branches, so the
  owner may delete it. `main` and `iteration/5` are clean.

## Owner testing instructions

Use a local development save. Never record keys.

1. **Connector (#71, #72, #105):** start the release Connector.
    - The window shows `Settings code: NNN NNN`.
    - On the settings page, **Save** first says "Settings are locked". After **Unlock** with the
      code, saving works.
    - **Copy diagnostics** does not contain the code.
    - If you ever used `--key-store=file`: start normally and check the "Moved … key(s)" notice and
      that `keys.json` is gone (C-11).
2. **Prompts (#105, #103):** in the Root save with the controller and the Connector not yet allowed,
    - only one prompt appears (127.0.0.1:47326);
    - before Allow, the Generic game window says "AI thinking (Red) for N s … allow …";
    - **Test connection** with the Connector stopped shows a failure, not "ready".
3. **Tic-tac-toe (#104):** load the save and press New game a few times. The pawns stand upright in
   their slots.
4. **Talk, memory and takeover (#93, #18, #19, #20)**, in generic mode with two AI seats:
    - type `@Red hello` off Red's turn: Red answers once (or stays silent) and moves nothing;
    - watch for "Red says: …" and for private messages, which reach only their recipient;
    - save and load: the notes are kept;
    - change Red to Human and back: chat announces both, and Red's next prompt includes what
      happened;
    - move a piece as a seated player: the AI's next view mentions it.
5. **Redirect probe (#73):** run P04 with `probe_server.py` and record each `redirect <code>
   same|other` line in `tts-api-audit.md` WR-20.
6. If all of this passes, approve and merge the iteration PR. semantic-release then publishes the
   GitHub release; nothing goes to the Workshop.

## Issue reconciliation

- **Can close after the iteration merge** (acceptance verified here): #106, #107, #108, #74, #75,
  #71 and #72 (#72's real-OS behaviour is labelled unverified, as its criteria allow).
- **Close after the owner's in-game check:** #103, #104 and #105.
- **Close after owner review:** #93, #18, #19 and #20.
- **Stays open until P04 is run:** #73.
- **Not started:** #101 and #102.
