# sdk/sandbox

**Owns:** generic mode (issue #64): reading an existing TTS table into plain
records, describing objects in words, short stable handles instead of GUIDs,
and each seat's privacy-filtered view. Works with any game and needs no
adapter, mapping file or vision model.

Since #16 it also owns the generic physical action set: checking an action
structurally, carrying it out as physical moves, announcing it, the `ask`
flow and AI-move objections.

**Does not own:** game rules (none are required), prompt building and leak
checks (`sdk/security/observation.lua`), the decision queue (`sdk/agents`),
the disputed-moves queue (`sdk/board/adjudicate.lua`), event wiring
and the panel (`sdk/host/generic_mode.lua`, `mod/controller.lua`,
`sdk/ui/generic_section.lua`).

Status: #14, #15 and #16, unit tests **mocked** with a fake table
(`tests/fixtures/fake_table.lua`). Nothing here has run in TTS; the TTS API
names that are not in the audit are marked UNVERIFIED in `reader.lua` and
`execute.lua`.

| File | Role |
| --- | --- |
| `reader.lua` | Live objects -> plain records via an injected api (`objects`, `hand_colors`, `hand_objects`); every getter in a pcall; `live_api()` for real TTS |
| `handles.lua` | Short stable handles (`soldier_3`, `unknown_token_4`) over `sdk/board/registry`; rebind on GUID change; serialize/restore; unnamed count |
| `describe.lua` | One bounded description per object (name, description, tags, type, face-down, stack count, contents count, tint, optional label, buttons by `#index` with tooltip and function name for blank labels); location in words; bounded area listing |
| `observe.lua` | One seat's view: public objects, own hand in full, other hands as counts, hidden zones left out, face-down objects and container contents hidden |
| `actions.lua` | The generic action schema (`SCHEMA`, `VERBS`), the prompt help (`system_prompt()`) and the structural checks (`check`) |
| `execute.lua` | A checked action as physical moves through an injected exec api, inside the suppression guard; revert snapshots; `live_exec()` for real TTS |
| `announce.lua` | Plain-words announcements from public facts only; the SA-11 output filter for model text |
| `adapter.lua` | The generic adapter: `observe(seat)`, structural `validate`, `apply`, `ask` questions, objections, save/restore; no `legalActions` |

## Visibility rules (observe.lua)

* Public objects: full metadata.
* The seat's own hand: in full (even cards flagged face down).
* Another seat's hand: a count only.
* Hidden zones: left out entirely, unless a caller-supplied private area
  marks the zone as owned by the seat.
* Caller-supplied private areas (the optional mapping, #61): full for the
  owner, a count (or nothing, `show_count = false`) for everyone else.
* Face-down cards and tiles outside the own hand: "face-down card" with a
  name-free handle; a face-down deck keeps its own name.
* Deck and bag contents: a count only, never the entries' names.
* Whose turn: the host-set active seat, else "unknown".

## Handles and privacy

A handle carries the object's name only if the object was public when first
seen; otherwise it is built from the type (`card_7`). An object that later
becomes hidden is shown under `handles:opaque(guid)`, which is always
name-free. Both resolve back to the GUID with `handles:resolve(handle)`. So
handles never carry a private name into a prompt or the save.

## Limitations

* Every TTS call is mocked; see the UNVERIFIED list in `reader.lua`.
* If TTS assigns new GUIDs on load (audit OBJ-5, unverified), restored
  handles point at dead GUIDs and the objects get new handles; `prune`
  releases the old ones.
* See "Generic actions" below for the limits of execution and revert.

## Generic actions (#16)

The model answers with one action, a flat JSON object checked against
`actions.SCHEMA` (parsed as data, never executed). Every object is named by
the handle from the observation.

| verb | fields | effect |
| --- | --- | --- |
| `move` | `objects`, `target`, `placement` (`on` / `near`) | objects to an area (zone name) or onto / next to an object |
| `flip` | `objects` | turned over (not for hand cards) |
| `rotate` | `objects`, `degrees` (-360..360, not 0) | turned about the vertical axis |
| `draw` | `source` (deck), `count` (1..10) | cards into the seat's own hand |
| `play` | `objects` (own hand), `target`, `face_down` | hand cards onto the table |
| `take` | `source` (container), `count`, `target` (optional, default own hand) | out of a container |
| `put` | `objects`, `target` (container) | into a container |
| `press` | `target`, `button` (`#n` / 0-based index, label, tooltip or function name) | a button the host allowed: handed to a person by default, pressed directly only if the host marked it `direct` (#89) |
| `pass`, `end_turn` | - | announced; nothing moves |
| `ask` | `question`, `to` (`host` default / `players`) | the turn waits for an answer |

**Structural checks only** (`actions.check`, no game rules): the action
matches the schema; every handle resolves to an object the seat can see
(public, its own hand, face-down by its name-free handle, its own private
area); nothing is in another seat's hand, a hidden zone, another seat's
private area or held by another player; targets exist (an area the exec
api knows that is not hidden unless the seat owns it, or a visible object
that is not in a hand and is not one of the moved objects); counts are 1..10
and at most what the container holds; a button exists and is allowed. A
handle that is hidden from the seat gets exactly the same feedback as a
handle that does not exist.

`adapter.validate(seat, envelope)` runs these checks for the agent queue,
so a broken action goes back to the model with feedback (the queue's normal
retries) instead of to the host. It is structural, not a rules engine; the
adapter still has no `legalActions`. `apply` re-checks on a fresh read.

**Execution** (`execute.perform`): every object call runs inside
`guard:run(guid, ...)` (`sdk/board/suppress`), and the container of a draw,
take or put is marked too. If a step fails, the steps already done are
reverted and the whole action fails (`apply` returns false, the queue hands
the decision to the host, `adapter.last_error()` says why).

**Events**: with `event_log` (an `sdk/state/eventlog`, e.g. `state:log()`),
each move appends `ai_move { actor, action, move, objects }`; objections,
reverts and questions append `ai_move_objection`, `ai_move_reverted`,
`ai_question` and `ai_question_answered`. Scalars only, never names. The
agent queue bumps the revision after a successful `apply`.

## API for the mod wiring and the panel

Construct with `sandbox.new(options)`:

| option | meaning |
| --- | --- |
| `api` | reader api (required): `reader.live_api()` |
| `exec` | exec api: `execute.live_exec()`. Without it only `pass`, `end_turn` and `ask` apply |
| `guard` | the `sdk/board/suppress` guard **shared with `sdk/board/reconcile`**, so the AI's own moves are not taken for human moves. Default: a private guard on `Time.time` |
| `allowed_buttons` | `{ [guid] = true \| "direct" \| { [label or index] = true \| "direct" } }` or `function(info) -> true \| "direct" \| false`, info = `{ seat, guid, handle, index, label, tooltip, click_function }`; `true` = hand-off (#89); default: no button allowed |
| `on_announce` | `function(text, info)`: post `text` to chat. info = `{ seat, verb, move_id?, question_id?, audience = "all" \| "host" }`; verbs include `objection`, `accept` and `revert` for the dispute flow. Announcements never carry private names |
| `on_question` | `function(q)` with q = `{ id, seat, question, to, decision_id }` (filtered text) |
| `event_log` | optional `sdk/state/eventlog` |
| `adjudicator` | optional `sdk/board/adjudicate` queue (or `set_adjudicator(q)` later) |
| `active_seat`, `private_areas`, `labels`, `handles`, `clock` | as before (#14/#15) |

Seat config for the queue: `schema = actions.SCHEMA`,
`system_prompt = actions.system_prompt()` (the open system prompt plus
`observation.GENERIC_ACTIONS_HELP`).

Host-allowed buttons: `adapter.allow_button(guid, button_or_nil, how)`
(`how`: nil / `"handoff"` (default) or `"direct"`; allowing again changes the
mode), `adapter.disallow_button(guid, button_or_nil)`,
`adapter.button_mode(guid, button)` (`"handoff"`, `"direct"` or nil),
`adapter.allowed_buttons()` (list of `{ guid, button, direct }`, `button` nil =
every button of the object, `direct = true` for direct presses). Entries
follow a GUID change through `adapter.on_state_change`.

Press hand-offs (#89): there is no supported TTS API to press a button as a
player colour (`Object.call` passes one table, so `function(obj, colour,
alt)` gets no colour; a `getVar` route failed in MoonSharp after running part
of the mod's function and is never used). A `press` of a hand-off button
executes nothing: chat gets "Red asks someone to press the "X" button on
<object> for Red." (`on_announce` verb `press_handoff`, audience `all`),
`on_question` gets `{ id, seat, question, to = "players", kind = "press",
decision_id }` and `apply` returns `false, adapter.PRESS_PENDING`, so the
decision waits like an `ask`. `adapter.press_done(seat, colour)` (chat
`!done`) or `adapter.answer(...)` confirms it, `adapter.skip_question(seat)`
means "not pressed"; then `queue:retry(decision_id)`. The seat's next
observation says which presses were handed off and whether a person
confirmed them; MeepleMesh cannot observe the press itself.

Objections (#9): `adapter.recent_moves()` lists the last 20 AI moves
`{ id = "m3", seat, verb, text, state }` (`done`, `disputed`, `accepted`,
`reverted`). `adapter.object(move_id, player_colour)` submits the move to the
adjudicator as kind `objection`, entity `ai_move_<id>`, action type
`ai_move`, reason `"<player> objects: <announcement>"`, and returns the
dispute id (the same id if already disputed). Build the adjudicator with
`adapter.dispute_hooks()`: `hooks.adapter.apply(tx, action)` keeps the move
on **Accept** (one state transaction, as for human disputes) and
`hooks.on_revert(guid, entity, reason)` restores it on **Revert**. A queue
shared with human disputes should route entities for which
`adapter.move_of_entity(entity)` is not nil to the hooks and the rest to the
board driver. `adapter.revert_move(move_id)` reverts without a dispute and
returns `{ restored, failed, total }`.

Questions: an `ask` makes `apply` return `false, "question pending"`, so the
queue puts the decision in front of the host (`awaiting_human`, reason
`apply_failed`) and makes **no new model call**. The panel shows
`adapter.pending_question(seat)` / `adapter.pending_questions()`;
`adapter.answer(seat, text, from_colour)` or `adapter.skip_question(seat)`
returns `true, decision_id`, and the caller then calls
`queue:retry(decision_id)`. The answer (or "skipped") appears in that seat's
next observation notes (last 3 kept).

## Privacy of actions (SA-11)

* Announcements are templates filled with public facts: an object's name
  only if it was public before the move; hand cards (the AI's own too),
  face-down objects and hidden objects by type ("a card from its hand", "a
  face-down card (card_8)"); a draw says the deck and the count only.
* Model text (the `ask` question) goes through `announce.filter`: every
  private string on the table (names, descriptions and tags of non-public
  objects, container entry names; the asking seat's own included) is
  replaced with `[hidden]`; if a private name still shows once spaces and
  punctuation are removed, the whole text is withheld. Chat formatting tags
  and control characters are removed, key shapes redacted, length bounded.
  The filter cannot catch paraphrases or hints, and ignores private strings
  under 3 bytes.
* Saved (`serialize`, version 2): handles, open questions (filtered text),
  answers (human text), allowed buttons (GUIDs and labels/indexes), counters.
  Moves and their snapshots are memory-only, like disputes, so after a load
  old AI moves cannot be objected to. Version 1 saves (#14) still load.

## Revert limits (best effort)

* Positions and rotations are restored; hand cards go back to the hand.
* A drawn or taken card is put back on top of its container, not to its old
  place inside it; a shuffled container stays shuffled.
* If TTS gives a taken object no GUID at once (audit OBJ-1), it cannot be
  put back automatically.
* A button press cannot be undone; the revert announcement asks the players
  to fix the rest by hand.
* What the mod's own scripts did in reaction to a move is not undone.

## UNVERIFIED TTS calls in execute.live_exec

Documented in the audit: `getObjectFromGUID` (OBJ-3), `setPositionSmooth`,
`setRotationSmooth`, `getPosition` (OBJ-12), `takeObject({ index })` (OBJ-8).
UNVERIFIED until the owner's desktop probe: plain `{x, y, z}` tables accepted
as vectors; `getObjects()` listing zones, and their type strings
(`Scripting`, `Hidden`, ...); `Player[colour].getHandTransform(1)` and that an
object moved there joins the hand; `takeObject` with `position`, `rotation`,
`smooth` and `guid`, its return value and whether the GUID is valid at once;
`putObject`; `getButtons()` entries with `click_function`, `function_owner`
and `tooltip`; and pressing a button through
`function_owner.call(click_function, { obj, colour, false })`. Seen in TTS
(2026-12-07, #89): `call` passes one table, so a click function written as
`(obj, colour, alt)` does not receive the colour. That is why presses are
handed to a person unless the host marks a button `direct`.
