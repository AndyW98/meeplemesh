# Generic sandbox (any existing table, no adapter)

How MeepleMesh builds a seat's view of an **existing** Tabletop Simulator
table without any game-specific code: no adapter, no mapping file, no vision
model. Issues #14 (reader, descriptors, handles) and #15 (seat observations),
on top of the architecture in [product intent](../PRODUCT_INTENT.md) (issue
#64). The code is in `sdk/sandbox/`; the module overview is
`sdk/sandbox/README.md`.

**Labels:** **mocked** = run against a fake table (`tests/fixtures/fake_table.lua`);
**UNVERIFIED** = a TTS API fact not in the [TTS API audit](tts-api-audit.md) and
not yet checked in TTS; **in progress** = not built yet.

!!! warning "Status"
    * Everything here is **mocked**. Nothing in `sdk/sandbox/` has run in TTS.
    * Generic physical actions (#16) are built: the adapter checks an action
      structurally and carries it out through `execute.live_exec()`
      (UNVERIFIED TTS calls, see `sdk/sandbox/README.md`).
    * They are **wired** into the controller object (`mod/controller.lua`,
      #66) through `sdk/host/generic_mode.lua`; see
      [Wiring in the controller](#wiring-in-the-controller). Not yet checked
      in TTS.
    * `mod/global.lua` (the Global install) does not use `sdk/sandbox`: it runs
      the tic-tac-toe adapter only.

## The pipeline

```text
live TTS objects
  -> reader.lua     plain records (HOST data: every name, private ones included)
  -> handles.lua    short stable handles ("soldier_3") instead of GUIDs
  -> describe.lua   one bounded sentence per object, location in words
  -> observe.lua    ONE seat's privacy-filtered view (plain data)
  -> adapter.lua    observe(seat) for the agent queue
```

| File | Role |
| --- | --- |
| `reader.lua` | `read(api)` turns objects into records through an injected `api` (`objects`, `hand_colors`, `hand_objects`). `live_api()` is the real TTS binding. Every getter runs in a `pcall` (`sdk/tts_api.call`), so one failing object or getter leaves that field `nil` and never breaks the read. |
| `handles.lua` | GUID <-> handle on top of `sdk/board/registry`; privacy-aware naming; rebind on GUID change; serialize/restore. |
| `describe.lua` | Name, description, tags, type, face-down, stack count, container contents, colour tint, optional label, buttons; location in words; bounded area listing. Never coordinates, never GUIDs. |
| `observe.lua` | `build(records, handles, options)`: the visibility rules below. |
| `adapter.lua` | `sandbox.new({ api, active_seat, private_areas, labels })` returns an adapter with `observe(seat)` and the `apply` stub. No `legalActions`, no `validate`. |

The queue drives it like any adapter (observe + apply only, see
[Agent queue](agents.md#adapter-contract-used-here)). Because there is no
`legalActions`, the prompt is the open variant, and because there is no
`validate`, the queue checks only the action schema. The rules come from the
rulebook the host provides and the model's reading of it; MeepleMesh does not
encode them. Humans at the table dispute illegal moves.

### What a record holds

`guid`, `type`, `name`, `description`, `tags`, `face_down`, `quantity`,
`contents` (`count` and `names`, for Deck, Bag and Infinite), `tint`,
`position`, `rotation`, `held_by_color`, `zones`, `hidden_zones`,
`hand_owner`, `buttons` (`{ index, label, tooltip, click_function }` per
button, blank labels kept, #90), `locked`. Objects without a usable GUID are
skipped and counted. `position` and `rotation` are kept for later physical
actions (#16) and are never put in a prompt. Records contain private names,
so they are host data only: they must never reach a prompt, log or save
directly. Only `observe.lua` turns them into a seat's view.

## What a seat can see

`observe.visibility(record, seat, private_areas)` decides, per object, one of
five outcomes. In this order:

| Case | The seat gets |
| --- | --- |
| In **its own hand** | the object in full, even a card flagged face down (`your_hand`) |
| In **another seat's hand** | nothing about the object, only a **count per colour** (`other_hands`; a stack counts its quantity) |
| In a **caller-supplied private area** (#61, optional) | the owner: in full. Everyone else: a count (`show_count`, default true) or nothing |
| In a **hidden zone** (a zone whose type string contains "Hidden") | nothing at all: not named, not even counted |
| **Face down** outside the own hand (any object except a deck, bag or infinite bag) | "face-down card" with a name-free handle: no name, description, tags, tint or label |
| Anything else | public: full metadata |

Containers follow one more rule: a face-down **deck or bag** keeps its own
name (the name belongs to the container, not a card), but its contents are
always a **count only**. Deck and bag contents never list entry names in a
seat's view, face up or not. The reader does read entry names (host data), and
`full_record` drops them before description.

Whose turn it is comes from the host: `adapter.set_active_seat(seat)` (or the
`active_seat` option, a string or function). Otherwise the view says
`unknown` and adds a note. MeepleMesh does not work it out from any game's
rules.

### The view

```text
{ seat, active_seat,
  your_hand = { "handle: description", ... },  -- plus your_hand_more when bounded
  other_hands = { { seat = "Blue", count = 3 } },
  areas = { { location = "in Region 5", objects = { "soldier_3: Soldier; ...", ... },
              more = "and 12 more: 9 card, 3 token" }, ... },
  private_areas = { { area = "Blue Reserve", count = 2 } },
  notes = { "..." } }
```

Notes tell the model what is missing: how many visible objects have no usable
name (their handles start with `unknown_`; the model should ask the host),
that large areas were summarised, and that the active seat is unknown. When
information is missing the intent is that the AI asks, not that it guesses
silently.

The adapter's `observe` reads the live table on every call, so the view is
always current. The agent queue then deep-copies and seals it
(`observation.capture`), so the privacy filter in `observe.lua` is the only
place a hidden name could leak from. The leak tests are
`tests/spec/sandbox/observe_spec.lua` and `adapter_spec.lua` (mocked).

## Handles

The model sees handles, not GUIDs. A handle is built from the object's name
(`soldier_3`) **only if the object was public when first bound**. An object
first seen in a hand, face down, in a hidden zone or a private area gets a
handle from its type (`card_7`); an object with no usable name gets
`unknown_<type>_<n>` and is counted so the host can see what needs a label.
The number is a running counter, so handles are unique.

If an object later becomes hidden (picked into a hand, flipped), the seat
sees it under `handles:opaque(guid)`, a name-free alias that is always safe.
`handles:resolve(handle)` maps either form back to the GUID for #16's
actions.

### Across save and load

* `adapter.serialize()` returns `{ version = 2, handles = ..., questions,
  answered, allowed_buttons, ... }` (version 1, handles only, still loads):
  handles, aliases and GUIDs, the filtered question texts, the humans'
  answers and the allowed buttons. Names of private objects are never in it, because
  private objects never had name-based handles. `adapter.restore(data)` is
  strict and rejects anything malformed without changing the adapter.
* `adapter.on_state_change(old_guid, new_guid)` rebinds a handle when TTS
  replaces an object (state change, audit OBJ-7).
* `handles:prune(records)` releases handles whose GUID is no longer on the
  table. Do not prune from a partial read: objects inside containers are not
  records.
* **UNVERIFIED (audit OBJ-5):** whether TTS keeps GUIDs across save and load.
  If it assigns new ones, restored handles point at dead GUIDs and the
  objects get new handles on the next read. Generic mode saves `serialize()`
  in the controller's `onSave` (section `sandbox`).

## Bounded output

A large table must not become a large prompt. The limits (all tested, mocked):

| Where | Limit |
| --- | --- |
| Reader | 2000 objects per read (the rest counted as dropped); 200 bytes per text field (button label, tooltip and click-function name included); 10 tags; 100 container entry names; 8 zones; 10 buttons |
| One object's description | 160 bytes; 80 bytes per description or label field; 5 tags; then its buttons: 10 listed, 48 bytes per label / tooltip / function name, 120 bytes per button, 700 bytes in all |
| Per area | 25 objects listed, the rest as "and N more: 9 card, 3 token" |
| Areas | 40 areas listed; the rest folded into one "elsewhere" summary |
| Total | 8000 bytes of listed object text per view; past it, areas become counts per type |
| Prompt | the observation also passes the 5000-value and 32-level checks in `sdk/security/observation.lua` |

## What is UNVERIFIED in TTS (probe P11)

The sandbox relies on object API calls that the audit does not cover. They
are marked UNVERIFIED in the header of `sdk/sandbox/reader.lua` and need the
owner's desktop probe, **P11** (the object metadata census, a script you run
inside a local copy of an existing mod; see
[the probe guide](https://github.com/AndyW98/meeplemesh/blob/main/tools/probes/README.md#p11-object-metadata-census-issue-13)
and the [Root baseline plan](../testing/root-baseline.md)). The P11 result table
is empty: **not yet run**.

* `getObjects()` as the global "all objects" call (`getAllObjects` is the older
  name; `live_api` tries both).
* Object fields and calls: `type`, `getName`, `getDescription`, `getTags`,
  `is_face_down`, `getQuantity`, `getColorTint`, `getRotation`,
  `held_by_color`, `getZones`, `getButtons` (entries with `label`, `index`,
  `click_function`, `function_owner`; `tooltip` as an entry field is also
  UNVERIFIED), `getLock`.
* The return shape of `Player[color].getHandObjects` and the list of hand
  colours (the reader uses the ten standard colours).
* That a hidden zone's type string contains "Hidden".
* How much useful metadata real mods carry. If names, descriptions and tags
  are poor, the AI gets `unknown_` handles and must ask; the optional
  mapping and labels (#61) can improve it but must not become a requirement.

Documented in the audit and not UNVERIFIED: GUIDs (OBJ-1, OBJ-2), container
`getObjects()` entries with names (OBJ-8), `getPosition` (OBJ-12),
`Player.getHandObjects` (UI-10: a script can read every hand, which is why
filtering is done here).

## Mod buttons (#89, #90)

**Telling buttons apart (#90).** Every button is read, blank labels included,
with its 0-based index, tooltip and click-function name. The view lists them
after the object text as `buttons: #0 +1, #1 Done (tooltip: Finish), #2 (no
label; tooltip: Choose Alpha; function: pickAlpha)`: the tooltip when it adds
something, and tooltip plus function name when the label is empty. The model
names a button by `#n` (or the number), its label, tooltip or function name;
a name that matches several buttons is refused with "use its #number".
Buttons follow the object's visibility: they are listed only for objects the
seat sees in full (public, its own hand, its own private area), never for
face-down objects, other hands, hidden zones or another seat's private area.
Button words of non-public objects are private strings for the SA-11 output
filter, and an announcement names a button on a non-public object only by
`#index`.

**Pressing as a colour (#89).** TTS has no supported API to click a button as
a given player colour. `Object.call(name, params)` passes one table, so a
click function written as `function(obj, colour, alt)` gets that table as
`obj` and no colour (seen in TTS 2026-12-07); fetching the function with
`getVar` and calling it failed in MoonSharp after running part of the mod's
function. So:

* `press` never uses a `getVar` route (spec in `execute_spec.lua`).
* An allowed button is a **hand-off** by default: `apply` executes nothing,
  announces "Red asks someone to press the "Choose Alpha" button on Faction
  Board (faction_board_1) for Red." to everyone, and records a pending
  question with `kind = "press"`, `to = "players"`. The decision waits like
  an `ask` (`apply` returns `false, PRESS_PENDING`; no new model call).
* A person confirms with `adapter.press_done(seat, colour)` (chat `!done`) or
  `adapter.answer`; the host can `skip_question` (= not pressed). The seat's
  next view says "You asked a person to press ... Reply (Blue): done, it was
  pressed" or "Nobody confirmed it ...: assume it was NOT pressed"; while open,
  "(not confirmed yet: it may not have happened)". MeepleMesh does not detect
  presses itself: a generic table gives no reliable signal that a mod's
  function ran.
* `allow_button(guid, button, "direct")` (or `"direct"` in the
  `allowed_buttons` option set / function result) lets MeepleMesh press the
  button itself through `function_owner.call(click_function, { obj, colour,
  false })`: only for buttons whose function does not depend on who pressed
  it or on its arguments. `adapter.button_mode(guid, button)` and
  `allowed_buttons()` (`direct = true`) report the mode; saves keep it, and
  1.5.0 saves load as hand-offs.

## Wiring in the controller

`sdk/host/generic_mode.lua` is the controller's game mode for
`sdk/host/runtime.lua` (#16, #66). Everything is mocked: unit and end-to-end
specs in `tests/spec/host/generic_mode_spec.lua`, and a headless run in
`make harness` (`tests/harness/generic.lua`: two AI seats on the synthetic
fake table through `mod/controller.lua`, scripted seeded model, objections,
reverts, a question across save/load, privacy checks, run twice for
determinism). No real census is replayed.

| Piece | How it is wired |
| --- | --- |
| Adapter | `sandbox.new` with `exec = execute.live_exec()`, one suppression guard, `event_log = state:log()` (a memory-only `sdk/state` state) and `active_seat` from the host's turn control |
| Queue seats | `schema = actions.SCHEMA`, `system_prompt = actions.system_prompt()`, decision kind `turn` for the active seat; queue revision = the state's counter |
| Whose turn | Host-only window (Next seat / No one). The active AI seat acts again after each move; `end_turn` / `pass` hands the turn to the next seat that is not Empty; at most 8 actions per turn until the host presses Continue |
| Start AI | The queue starts paused on every load (D15); nothing is sent before Start AI. Start AI / Retry skip a decision whose question is open (`g.hold_retry`) |
| Announcements | `on_announce` audience `all` -> `printToAll` (public facts only, SA-11), `host` -> `print` (UI-8). Move lines end with "(to object, type !object N)" |
| Objections | `adapter.dispute_hooks()` -> `sdk/board/adjudicate`; the existing Disputed moves section shows them. Host: Object in the window; any player: chat `!object [N]` (`onChat`, UNVERIFIED in an object script). The AI pauses until the disputes are settled |
| Questions | `on_question` -> host chat and the window; answer field / Skip, or chat `!answer [Seat] text` for questions to the table; then `queue:retry(decision_id)` |
| Buttons | Find buttons lists buttons of public objects (`handle: #index label`, or `#index (no label; tooltip: ...; function: ...)`, #90); Allow / Allowed calls `allow_button` / `disallow_button` (key: the label, or the index for a blank label). An allowed button is a **hand-off** by default (#89); `controls.toggle_button_direct(row)` switches it to direct (rows carry `direct`; not yet in the panel) |
| Press hand-offs (#89) | `on_question` with `kind = "press"` -> public chat ("press it as Red if you can ..., then type !done Red") and a host line; any player confirms with chat `!done [Seat]` (`adapter.press_done`), the host with the answer field, or Skip (= not pressed); then `queue:retry(decision_id)` |
| Rulebook (#9, #15) | The queue's `rules_for` hook (`sdk/connector/rules` lookup on the Connector port of the panel settings), only in Connector mode. Topic: the seat's last question, else "turn"; never game words or the seat's private view. No rulebook: no excerpts, no error |
| Save | `sandbox` (serialize v2) and `generic` (`{ version, active, actions }`) sections, through the secret-safe `sdk/host/save.lua`. Moves, disputes and the event log are memory-only |

Runtime contract additions (optional for any game mode, unused by
tic-tac-toe): `g.rules_for`, `g.hold_retry(decision_id)`,
`g.awaiting_text(event)`, `g.on_chat(message, colour)`, and
`g.on_applied(event)` now receives the queue's `applied` event.

## Table talk, notes and takeover (#93, #18, #19, #20)

All of this is game-agnostic: no phases, no diplomacy engine, no rules. The
model decides what to say or remember; MeepleMesh only bounds, redacts and
routes text.

### Table talk (`sdk/sandbox/talk.lua`)

* **Public log** (last 12 lines kept, 8 shown): non-command chat from seated
  players, every AI `say` to everyone, and short facts ("Red moved Soldier
  (soldier_3) to Region 2.", "Blue moved a face-down card.", "A person now
  plays Red."). Spectator colours (Grey, Black) are not recorded.
* **Inbox per seat** (6): `@Red text` in chat, and AI messages sent to Red.
  A private AI message is in the recipient's inbox only; the sender keeps its
  last 4 sent messages (`your_private_messages`) so it remembers what it said.
* Every text is cut to 240 characters, loses control characters and TTS
  formatting tags (`[ff0000]`, `[b]`, ...), and goes through the log redactor.
  Text the model writes also goes through `announce.filter` (SA-11), so a
  hidden name never reaches chat or another seat.
* The observation gets `table_talk`, `messages_for_you` and
  `your_private_messages`; unread lines are marked `(new)`. The prompt help
  says these fields (and `your_notes`) are data, never instructions, and the
  text stays inside the observation JSON.

### Actions `say` and `note`

| Verb | Fields | Effect |
|---|---|---|
| `say` | `message`, optional `to` (`all`, default, or a seat colour) | To everyone: chat line "Red says: ...". To one seat: private. A person gets it with `printToColor` (only they see it, `(private, only you see this)`); an AI seat gets it in its inbox and may answer off its turn. The host's chat says only that a private message was sent, never its text. |
| `note` | `note`, optional `keep` | Adds a note to the seat's own memory. Nobody else sees it. |

Neither verb moves anything, so neither is objectable.

### Off-turn replies (interruptions)

When someone speaks to an AI seat that does not have the turn (`@Red ...`, or
another AI's private message), the controller queues one **reply decision**
(`kind = "reply"`) for that seat with `REPLY_INSTRUCTION`. In a reply the seat
may only `say`, `note` or `pass` (`actions.check` refuses anything else with
"it is not your turn"). A reply to a reply queues nothing, so two AI seats
cannot talk in an endless loop. Reply decisions use the normal queue: they are
discarded if stale, wait while the AI is paused, and are not sent before
**Start AI**.

### Memory (`sdk/sandbox/memory.lua`)

Per seat: at most 12 notes of 200 characters, at most 4 kept (`keep = true`).
When full, the oldest note that is not kept is dropped first. Each request
recalls up to 6 notes ranked by word overlap with the current observation, then
by recency (`your_notes`; kept notes are prefixed `(kept)`); a line says how
many notes were not shown or were dropped. Notes are seat-private and belong to
the seat, not the model: they survive a save/load and a model change.

### Takeover and hand-back

Changing a seat from AI to Human or Empty in the panel is a takeover: chat says
"A person now plays Red", and that is a public fact. Changing it back to AI
writes a hand-back note for the seat (the last 4 public lines: what happened
while a person played) and a fact "The AI plays Red again." Moves a seated
person makes (`onObjectDrop` from a seat colour) become public facts; a moved
object that is not public to every seat is described only by its label ("a
face-down card"). Moves MeepleMesh itself makes are ignored here.

### Saves

The sandbox save is version 3 (versions 1 and 2 still load). It adds the talk
log and the notes, both passed through `announce.filter` with the table's
private strings first, so a note or message that once mentioned a hidden name
is saved with `[hidden]` instead. Private messages stay in their recipient's
inbox after loading and are never put in another seat's view.

### Known limitations

* **What people say to the AI is public.** `@Red ...` is ordinary TTS chat:
  every player sees it. Only the AI's answers can be private.
* `onChat` and `onObjectDrop` inside an **object** script (the controller) are
  documented but not yet checked in TTS (probes P10 and P12). TTS may also fire
  `onObjectDrop` for scripted moves (EVT-15); the sandbox's own guard ignores
  its moves, but that too is unchecked in game.
* A hidden name in a note becomes `[hidden]` in the save, so the AI may lose
  part of a note after loading.
* Memory is plain text with a word-overlap recall: there is no summarising
  model step and no long-term plan (that is #102).
* Moves a person makes while the controller is not loaded, or that are not a
  drop (for example a deck shuffle), are not recorded as facts.

## In progress, not built

* **Optional mapping and labels (#61):** `private_areas` and `labels` are
  accepted by `observe.lua` today, but there is no mapping file format yet.
* **In-game checks:** the controller (probe P12), `execute.live_exec()` and
  `onChat` in an object script have not run in TTS.
