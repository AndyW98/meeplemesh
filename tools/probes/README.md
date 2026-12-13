# TTS runtime probes (issue #1)

Small, self-contained checks for the runtime claims in
[`docs/developer/tts-api-audit.md`](../../docs/developer/tts-api-audit.md) that the
public documentation does not settle. Each claim ID in the audit (for example
`WR-10`) names the probe that tests it.

**Status: none of these probes has been run in Tabletop Simulator.** Every
in-game claim in the audit stays "documented only" or "unverified" until the
owner runs the probe and records the result below. The helper scripts were
only exercised in a Linux container against local stand-ins (see
[What was tested here](#what-was-tested-here)).

## Safety rules

- **Use a separate local save.** Subscribe to nothing new. Start a new empty
  table (Games > Classic > any, or an empty Workshop-free table), then
  Games > Save & Load > Create a save named `MM probe`. Paste probes only into
  that save. Never paste them into a subscribed Workshop mod, and never upload
  the probe save.
- **No credentials.** No probe needs or accepts an API key. P04 sends the fixed
  dummy header `Bearer mm-probe-dummy-not-a-key`. Never replace it with a real
  key. Never type a real key into the P07 input fields.
- **Local targets only.** WebRequest probes call the loopback probe server
  (`probe_server.py`, bound to `127.0.0.1`). The only optional exceptions are
  `LAN_BASE_URL` (your own LAN machine running the same server) and
  `HTTPS_URL` (a public HTTPS endpoint you choose that does not echo request
  data). Both are `nil` by default.
- **No code execution from outside.** The probes never evaluate strings from
  the network, the editor bridge or user input. P02 spawns blocks whose script
  is padding generated inside the probe itself. `editor_bridge_probe.py` never
  sends Save & Play (messageID 1) or Execute Lua Code (messageID 3).
- **Clean up.** After each probe, load the save again without saving, or delete
  the `MM probe` save. Stop `probe_server.py` with Ctrl+C.

## How to run a Lua probe

1. Load the `MM probe` save.
2. Open the in-game Lua editor, select the Global tab, replace its script with
   the probe file's contents, and click Save & Play. (The docs say the editor
   is under **Scripting** on the top bar,
   <https://api.tabletopsimulator.com/overview/>; current builds may group it
   under a **Modding** menu. Record where you found it.)
3. Read the lines starting with `[MM-PROBE Pnn]` in chat (host only) or in the
   `~` System Console tab.
4. Copy them, together with the TTS version and branch (main menu, bottom
   corner, and Steam > Properties > Betas), into the results table.

## Probes

| Probe | File | Needs | Claims |
| --- | --- | --- | --- |
| P01 | `p01_lua_runtime.lua` | nothing | LUA-1..LUA-8, LUA-11 |
| P02 | `p02_script_size.lua` | nothing | LUA-9 (object scripts) |
| P03 | `p03_script_state.lua` | save and reload | SP-3, SP-4, SP-5, SEC-2 |
| P04 | `p04_webrequest_basics.lua` | `probe_server.py` | WR-1..WR-8, WR-16..WR-21, SA-7 (redirects with `Authorization`, #73) |
| P05 | `p05_webrequest_timing.lua` | `probe_server.py` | WR-10..WR-13 |
| P06 | `p06_webrequest_size_stream.lua` | `probe_server.py` | WR-14, WR-15 |
| P07 | `p07_ui_privacy.lua` | ideally a second client; `scan_save.py` | UI-1..UI-9, UI-11, SEC-1..SEC-4 |
| P08 | `p08_editor_bridge.lua` + `editor_bridge_probe.py` | nothing else listening on 39998 | EE-5, EE-6, EE-9 |
| P11 | `p11_object_census.lua` (**object script**, run inside a local copy of an existing mod) + optional `census_receiver.py` | the mod loaded in a local save | #13 census; object API calls used by #14–#16 (unverified from the cloud session); first object-script check for #66 |
| P12 | `p12_controller_object.lua` (**object script** on a block, inside a local copy of an existing mod) + optional `probe_server.py` | the mod loaded in a local save; ideally a second client (C2) | #66 controller checks C1..C11 (below) |
| P09 | `p09_open_url.lua` (added by #37) | a web browser | URL-1..URL-4 (below) |
| P10 | `p10_object_events.lua` (added by #7) | ideally a second client (EVT-18) | EVT-15, EVT-16, OBJ-5, OBJ-6, OBJ-11, OBJ-13, EVT-18 (below) |
| M1 | manual | - | TTS version and branch for every result |
| M2 | manual | a terminal | EE-3 (bind address of 39999 and 39998) |
| M3 | manual | beta branch | BETA-1, BETA-2 |
| M4 | manual | second client | UI-2, UI-9, SEC-3 (part of P07) |
| M5 | manual | second client | SEC-5 (host migration) |
| M6 | manual, after #2 | #2 deploy tool | LUA-9 (Global script size via Save & Play) |
| M7 | manual | editor bridge or Atom/VS Code plugin | SP-10 (does Save & Play write the save file?) |

### Helper scripts

- `probe_server.py`: loopback HTTP target for P04 to P06. Start it with
  `python3 tools/probes/probe_server.py` on the host machine (Python 3.8+,
  standard library only). It reports header names, lengths and a body hash,
  never header values or bodies, and refuses non-loopback addresses unless
  `--allow-lan` is given.
- `editor_bridge_probe.py`: loopback client for the External Editor API (P08).
  Prints message IDs, object names, GUIDs and script lengths only.
- `scan_save.py`: `python3 tools/probes/scan_save.py <save.json>` prints the
  JSON path of every `MMPROBE-...` marker in a save file, without printing
  values. Save files live in `Saves/` under the folders listed at
  <https://kb.tabletopsimulator.com/getting-started/technical-info/#save-game-data-location>.

### Per-probe notes

- **P01**: if TTS reports a parse error near `goto`, delete the `goto` block,
  run again and record "goto unsupported".
- **P02**: blocks appear in a row on the table. Record which sizes reported
  "loaded". If TTS freezes, record the size and stop.
- **P03**: run once per `STATE_KIB` value (64, 1024, 8192, 32768). Wait at
  least 30 s before saving so the rewind-checkpoint timing lines appear. Then
  run `scan_save.py` on the save: record whether the STATE marker is under
  `LuaScriptState` and that the MEMONLY marker is absent.
- **P04**: compare the probe server's console with the TTS output. For
  `custom POST json+auth`, record `authorization_present` and
  `authorization_length` (expected 31), never the value. For each
  `redirect <code> same|other` line (audit SA-7, #73), record whether the
  request was followed, `authorization_present` after the redirect, the
  method `/inspect` saw, and `url after`. `other` is a different host for
  TTS (127.0.0.1 to localhost); `authorization_present=true` there means
  TTS re-sends the header to another host.
- **P05**: if the 60 s request succeeds, rerun with `LONG_DELAY_S` 120 and 300.
- **P06**: the 32 MiB step may take a while; record time and any freeze.
- **P07**: after step 4, run `scan_save.py` on the save and paste its output.
  Record for each client what they saw. Without a second client, record the
  multiplayer rows as "blocked: no second client".
- **P09** (#37): the TTS API docs @82e567b document **no** function that
  opens a page in the system browser (full-text search of the cloned docs for
  `url`, `browser`, `open`, `overlay`, `clipboard`); the only documented
  browser is the in-game Tablet object (`Browser.url`, Tablet `setValue`), and
  `InputField` documents a `readOnly` attribute. Claims:
  **URL-1** no undocumented "open URL" global (names listed, never called);
  **URL-2** a URL printed in chat is / is not clickable, and where it opens;
  **URL-3** text in a `readOnly` InputField can be selected and copied with
  Ctrl+A / Ctrl+C and pasted into the system browser (the setup guide relies
  on this); **URL-4** (optional) a Tablet shows the page; downloads from it
  are not expected to reach the computer. Until P09 shows a supported way, the
  setup guide has **no** "Open download page" button.
- **P10** (#7): object events, GUID stability, lock semantics and smooth-move
  timing. The probe moves its block by script, then asks the player to move
  it. Record from the `[MM-PROBE P10]` lines: **EVT-15** whether pick-up,
  drop, rotate, spawn or player-action lines carry `phase=script` while the
  script moves the block (no such line means the events do not fire for
  scripted moves); **EVT-16** the exact `player=` `type:value` printed on each
  script-caused line; **OBJ-13** the `isSmoothMoving was true for about N s`
  lines for `setPositionSmooth` and `setRotationSmooth` (polled every 0.1 s,
  so the times are approximate; record a "poll limit" line if one appears);
  **OBJ-11** whether the block can still be picked up after the
  `LOCK ON setLock(true)` line, and whether any event line follows;
  **OBJ-5** the `same GUID after load: yes/no` line after a manual save and
  reload, and again after a rewind from the top bar; **OBJ-6** the GUID on
  the `onObjectSpawn` line after Ctrl+C / Ctrl+V, compared with the probe
  block's GUID; **EVT-18** (optional, second client) whether the second
  client prints the same `#numbered` event lines or none.
- **M2**: with TTS running and a save loaded, list listening sockets:
  Windows `netstat -ano | findstr ":3999"`, Linux `ss -ltnp | grep 3999`,
  macOS `lsof -nP -iTCP -sTCP:LISTEN | grep 3999`. Record whether 39999 is
  bound to `127.0.0.1` / `::1` (localhost only) or `0.0.0.0` / `::` (all
  interfaces).
- **M3**: in Steam, open Tabletop Simulator > Properties > Betas and record
  which branches are offered. On the beta branch, record the version and any
  MCP or AI tooling it exposes, with a link to the official patch notes that
  describe it. Rerun P01 and P04 on the beta branch and record them in
  separate rows.
- **M5**: with a second client, use "Give Host" (see
  <https://kb.tabletopsimulator.com/getting-started/player-roles/#give-host>).
  Record whether Global script variables survive, and from which machine the
  next WebRequest is sent (watch which machine's `probe_server.py` logs it).
- **M7**: with the `MM probe` save loaded, note the save file's modification
  time, push an unchanged Global script with Save & Play from an editor
  plugin, and check whether the file time changed. Record whether a manual
  save is needed to persist injected scripts.

## Results

Fill in one row per run. Keep stable and beta runs in separate rows. Paste
only `[MM-PROBE ...]` lines and helper output; never paste keys, Steam IDs or
other personal data.

| Probe | Date | TTS version | Branch | OS | Result (paste key lines) | Label |
| --- | --- | --- | --- | --- | --- | --- |
| P01 | - | - | stable | - | not yet run | unverified |
| P02 | - | - | stable | - | not yet run | unverified |
| P03 | - | - | stable | - | not yet run | unverified |
| P04 | - | - | stable | - | not yet run | unverified |
| P05 | - | - | stable | - | not yet run | unverified |
| P06 | - | - | stable | - | not yet run | unverified |
| P07 | - | - | stable | - | not yet run | unverified |
| P08 | - | - | stable | - | not yet run | unverified |
| P09 | - | - | stable | - | not yet run | unverified |
| P10 | - | - | stable | - | not yet run | unverified |
| M1 | - | - | stable | - | not yet run | unverified |
| M2 | - | - | stable | - | not yet run | unverified |
| M3 | - | - | beta | - | not yet run | unverified |
| M4 | - | - | stable | - | not yet run | unverified |
| M5 | - | - | stable | - | not yet run | unverified |
| M6 | - | - | stable | - | not yet run (needs #2) | unverified |
| M7 | - | - | stable | - | not yet run | unverified |

After a run, change the label to **verified** only for the claims the pasted
output actually shows, and update the matching rows in the audit.

## What was tested here

In the agent container (Linux, no TTS), on 2026-12-06:

- All `.lua` probes (P09 added for #37 on the same date) pass `luac5.2 -p` (syntax) and `luacheck --std lua52` with
  the TTS globals they use declared. This shows they parse as Lua 5.2, not that
  they run in TTS (MoonSharp).
- `probe_server.py` was started on `127.0.0.1` and exercised with `curl`:
  `/inspect` reported header names and `authorization_length` without the
  value, `/status/429`, `/delay/300`, `/size/1000`, `/stream/3/200`, `HEAD
  /chat`, `/utf8` and a bad parameter (400) behaved as described. Starting it
  on `0.0.0.0` without `--allow-lan` was refused. The dummy header value did
  not appear in its log.
- `editor_bridge_probe.py` was run against a mock that imitates the documented
  TTS side (listen on 39999, reply on 39998). It printed only message IDs,
  names, GUIDs and lengths. This is a **mocked** test, not evidence about TTS.
- `scan_save.py` was run on a small hand-written JSON file and reported marker
  paths without values (mocked).

## P11: object metadata census (issue #13)

P11 runs as an **object script**, so it can be used inside an existing Workshop mod (in a local
copy) without replacing the mod's Global script. Steps are at the top of
`p11_object_census.lua`. It prints **counts only** to chat; the full per-object dump (which names
hidden cards) goes either to `census_receiver.py` (saved under `build/probes/`, git-ignored) or to
the System Console via `log()`. Keep the dump private: never commit it or paste it into an issue.

| Date | TTS version/branch | Workshop mod (ID, update date) | Summary lines | Result |
| --- | --- | --- | --- | --- |
| | | | | not yet run |

## P12: object-hosted controller (issue #66)

P12 checks whether MeepleMesh can run from an object script next to a mod's own Global script.
All points are **unverified** until this probe is run. Steps are at the top of
`p12_controller_object.lua`.

| Check | Question |
| --- | --- |
| C1 | Does `self.UI.setXml` show a panel on a plain object? |
| C2 | Is an object UI element with `visibility="Host"` hidden from other players? |
| C3 | Can an object script read the Global UI (`UI.getXml`, `UI.getXmlTable`)? |
| C4 | Can an object script add a panel to the Global UI while keeping every original element, and restore the original exactly? Does the mod's own UI keep working? |
| C5 | Does `WebRequest` work from an object script? |
| C6 | Does an object's `onSave` string come back in `onLoad` after save and load? |
| C7 | Do `onObjectPickUp` / `onObjectDrop` in an object script fire for other objects? |
| C8 | Can the object script read `Player.getPlayers()` and the host's colour? |
| C9 | Object script size limit: run P02. |
| C10 | Does a full-screen transparent wrapper (`100%`, `raycastTarget="false"`) in the Global UI let clicks through to the table, and does its child panel lay out like a screen panel? |
| C11 | Does a Global UI button call the object's function as `"<GUID>/fn"`? |

C4 changes the Global UI for a few seconds and then restores it. If the mod's UI looks wrong
afterwards, reload the save without saving.

| Date | TTS version/branch | Workshop mod (ID, update date) | C1..C11 lines | Result |
| --- | --- | --- | --- | --- |
| | | | | not yet run |
