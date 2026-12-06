# sdk/state

**Owns:** canonical game entities, state revisions, the event log,
transactions, seeded RNG and snapshots (serialize/restore). The authoritative
state lives in host Lua; board objects are only a projection of it.

**Does not own:** game rules (adapters), board objects (`sdk/board`),
persistence of secrets (never), when a save happens (the host decides; the
save-file envelope is `persist.lua`, #8).

Status: implemented for #6 (iteration 2): entity store, transactional
mutations with rollback, stale/duplicate rejection, seeded deterministic RNG,
bounded redacted event log and snapshot primitives. Covered by
`tests/spec/state/` (revision, rng, eventlog, state); no TTS API involved,
so the specs are pure Lua.

## Modules

| File | Owns |
| --- | --- |
| `revision.lua` | The revision counter: `new/get/bump/set/serialize/restore` |
| `rng.lua` | Seeded deterministic MINSTD generator: `int/shuffle/serialize/restore` |
| `eventlog.lua` | Bounded, redacted, metadata-only event log |
| `state.lua` | Entities, transactions, RNG + log wiring, snapshot serialize/restore |
| `persist.lua` | The save-file envelope for the Global `script_state`: versioned sections, secret scan before writing, byte budget, legacy and newer-version handling |

## Contracts (summary)

* **One authoritative mutation at a time.** All game-state changes go through
  `state:transact(fn, opts)`; operations are journalled and rolled back
  completely when the body raises, so state is never half-updated. A committed
  transaction bumps the revision exactly once and appends exactly one event.
* **Stale and duplicate rejection without mutation.** `expected_revision`
  rejects work built against an older revision; `idempotency_key` rejects
  replays of an applied action (bounded ring of recent keys). A *failed*
  transaction does not consume its key, so retries are possible.
* **Deterministic chance.** `state:rng()` is seeded (`state.new({ seed = ... })`)
  and its exact position is part of `serialize()`, so recorded seeds
  reproduce after a restore. RNG draws are NOT journalled: a rolled-back
  transaction cannot undo them.
* **Snapshots are primitives.** `serialize()` returns plain data (revision,
  RNG state, sorted entities, bounded log tail, recent keys); `restore(data,
  options)` is strict and rejects malformed saves wholesale. The options
  (`max_entities`, `max_entries`, `secrets`, `clock`) are runtime settings
  that are never stored in a snapshot, so callers must pass the same
  `secrets` (and limits/clock) again on restore so redaction and bounds keep
  working after a load. Secrets never enter state, revisions or events;
  observations for agents still go through `sdk/security/observation`.

## Save file (issue #8)

* **One envelope.** The Global `script_state` is a single string built by
  `persist.encode`: `{ format = "meeplemesh", version = 1, sections = { ...
  } }`. `mod/global.lua` saves `host_config` (the host settings), `connector`
  (the setup guide's state) and, since #10, `game` (the tic-tac-toe adapter
  snapshot, which wraps this module's `serialize()`), `board` (the GUID
  registry) and `agents` (the agent queue).
* **Secret scan before writing.** Every string in a section, table keys
  included, is checked with `errors.redact` (listed secrets, bearer tokens
  and `sk-` key shapes at a word start) and with the host panel's
  `leaks_key` check of the in-memory key. A section containing one is
  dropped, never written, and the host sees one chat warning naming the
  section, never the value.
* **Byte budget.** The `script_state` limit is undocumented (audit SP-5,
  decision D3), so `encode` defaults to 60000 bytes. Sections listed in
  `drop_order` are dropped first while the text is too large; with nothing
  left to drop the save fails instead of risking the unknown limit.
* **Failure handling.** A failed save in `mod/global.lua` keeps the
  previous save text, seeded from the text `onLoad` loaded, so a failed
  first save cannot wipe the file. Warnings print once per distinct
  problem, not on every ~10 s rewind checkpoint.
* **Loading.** An empty `script_state` is a fresh game. A save in the
  earlier format, without an envelope, loads as legacy. A corrupt save
  starts with defaults and warns. A save from a newer MeepleMesh version
  is not loaded and is written back unchanged, so it is never overwritten.

## Integration notes and limitations

* The agent queue (issue #5) still reads and bumps `revision.lua` directly
  to tag and stale-check requests. When an adapter applies actions through
  `state:transact`, the transaction owns the bump instead — do not double
  bump. Adapters own rules and decide which mutations are transactions;
  this module does not know any game.
* Entities are flat `{ id -> kind + plain fields }` with bounded id/kind
  names and plain JSON-like field data (validated via
  `sdk/security/observation.plain_copy`: no functions, userdata, cycles or
  NaN). Relations, board mapping (#7) and disk persistence (#8) build on
  these primitives.
* The event log keeps scalars only, redacted through
  `sdk/security/redact.lua`; tables and functions are dropped, strings are
  truncated, and both the in-memory log and the serialized tail are bounded.
* Disk persistence (#8, #10): state snapshots are saved inside the game
  adapter's section. `state.restore(data, options)` must still receive the
  host's current runtime options (at least `secrets`) when it loads a save,
  because snapshots deliberately omit them; the tic-tac-toe adapter takes
  them as `state_options`.
