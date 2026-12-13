# Host setup: connect a model and assign seats

This page is for the person hosting a MeepleMesh game in Tabletop Simulator
(TTS). It covers the host settings panel added in issue #4.

> **Status:** the panel's logic is unit-tested outside TTS against mocked
> TTS APIs. **Nothing on this page has been checked in a real TTS game yet.**
> See the [manual in-game checklist](#manual-in-game-checklist-not-yet-run)
> at the end.

## Install

Follow the `INSTALL.md` in the release ZIP: paste `global.lua` into the
Global script and `global.xml` into the Global UI of **your own local save**,
then Save & Play. Developers: `make build`, then
`python3 tools/deploy/tts_deploy.py --bundle build/mod/global.lua --ui build/mod/global.xml`.

## Open the panel

Only the host sees the **MeepleMesh** button at the top centre of the screen, below the menu bar.
Click it to open the settings panel; click **X** to close it. The panel's top
line shows the installed version and release channel, for example
`MeepleMesh 1.2.0 (stable)`.

Other players don't see the button or the panel, and the script ignores
clicks and typing from anyone but the host. (Whether TTS still *sends* the
hidden panel to other players' computers is not documented; see
[Privacy](#privacy-and-api-keys).)

## Connect a model

Click the **Connection** button to switch between three modes:

| Mode | When to use | Key in TTS? |
| --- | --- | --- |
| **Local model on this computer (no key)** | You run a model server such as Ollama, LM Studio or the llama.cpp server on the hosting computer. Click **Server** to pick one; its usual address is filled in. | No |
| **Cloud provider via MeepleMesh Connector** | You use a cloud provider. The MeepleMesh Connector runs on your computer and holds your key; TTS only talks to it at `http://127.0.0.1:47326/...`. Click **Setup guide** and follow [Connect a cloud model](connect-cloud-model.md). | No |
| **Advanced: custom endpoint** | Any OpenAI-compatible base URL. For experts. | Only if enabled (see below) |

Then fill in:

- **Base URL**: ends in `/v1` for OpenAI-compatible servers. It must start
  with `http://` or `https://`, and must not contain a user name, password,
  `?query` or `#fragment` (keys never go in URLs).
- **Model**: the model name your server or provider expects.
- **Timeout (s)**: how long to wait for an answer, 1 to 600 seconds
  (default 60).

Problems are shown in red right under the field. Yellow notes are warnings,
for example that plain-`http` local servers have not been tested from TTS yet
(probe P04).

Click **Test connection**. The game keeps running while the test is in
progress. The result shows "Connected to `<model>` in `<n>` ms" or "Failed
(`<class>`)" with a hint. The classes are: `invalid_config`, `network`,
`timeout`, `auth`, `rate_limit`, `server`, `malformed`, `empty`, `refusal`.

The first time MeepleMesh contacts an address, Tabletop Simulator may ask
you to allow it. A **shield icon** appears at the bottom left of the screen,
next to the chat button: click it to open the **Network access** prompt. While
you have not answered, the panel stays on "Testing connection..." and shows
which address (host and port) to allow; the test finishes once you allow it. TTS's scripting API does not say whether that prompt
is open, so the hint appears for every pending test (#58). TTS asks once per
address and port. The **Setup guide** for the MeepleMesh Connector waits on
the Connector's usual port and says *Waiting for Tabletop Simulator: click
Allow in its network prompt* meanwhile. It does not try the Connector's other
ports while that prompt may be open, so one Allow is normally enough (#86, #87,
#105; not yet checked in TTS).

A successful test does not start the AI: the game section then says
**AI ready: press Start AI** (#57).

## Assign seats

The **Seats** list has one row per player colour (White, Brown, Red, Orange,
Yellow, Green, Teal, Blue, Purple, Pink; a game adapter may show fewer).
Grey (spectators) and Black (game master) are never seats.

For each seat:

- click the second column to cycle **Human / AI / Empty**;
- for AI seats, optionally set a **model override** (empty = the default
  model), a **budget** (Low / Medium / High: how much reasoning or effort the
  AI may spend) and a **timeout** (empty = the default timeout).

The **Status** column shows who is sitting there. Assignments belong to the
seat, not to a person: players joining, leaving or switching colour never
change them. If a player sits down at an AI seat, the row shows a conflict in
red; make the seat Human or ask the player to move.

The line at the bottom says whether AI seats can start. AI seats can't start
while the connection settings are invalid, while an AI seat's own settings are
invalid, or while a player sits at an AI seat. Games without AI seats are not
affected.

## Disputed moves

When an AI-run game refuses a move a human made on the table, the move can
wait for you instead of being undone at once. The panel then shows a
**Disputed moves** section with **Accept** (keep the move; as host you decide)
and **Revert** (move the piece back). It appears whenever a disputed move is
waiting; tic-tac-toe uses it (see
[Play tic-tac-toe](play-tictactoe.md#when-a-move-is-not-allowed)). Disputed moves are kept in memory only and
are not saved with the game.

## What is saved

Mode, server preset, base URL, model, timeout and the seat assignments are
saved with the game (Global `onSave`) and restored when it loads or rewinds.
**API keys are never saved.**

## Privacy and API keys

- **Best:** use a local model (no key) or the MeepleMesh Connector (your key
  stays outside TTS).
- **Typing a key into TTS is turned off.** TTS has no masked (password) input
  field, and it is not yet verified that text typed into a host-only field
  stays out of the save file and off other players' computers (probe P07).
  In custom mode the panel shows this warning instead of a key field.
- Developers can switch the key field on for testing
  (`ALLOW_IN_TTS_KEY_ENTRY` in `mod/global.lua`). Then the key is read only
  when you click away from the field, the field is cleared at once, the key is
  kept in memory only, is never saved, printed or shown, and must be typed
  again after every load or rewind. The field is **not masked**, so anyone
  looking at your screen can read it while you type.
  The key is only sent to `https://` addresses or to this computer, never over
  plain `http://` to another machine.
- Never type a key into chat, notes, the notebook or a script: those are
  shared and/or saved.
- To change or revoke a key, see
  [Change or revoke your key](connect-cloud-model.md#change-or-revoke-your-key).

## Manual in-game checklist (not yet run)

Status: **not yet run.** These need the owner's TTS installation; a second
TTS client is needed for the multiplayer rows. Record results (pass / fail /
blocked) with screenshots in the PR, labelled as manual in-game checks.

| # | Check | Expected | Result |
| --- | --- | --- | --- |
| M-UI-1 | Install the build in a new local save, Save & Play | Host chat: `[MeepleMesh] MeepleMesh <version> (<channel>) loaded`; no Lua errors | not yet run |
| M-UI-2 | Host: MeepleMesh button, open and close the panel | Button top centre, below the menu bar; panel opens/closes; layout readable; version line correct | not yet run |
| M-UI-3 | Second client seated at Red | Sees neither the button nor the panel, not even when the host has it open | not yet run (needs 2nd client) |
| M-UI-4 | Host clicks Connection, Server, seat kind and budget buttons | Labels cycle; preset row only in local mode; Connector note only in Connector mode | not yet run |
| M-UI-5 | Type a bad URL (`localhost:1234`) and clear the model | Red inline messages under both fields; bottom line says AI seats can't start once a seat is AI | not yet run |
| M-UI-6 | Test connection with a running local server (after #3 is wired) | Status changes to "Testing..." then result with latency; game stays responsive | not yet run (needs #3, P04) |
| M-UI-7 | Second client sits at a seat set to AI, switches colour, leaves | Conflict shown, then cleared; assignments unchanged | not yet run (needs 2nd client) |
| M-UI-8 | Change settings, save, reload the save; also rewind | Settings restored; panel closed | not yet run |
| M-UI-9 | Search the save `.json` for the typed model name and for `key` (see `tools/probes/README.md`, `scan_save.py`) | Settings present in `LuaScriptState`; no key | not yet run |
| M-UI-10 | Custom mode with key entry OFF (default) | Warning shown; no key field | not yet run |
| M-UI-11 | Dev only, after P07 passes: key entry ON, type a test marker (never a real key), click away | Field clears at once; status "Key set..."; marker absent from save, chat and log | not yet run (gated on P07) |
| M-UI-12 | Long-text fields and seat rows at 1080p and 1440p | Text fits or scrolls; seat list scrolls | not yet run |

Not verifiable with these checks: whether hidden UI is transmitted to other
clients' machines (audit UI-2, L8); that needs network inspection.
