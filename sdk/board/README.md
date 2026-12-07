# sdk/board

**Owns:** mapping between TTS object GUIDs and logical entities, event
suppression while scripts move objects, reconciliation of physical edits,
scripted animations and capture of human actions as proposals.

**Does not own:** which objects mean what in a given game (adapters supply the
mapping), authoritative state (`sdk/state`).

Status: implemented in iteration 2 (#7, #9) as pure Lua modules (no TTS calls);
tested with mocks (`tests/spec/board/`: registry, suppress, reconcile,
adjudicate); not yet verified in TTS — probe P10
(`tools/probes/p10_object_events.lua`) is written but not run.

## Modules

| File | Owns |
| --- | --- |
| `registry.lua` | One-to-one GUID <-> entity id mapping, `rebind` for GUID changes, strict serialize/restore |
| `suppress.lua` | Time-window guard that ignores events caused by the board's own scripted moves (injected clock) |
| `reconcile.lua` | Human object events -> proposals -> adapter interpret/validate -> one `state:transact` or `on_revert` |
| `adjudicate.lua` | Host queue of moves the adapter rejected: accept (one `state:transact`), revert, memory-only pending items (#9) |

## How an event is handled

`reconcile:handle(event)` checks one event in a fixed order and returns an
outcome string, plus a reason for `rejected`:

* `invalid` — the event is not a table, `kind` is not a word of 1 to 32
  characters or `guid` is not a string. Ignored, no revert.
* `scripted` — `guard:is_suppressed(guid)` reports that the board is moving
  this object itself. Ignored, no revert.
* `unmapped` — the GUID maps to no entity in the registry, so it is not a
  game object. Ignored, no revert.
* `no_player` — `player` is missing, empty or longer than 32 characters, so
  the seat is unknown (audit EVT-16). Ignored, no revert.
* `rejected` — the event reached the adapter but the move was undone.
  `on_revert(guid, entity, reason)` runs first, then the counter is bumped.
  The reasons are: `bad data` (the plain copy of the event data failed),
  `adapter error` (`interpret` or `validate` raised), `uninterpretable`
  (`interpret` returned no usable action), `invalid action` (`validate`
  returned something other than `true`), or the transaction's own reason,
  `tostring()`ed. A refused `validate` is only rejected when no adjudicator is
  configured (see `adjudicate`).
* `adjudicate` — an optional adjudicator is configured and `adapter.validate`
  refused the move, so it is queued for the host instead of being reverted.
  The outcome carries the queue's id. When the queue refuses the item (for
  example because it is full) or raises, the move falls back to `rejected`.
* `accepted` — one `state:transact` committed, so the revision bumps once.

`rc:stats()` returns a new table with the count of each outcome; mutating it
never changes the counters.

## Host adjudication (#9)

Pass an optional `adjudicator` (a `sdk/board/adjudicate.lua` queue) to
`reconcile_mod.new` and a refused `validate` becomes a disputed move the host
decides on instead of an automatic revert. The queue holds at most 50 pending
items by default (1 to 500), oldest first, with ids `a1`, `a2`, ... from a
counter that is never reused.

* `accept(id)` applies the move through **one** `state:transact`, although
  validation failed: the host is trusted (`docs/ARCHITECTURE.md`). The
  transaction records actor `host`, action type and event type `adjudicated`.
  When it fails, the item stays pending and the reason is returned, so the
  host can still choose **Revert**.
* `revert(id)` calls `on_revert(guid, entity, "host reverted")` and removes
  the item; `revert_all(reason)` does that for every item, oldest first. A
  raising callback is ignored and still counted.
* Pending items are **memory-only** and never saved: after a load the board is
  back at the saved positions and old disputes are void.
* The idempotency key is `adjudicate:<id>@r<revision>`. Queue ids restart at
  `a1` for every queue while the state remembers recent keys, so the state
  revision keeps the keys unique across save/load and rewind.
* `pending()` returns summaries only (`id`, `guid`, `entity`, `seat`, `kind`,
  `reason`, `action_type`), so the action table itself never reaches the UI;
  `stats()` counts submitted, accepted, reverted and pending.

The panel section (`sdk/ui/adjudication_section.lua`, element ids prefixed
`mm_adj_`) shows up to 3 items, oldest first, with **Accept** and **Revert**
buttons, a "+N more waiting" line and an error line. It stays hidden while no
queue is set or nothing waits. Since #10, `mod/global.lua` wires a queue for
the tic-tac-toe adapter, so the section shows while a disputed move waits.

## Adapter contract

The game adapter owns the rules; this module owns the order of checks and the
plumbing. The adapter and each of its functions are **optional** (issue #64:
no rules engine is required). In generic mode (no adapter, or one without
`interpret`/`validate`) a human move is an accepted fact: never reverted or
sent to adjudication, but still recorded through ONE `state:transact` (revision
bump, idempotency key, one `human_move` event with the action type, actor and
entity id only, never event data). Without `interpret` the action is
`{ type = event.kind, entity, guid, data }`; without `apply` the canonical
state is not changed. Humans dispute moves at the table. A full adapter (the
tic-tac-toe one) behaves exactly as before.

* `adapter.interpret(proposal)` (optional) returns an action table, or `nil` plus a
  reason. `action.type` must be a string of 1 to 32 characters matching
  `^[%w_%-%.]+$`.
* `adapter.validate(seat, action, revision)` (optional) returns `true`, or `nil`/`false`
  plus a reason.
* `adapter.apply(tx, action)` (optional) mutates through the transaction `tx`; raising an
  error aborts and rolls the transaction back.

The proposal passed to `interpret` is `{ seat, entity, guid, kind, data }`:
`seat` is the event's player colour, `entity` the mapped entity id, `guid`
the event's GUID, `kind` the event kind and `data` a bounded plain copy of
the event data (`{}` when the event carried none). No live event table escapes
to the adapter, and event data never appears in a reason string.

## Integration notes and limitations

* The TTS glue is not part of this module. Since #10, `mod/global.lua` feeds
  `onObjectDrop` into `handle`, and the tic-tac-toe board driver
  (`adapters/tictactoe/tts_board.lua`) moves objects back inside
  `guard:run(guid, ...)` so the revert is not mistaken for a human move.
* Whether TTS fires object events for scripted moves is unverified (audit
  EVT-15), so the suppression guard is deliberately conservative: it marks
  the objects the board moves and ignores their events for a time window,
  instead of trying to tell scripted events from human ones.
* GUIDs may change (audit OBJ-5, OBJ-6, OBJ-7): a state change spawns a new
  object with a new GUID. The entity id is the stable side of the mapping, so
  adapters should call `registry:rebind(entity, new_guid)` for a known entity
  that turns up under a new GUID.
* Playerless events are ignored (`no_player`, audit EVT-16) rather than
  guessed at a seat.
* Manual adjudication of rejected moves lives in `adjudicate.lua` (#9);
  `reconcile.lua` takes it as an optional `adjudicator` and never requires it.
* Registry snapshots (`serialize()` / `restore()`) are separate from
  `sdk/state` snapshots; disk persistence of either is issue #8.
