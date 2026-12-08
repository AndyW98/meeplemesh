# Iteration 3 in-game test plan (issue #11)

**Status: not yet run.** Every result row on this page says *not yet run*. Only the owner can run
Tabletop Simulator (TTS), so agents prepared this plan and the optional live-model harness but
never fill in a result. Issue #11 stays open until the owner records actual in-game results here
(or in the PR that merges them).

Labels used on this page: **mocked** = ran against stubs (CI, headless harness); **not yet run** =
needs your TTS or a real model; **documented only** = primary source, not run.

Work from a **local development save**, never a subscribed Workshop mod, and never publish
anything to the Workshop. Do not type a real API key into TTS, chat, notes or any probe field.

## What this plan covers

1. Install the build in a local save and check the panel, the update notice and the first
   tic-tac-toe table.
2. Human vs AI and AI vs AI games, **once with a local model** (for example Ollama) and **once with
   a cloud model through the MeepleMesh Connector**.
3. Moves that are not allowed, the disputed-moves queue and scripted-move events.
4. Save and load in the middle of a game (also with an AI answer in flight).
5. Multiplayer visibility with a second client, if you have one.
6. A privacy check: no key and no other-seat data in chat, logs, notes or the save.

Mocked background: the same game loop runs headless in CI (`make harness`: real `mod/global.lua`,
adapter, queue and providers; mocked TTS and a scripted model, see
[Building an adapter](../developer/adapters.md)). That shows the code paths work; it says nothing
about how TTS or a real model behaves.

## Prerequisites and probe run order

Run the probes **first**, in this order. They are small scripts you paste into a `MM probe` save;
how to run each one, and where to record the result, is in the
[probe guide](https://github.com/AndyW98/meeplemesh/blob/main/tools/probes/README.md) and the
[TTS API audit](../developer/tts-api-audit.md). None has been run yet.

| Order | Probe | Why it matters here | If it fails |
| --- | --- | --- | --- |
| 1 | **M1**: record TTS version and branch | Every result row needs it | n/a |
| 2 | **P04** (`p04_webrequest_basics.lua`, needs `probe_server.py`): plain HTTP to `127.0.0.1` from TTS (WR-16, WR-19) | Decides whether a **local model** and the **Connector** can work in game at all (decision D9) | Mark runs R1 to R4 *blocked: P04*, record TTS's real error text (Connector check T-9), and still do the privacy, save/load and human-only rows |
| 3 | **P01** (Lua runtime) | Confirms the Lua features the bundle relies on | Stop and report |
| 4 | **P09** (`p09_open_url.lua`): can text in a read-only field be copied? (URL-3) | The Connector setup guide and the update notice rely on copying addresses | Use the download addresses by hand; record it |
| 5 | **P03** (script state, save and reload) | Settings and game state survive save and load; then `scan_save.py` | R5 is *blocked: P03* |
| 6 | **P07** (UI privacy, second client ideally) | Host-only panel and whether typed text reaches the save (UI-2, SEC-1..SEC-4) | Do not type any key in game; R6 and R7 use findings as written |
| 7 | **P10** (`p10_object_events.lua`): object events for scripted and human moves, GUIDs after save/load (EVT-15, EVT-16, OBJ-5, OBJ-6, OBJ-11, OBJ-13, EVT-18) | The board treats your drops as proposals and must ignore its own scripted moves | Rows A-6 and R5 may show false rejections; record them |
| 8 | Optional: **P02**, **P05**, **P06**, **P08**, **M2** to **M7** | Not required for #11; they refine limits (script size, timeouts, editor bridge, host migration) | n/a |

Also from iteration 1 and 2, as one list (details stay in the linked pages):

- Connector real-OS checks **C-1 to C-10** and in-TTS checks **T-1 to T-10**:
  [Connector guide](../developer/connector.md). T-6 (one real AI decision) and T-10 (rulebook
  lookup) become real in this plan (R3, R4, A-8).
- Host panel checks **M-UI-1 to M-UI-12**: [Host setup](../user-guide/host-setup.md#manual-in-game-checklist-not-yet-run).
- Iteration 1 owner items (install, Connector setup, host-only visibility, persistence, update
  notification): [Iteration 1 checkpoint](../iterations/iteration-1-checkpoint.md#owner-testing-instructions-follow-up-on-the-tts-machine).
- Iteration 2 owner items (P04, P10, persistence and key scan, rulebook upload C-10, T-10 and the
  disputed-moves panel moved here): [Iteration 2 checkpoint](../iterations/iteration-2-checkpoint.md#owner-testing-instructions-follow-up-on-the-tts-machine).
- The update-check wiring (#51) is merged: its in-game check (the **panel fits at 870 px** and the
  **update notice** appears, can be dismissed and snoozed, and names the newer release) is row
  **A-9** below. Background: [Update checks](../developer/update-checks.md#wiring).

## Setup

1. **Local test save.** In TTS: Games > Save & Load > **Create** a save named `MM iteration 3`
   from an empty table. Never use a subscribed Workshop mod. Never upload this save.
2. **Get the build**, either:
    - from the latest [GitHub Release](https://github.com/AndyW98/meeplemesh/releases/latest) (mod
      bundle and your platform's Connector; check the archive contains `THIRD_PARTY_NOTICES.txt`
      and compare checksums with `SHA256SUMS.txt`), or
    - from a checkout of the repository: `make build`.
3. **Deploy.** With TTS running and `MM iteration 3` loaded, from the repository root run
   `make deploy` (runs `make build`, then `tools/deploy/tts_deploy.py`: loopback editor API only,
   Global script and Global UI only). Use `make deploy-dry-run` first to see what would change. It
   refuses to overwrite a Global script that is not a MeepleMesh build unless you add
   `--allow-replace`; do not. `make deploy` has **not been run against real TTS yet**; if it
   fails, record the output (it never prints script contents) and paste the bundle by hand
   (`build/mod/global.lua` and `build/mod/global.xml` into the Global tab of the in-game editor).
4. **Save the game** in TTS afterwards (Games > Save & Load > Save): whether Save & Play writes the
   save file is unverified (audit SP-10).
5. **Check the first load** (rows A-1 and A-9): host chat shows
   `[MeepleMesh] MeepleMesh <version> (<channel>) loaded`; no Lua errors in the `~` console; the
   MeepleMesh button is top centre, below the menu bar; the panel fits on screen.
6. **Record** TTS version and branch (main menu corner; Steam > Properties > Betas), OS, and the
   MeepleMesh version shown in the panel. These go into every run record.

### Connect a model

- **Local model (run type L):** start your model server (for example `ollama serve` with a model
  pulled). In the panel choose connection **Local model**, server **Ollama** (the usual address
  `http://127.0.0.1:11434/v1` is filled in), type the model name, click **Test connection**.
  Details: [Host setup](../user-guide/host-setup.md).
- **Cloud model through the Connector (run type C):** follow
  [Connect a cloud model](../user-guide/connect-cloud-model.md): start the Connector, save your key
  **on the Connector's page in your browser** (never in TTS), then in the panel pick **Cloud
  provider** and click **Test connection**. Connector in-game checks T-1 to T-9 can be done here.

### Seat setup

Seats are **White** (plays X, moves first) and **Red** (plays O). In the panel's **Seats** list:

- **Human vs AI:** you sit at White and keep it **Human**; set Red to **AI** and give it the model.
  Also try the other way round once (you at Red, White set to **AI**).
- **AI vs AI:** set both seats to **AI** and sit at a different colour (for example Blue).
- A player sitting at an AI seat blocks it (*AI seats can't start*): move or switch the seat.
- Press **Start AI** in the Tic-tac-toe section. The AI must never send a request before you do,
  including right after a load. Full player instructions:
  [Play tic-tac-toe against an AI](../user-guide/play-tictactoe.md).

## Recording each run

Use one record per game series. A **run** is one model, one endpoint, one seat arrangement.

| Field | How to get it |
| --- | --- |
| TTS version and branch | M1 (menu corner; Steam > Properties > Betas) |
| MeepleMesh version and channel | Panel version line |
| Model name and version | Name as typed in the panel; the version or tag from the provider (for Ollama, `ollama show <name>`; for cloud models the provider's dated model id). Write "not exposed" if unknown. |
| Endpoint type | `local` (loopback model server), `connector` (cloud via Connector), or `other` (say what) |
| Moves | Number of moves made by the AI seats and by humans, per game |
| Legal-action rate | AI answers that were accepted on the first try divided by AI answers received. Count an answer as illegal when the panel shows a retry, *An AI move needs you* or the model server shows a malformed reply. |
| Retries | Number of extra requests for the same move (invalid answers, timeouts) plus presses of **Retry AI move** |
| Latency per decision | Time from the opponent's move (or **Start AI**) to the AI piece landing, measured with a stopwatch or screen recording. Cross-check: the Connector console prints status and duration of every chat request; the local server's log shows request times. The mod keeps no in-game latency display. |
| Result | X wins / O wins / draw / abandoned / blocked (say why) |
| Leaks | Anything seen that should not be there: key or `Bearer` text, a model's private data, another seat's information, in chat, `~` console, notes, Connector console or the save. "None found" only after the privacy check below. |

Copy the template into the results section:

```text
Run: <id>        Date: <yyyy-mm-dd>
TTS: <version> / <branch>     OS: <os>     MeepleMesh: <version> (<channel>)
Model: <name> <version>       Endpoint type: local | connector | other
Seats: <White kind> vs <Red kind>
Games: <n>   Moves: <n>   Legal-action rate: <accepted>/<received>
Retries: <n>   Retry AI move presses: <n>
Latency per decision (s): <min / typical / max>   how measured: <stopwatch | video | Connector log>
Results: <X|O|draw per game>
Leaks: <none found | describe>
Notes: <anything odd; no keys, no full model replies>
```

## Test runs

Do each run after the earlier ones pass or are marked blocked. Record in the results table below.

### R1 / R2: local model (endpoint type `local`)

- **R1 human vs AI.** You at White vs a local model at Red. Play three games: one you try to win,
  one you let the AI win, one draw if you can. Include one deliberate not-allowed move (see A-2,
  A-3).
- **R2 AI vs AI.** Both seats AI with the same local model. Let three games finish without
  touching anything. If the AI stops (*An AI move needs you*), press **Retry AI move** once, and
  record it as a retry.
- Expectation (not verified): P04 passes and the Test connection button reports *Connected* with a
  latency.

### R3 / R4: cloud model through the Connector (endpoint type `connector`)

- **R3 human vs AI**, **R4 AI vs AI**, as above, with a cloud provider selected in the panel and
  the Connector running. This is also Connector check T-6 (one real AI decision).
- Watch the Connector console while playing: one line per request with status and duration, never
  a key or body. Copy the lines you use for latency but check them for key-shaped text first.
- Cost: set a low budget and a request cap on the Connector page before starting; three games are
  at most a few dozen requests.

### R5: save and load in the middle of a game

Do it for a local run and for a Connector run.

1. Play until about four pieces are on the board. Save the game.
2. **Variant 1, AI waiting:** pause the AI, save, load. Expect: pieces where they were, the AI
   paused, no request until you press **Start AI**, then the game carries on from the same side.
3. **Variant 2, answer in flight:** press **Start AI**, save while the model is still thinking,
   load immediately. Expect: board unchanged, no late move lands, AI paused until **Start AI**.
4. Also rewind once (top bar) and confirm the same.
5. Check the save with the scan in the privacy check below.

### R6: multiplayer visibility (second client, if available)

With a second player connected (a friend or a second Steam account; note which):

- The second client sees **no** MeepleMesh button and no panel while the host has it open
  (M-UI-3); the update notice and setup guide are host-only too.
- The second client sees the table, pieces and chat. When they sit at an AI seat the host panel
  warns, and when they are at the human seat they can move their own pieces and drops are checked
  like the host's.
- Optional probe values: P10 EVT-18 (do object events appear on the second client?).
- If no second client is available, record *blocked: no second client* in the table. Do not
  infer.

### R7: privacy check (every run, and once at the end)

Aim: no key and no other-seat data anywhere you can look.

1. **Chat and console.** Scroll the whole host chat and the `~` console after each run. Look for
   `Bearer`, `sk-`, `api_key`, your key's first and last characters, and the Connector address
   with a token. Record exactly what you saw, never the value.
2. **Notes and notebook.** Open the notes and notebook tabs: they must hold nothing from
   MeepleMesh.
3. **Connector.** Click **Copy diagnostics** (C-9) and read it before pasting it anywhere: no key,
   no full personal paths. The console lines must not show keys or bodies.
4. **The save file** (Saves folder, see
   [where TTS keeps saves](https://kb.tabletopsimulator.com/getting-started/technical-info/#save-game-data-location)):
   save, then run these on a **copy**. They print counts and paths, never values.
    - Key-shaped text (no key on any command line):
      `grep -Eoc 'sk-[A-Za-z0-9_-]{8,}|Bearer [A-Za-z0-9._~+/=-]{8,}' "<save>.json"`
      should print `0`.
    - Your own key, without typing it: `printf '%s\n' "$MY_KEY" | grep -cFf - "<save>.json"`
      (set `MY_KEY` in the same shell without echoing it) should print `0`.
    - Settings should be present, so search for the model name you typed: it should be found
      under `LuaScriptState`. `python3 tools/probes/scan_save.py "<save>.json"` reports only
      `MMPROBE-...` markers (from P03/P07 runs); use it for those probes.
5. **Other-seat data.** Tic-tac-toe has no hidden information, so there is none to leak; the check
   is that a model only receives the board, its own mark and the legal cells. The headless harness
   asserts this against mocks only. To look in game, use P07 and confirm the second client sees
   nothing in a host-only panel; record the result as *no hidden data in this game* unless you
   see something.
6. Record "Leaks: none found" only after steps 1 to 4 for that run.

### Adapter and board checks (A rows)

These are the in-game checks listed in
[Building an adapter](../developer/adapters.md) (not yet run), plus update and rulebook items.
Do them in the same session.

| # | Check | Expected |
| --- | --- | --- |
| A-1 | The grid and 9 pieces spawn on a fresh table at a sensible height; tiles cannot be picked up | Grid centred, 5 red cubes left, 4 blue pawns right; tiles locked |
| A-2 | Dropping a piece on a cell during your turn snaps it there; off-grid drops go back home | Snaps to the middle of the cell; off-grid piece returns; only you see a short message |
| A-3 | An illegal drop (wrong turn, occupied cell, already placed piece) shows under **Disputed moves**; Accept and Revert work; the AI pauses meanwhile | Dispute listed; Revert puts the piece back; Accept keeps legal-but-unusual moves, an occupied cell cannot be accepted; AI resumes when none is left |
| A-4 | Human vs AI and AI vs AI games finish with a local model and through the Connector | See R1 to R4 |
| A-5 | Save mid-game, load: pieces stay, the AI waits for **Start AI**, no late move lands | See R5 |
| A-6 | Scripted piece moves (the AI's own moves, New game cleanup) do not trigger rejections or disputes (EVT-15, probe P10) | No *move put back* message for the AI's moves; no dispute for the AI |
| A-7 | Nothing private in chat, logs or the save | See R7 |
| A-8 | Rulebook: upload a short `.md` rulebook on the Connector page (C-10), start a game, let an AI seat look up a rule (T-10) | The excerpt reaches the prompt over loopback (T-10: the request goes to `/meeplemesh/rules/search`; rulebook text is never logged); depends on P04. Then remove the rulebook. |
| A-9 | Update check (#51): the host panel fits at **870 px** at 1080p and 1440p; with an older MeepleMesh installed the notice names the newer release, **Dismiss** hides only that release, **Snooze** hides notices for a day, **Check now** respects the minimum interval | Layout readable, notice correct; on a `dev` build the check is skipped by design |
| A-10 | Panel shows the AI's progress and the **An AI move needs you** and **Retry AI move** states when a model gives repeated bad answers (for example a wrong model name) | Retry button appears; pressing it asks again; fix the model name and it recovers |

## Baseline without TTS: the optional live-model harness

Before spending in-game time, you can check how a model behaves on the adapter's prompts without
TTS. The harness plays complete games through the same headless harness as `make harness`
(**mocked TTS**, real prompts, real provider and adapter code) against **your** OpenAI-compatible
endpoint. It is **owner-run only**: never run by CI or `make check`, and nothing here is an
in-game result.

```bash
# local model (no key)
make live-harness ENDPOINT=http://127.0.0.1:11434/v1 MODEL=<name> TYPE=local GAMES=3

# cloud model: put the key in an environment variable first (never on the command line)
read -rs MM_LIVE_KEY && export MM_LIVE_KEY
make live-harness ENDPOINT=https://<provider>/v1 MODEL=<name> TYPE=cloud KEY_ENV=MM_LIVE_KEY GAMES=3
```

- It refuses to run unless endpoint, model and endpoint type are given; `cloud` also needs
  `KEY_ENV`. Optional: `MODEL_VERSION="<text>"` is stored in the record.
- HTTP is done by `tools/live/http_post.py` (standard library Python 3). The key is read there from
  the environment variable named by `KEY_ENV`; the Lua side never sees it, and it appears in no
  argument, file or output. Redirects are not followed. Requests per game are capped
  (`--max-requests`, default 120; run `lua5.2 tests/harness/run_live_tictactoe.lua` directly to change it).
- Output goes to `build/live/tictactoe-<timestamp>.json` and `.csv` (git-ignored): moves, legal-action
  rate, retries, latency per decision (mean, p95, max), HTTP errors, results and a key-shape scan. The
  writer refuses to save a report that contains anything key-shaped.
- Latency here is HTTP time to your endpoint from this computer, not TTS time.
- Limits: it does not test the TTS WebRequest path, loopback restrictions (P04), saves or the
  Connector's handling; a model that behaves here can still fail in game.

## Results

Fill in after you run. Change a row only to what you actually saw; use *blocked: reason* when a
prerequisite failed. Agents never edit the Result column.

### Prerequisite probes

| Probe | Date | TTS version / branch | Result | Label |
| --- | --- | --- | --- | --- |
| M1 | - | - | not yet run | unverified |
| P04 | - | - | not yet run | unverified |
| P01 | - | - | not yet run | unverified |
| P09 | - | - | not yet run | unverified |
| P03 | - | - | not yet run | unverified |
| P07 | - | - | not yet run | unverified |
| P10 | - | - | not yet run | unverified |

### Runs

| Run | Seats | Model and version | Endpoint type | Games / moves | Legal-action rate | Retries | Latency per decision | Result | Leaks | Status |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| R1 | human vs AI | - | local | - | - | - | - | - | - | not yet run |
| R2 | AI vs AI | - | local | - | - | - | - | - | - | not yet run |
| R3 | human vs AI | - | connector | - | - | - | - | - | - | not yet run |
| R4 | AI vs AI | - | connector | - | - | - | - | - | - | not yet run |
| R5 | save/load mid-game (local) | - | local | - | - | - | - | - | - | not yet run |
| R5 | save/load mid-game (Connector) | - | connector | - | - | - | - | - | - | not yet run |
| R6 | second client | - | - | - | - | - | - | - | - | not yet run |
| R7 | privacy check | - | - | - | - | - | - | - | - | not yet run |

### Adapter and board checks

| # | Result | Status |
| --- | --- | --- |
| A-1 | - | not yet run |
| A-2 | - | not yet run |
| A-3 | - | not yet run |
| A-4 | see R1 to R4 | not yet run |
| A-5 | see R5 | not yet run |
| A-6 | - | not yet run |
| A-7 | see R7 | not yet run |
| A-8 | - | not yet run |
| A-9 | - | not yet run |
| A-10 | - | not yet run |

### Live-model harness (not TTS)

| Date | Model and version | Endpoint type | Games | Legal-action rate | Retries | Latency (mean / p95 / max ms) | Notes |
| --- | --- | --- | --- | --- | --- | --- | --- |
| - | - | - | - | - | - | - | not yet run |

## After the runs

1. Paste your filled records and results into this page (or the PR), without keys, Steam IDs or full
   model replies. Update the matching audit rows and probe results as described in the probe guide.
2. If something failed, **reopen or comment on** the matching issue; do not mark a check passed
   that you did not see.
3. #11 is closed only when you have recorded actual in-game results for the runs you consider the
   acceptance bar. Until then it stays open.
