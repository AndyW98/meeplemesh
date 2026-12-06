# sdk/board

**Owns:** mapping between TTS object GUIDs and logical entities, event
suppression while scripts move objects, reconciliation of physical edits,
scripted animations and capture of human actions as proposals.

**Does not own:** which objects mean what in a given game (adapters supply the
mapping), authoritative state (`sdk/state`).

Status: implemented in iteration 2 (#7) as pure Lua modules (no TTS calls);
tested with mocks (`tests/spec/board/`: registry, suppress, reconcile); not
yet verified in TTS — probe P10 (`tools/probes/p10_object_events.lua`) is
written but not run.

## Modules

| File | Owns |
| --- | --- |
| `registry.lua` | One-to-one GUID <-> entity id mapping, `rebind` for GUID changes, strict serialize/restore |
| `suppress.lua` | Time-window guard that ignores events caused by the board's own scripted moves (injected clock) |
| `reconcile.lua` | Human object events -> proposals -> adapter interpret/validate -> one `state:transact` or `on_revert` |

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
  `tostring()`ed.
* `accepted` — one `state:transact` committed, so the revision bumps once.

`rc:stats()` returns a new table with the count of each outcome; mutating it
never changes the counters.

## Adapter contract

The game adapter owns the rules; this module owns the order of checks and the
plumbing.

* `adapter.interpret(proposal)` returns an action table, or `nil` plus a
  reason. `action.type` must be a string of 1 to 32 characters matching
  `^[%w_%-%.]+$`.
* `adapter.validate(seat, action, revision)` returns `true`, or `nil`/`false`
  plus a reason.
* `adapter.apply(tx, action)` mutates through the transaction `tx`; raising an
  error aborts and rolls the transaction back.

The proposal passed to `interpret` is `{ seat, entity, guid, kind, data }`:
`seat` is the event's player colour, `entity` the mapped entity id, `guid`
the event's GUID, `kind` the event kind and `data` a bounded plain copy of
the event data (`{}` when the event carried none). No live event table escapes
to the adapter, and event data never appears in a reason string.

## Integration notes and limitations

* The TTS glue is not part of this module yet. Event handlers that call
  `handle`, and an `on_revert` that moves the object back inside
  `guard:run(guid, ...)` so the revert is not mistaken for a human move, are
  a later step.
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
* Manual adjudication of rejected moves is issue #9, not this module.
* Registry snapshots (`serialize()` / `restore()`) are separate from
  `sdk/state` snapshots; disk persistence of either is issue #8.
