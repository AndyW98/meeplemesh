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
    * `apply` of the generic adapter is a **stub** that returns
      `false, "not implemented"`: the AI can look at a table but cannot move
      anything yet. Generic physical actions are issue **#16, in progress**.
    * The object-hosted controller that would run this next to an existing
      mod's own Global script is issue **#66, in progress**.
    * `mod/global.lua` does not use `sdk/sandbox` yet. In a TTS save today only
      the tic-tac-toe adapter runs.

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
`hand_owner`, `buttons` (labels), `locked`. Objects without a usable GUID are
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

* `adapter.serialize()` returns `{ version = 1, handles = ... }`: handles,
  aliases and GUIDs only. Names of private objects are never in it, because
  private objects never had name-based handles. `adapter.restore(data)` is
  strict and rejects anything malformed without changing the adapter.
* `adapter.on_state_change(old_guid, new_guid)` rebinds a handle when TTS
  replaces an object (state change, audit OBJ-7).
* `handles:prune(records)` releases handles whose GUID is no longer on the
  table. Do not prune from a partial read: objects inside containers are not
  records.
* **UNVERIFIED (audit OBJ-5):** whether TTS keeps GUIDs across save and load.
  If it assigns new ones, restored handles point at dead GUIDs and the
  objects get new handles on the next read. Nothing wires `serialize` into
  `onSave` yet.

## Bounded output

A large table must not become a large prompt. The limits (all tested, mocked):

| Where | Limit |
| --- | --- |
| Reader | 2000 objects per read (the rest counted as dropped); 200 bytes per text field; 10 tags; 100 container entry names; 8 zones; 10 button labels |
| One object's description | 160 bytes; 80 bytes per description or label field; 5 tags |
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
  `held_by_color`, `getZones`, `getButtons`, `getLock`.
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

## In progress, not built

* **Generic physical actions (#16):** move, rotate, flip, draw, play, group,
  containers, controls, pass, ask. Until then `apply` returns
  `false, "not implemented"`, and a decision made with this adapter goes to
  the human hand-off ([Agent queue](agents.md#human-hand-off)).
* **Controller (#66):** how the sandbox runs inside an existing mod without
  replacing its Global script (probe P12 checks the options).
* **Optional mapping and labels (#61):** `private_areas` and `labels` are
  accepted by `observe.lua` today, but there is no mapping file format yet.
* **Dispute flow for generic moves:** the host-panel adjudication that exists
  for tic-tac-toe is not connected to generic mode.
