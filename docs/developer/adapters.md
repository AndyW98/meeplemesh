# Building an adapter, using tic-tac-toe as the example

!!! important "Adapters are optional"
    MeepleMesh plays existing TTS games **without** an adapter: the generic sandbox (`sdk/sandbox`,
    iteration 4) observes the table, the model reads the rules you provide, and players dispute
    illegal moves. See [product intent](../PRODUCT_INTENT.md) and
    [architecture](../ARCHITECTURE.md#seat-interface-generic-mode). An adapter is an **optional
    enhancement** for a game where you want rule checks, scoring or automation, such as the
    tic-tac-toe reference below. Its `legalActions`, `validate` and `victory` functions are
    optional capabilities, not requirements for playing a game.

An **adapter** teaches MeepleMesh one game: its rules, what each seat may
see, which actions are legal and how the game's pieces sit on the TTS table.
It is an optional enhancement; see "What an adapter must and may do" below.
The SDK (`sdk/`) stays game-independent; everything about a game lives in
`adapters/<game>/`. Issue #10 added the reference adapter,
[`adapters/tictactoe/`](https://github.com/AndyW98/meeplemesh/tree/main/adapters/tictactoe),
which this page walks through as an example of a **full** adapter.

**Labels:** **mocked** = run against stubs (busted, the headless harness);
**not yet run** = needs a real TTS session (owner checklist, #11). Nothing on
this page has run in TTS yet.

## What an adapter must and may do

The decision queue ([Agent queue](agents.md#adapter-contract-used-here)) is
the only consumer of the adapter-shaped interface, and it needs two functions:

| Function | Status | Without it |
| --- | --- | --- |
| `observe(seat)` | **required** | nothing can be asked of the model |
| `apply(action)` | **required** | nothing can be carried out |
| `legalActions(seat)` | optional | the prompt says actions are not pre-checked and lists none |
| `validate(seat, action, revision)` | optional | the queue checks only the seat's action schema, the revision and the idempotency key; illegal moves are applied and the humans dispute them |

`queue_mod.new` raises when `observe` or `apply` is missing. Everything else
in the [contract](#the-contract) below (`pendingDecisions`, `rules`,
`victory`, `serialize`/`restore`, `reconcileBoard`, `board_adapter`) is used by
`mod/global.lua` and the host panel for tic-tac-toe, not by the queue.

### The default: the generic sandbox adapter

With no adapter written for a game, the default is `sdk/sandbox/adapter.lua`:
`observe(seat)` reads the existing table and `apply(envelope)` is, today, a
stub (issue #16 builds the generic physical actions). It has no
`legalActions` and no `validate`. It is described in [Generic sandbox](sandbox.md).
It is not yet wired into `mod/global.lua`, so in a TTS save only the
tic-tac-toe adapter runs today.

### A minimal adapter

Two functions are enough to put a seat in front of a model:

```lua
local adapter = {
    -- What this seat may see, as plain data. Never another seat's secrets.
    observe = function(seat)
        return { board = describe_my_table(), you = seat }
    end,
    -- Carry out the action; false (or raising) hands the decision to a human.
    apply = function(envelope)
        return do_it(envelope.actor, envelope.params)
    end,
}
local q = queue_mod.new({ adapter = adapter, revision = rev })
q:add_seat("Red", { provider = provider, schema = action_schema })
```

(`describe_my_table` and `do_it` stand for your own code.) The seat's
`schema` is still required: it is what the provider sends to the model and
what the queue re-checks when there is no `validate`.

### Optional features, each independent

* `legalActions` and `validate`: rule checks for a game where you want them.
  Add `legalActions` alone and the model gets a list to choose from (the
  queue still checks only the schema); add `validate` alone and bad moves are
  rejected with a reason the model sees, without a list.
* The other tic-tac-toe pieces (`pendingDecisions`, `rules`, `victory`,
  `reconcileBoard`, state in `sdk/state`, a panel section) are conveniences
  of that adapter and its Global wiring. None is required by the SDK for a
  seat to play.
* Never let an optional feature become a prerequisite for a game
  ([product intent](../PRODUCT_INTENT.md), invariant 6).

## Tic-tac-toe, a full adapter

Tic-tac-toe is the reference example of everything above implemented at once:
it checks every move, scores the game and keeps its own canonical state. It
is a worked example and a regression test, not the template every game has
to follow.

## Files

| File | Role | TTS calls? |
| --- | --- | --- |
| `adapters/tictactoe/rules.lua` | Pure rules: the 8 lines, outcome, free cells, original rules text | no |
| `adapters/tictactoe/board.lua` | Table layout: cell positions, cell under a drop, home slots, object descriptions (built-in types only) | no |
| `adapters/tictactoe/adapter.lua` | The adapter contract on top of `sdk/state` | no |
| `adapters/tictactoe/tts_board.lua` | Spawns, finds (by memo) and moves the objects; `sync()` and `revert()` | yes, injected |
| `adapters/tictactoe/panel_section.lua` | Host panel section: status, **New game**, **Start/Pause AI**, **Retry AI move** | no |
| `mod/global.lua` | Wires TTS events, the agent queue, the reconciler, the adjudicator and the save | yes |

Keep the same split in a new adapter: pure rules and layout you can test
without TTS, one thin module that talks to TTS through injected functions,
and the Global script only as glue.

## The contract

From [ARCHITECTURE.md](../ARCHITECTURE.md), "Adapter contract". This is the full
adapter. The SDK calls
these as plain functions (`adapter.observe(seat)`, no `self`), so the
tic-tac-toe adapter builds them as closures around its state.

| Function | Tic-tac-toe |
| --- | --- |
| `observe(seat)` | The public board (`board` rows, `cells`), `you` (the seat's mark or `spectator`), `to_move`, `status`, `winner`, `game_number`. There is no hidden information, so every seat sees the same board. A game with secrets must put only that seat's secrets here (see the isolation test in `tests/spec/security/isolation_spec.lua`). |
| `legalActions(seat)` | `{ { type = "place", cell = n }, ... }` for each empty cell, on that seat's turn only. |
| `validate(seat, action, revision)` | `true` or `false, reason`. Checks, in order: action shape and type, **revision** (the argument and `action.expected_revision` must equal the current revision), actor matches the seat, idempotency key shape, the seat plays, game not over, **turn**, `cell` a whole number 1 to 9, **cell empty**, and for physical moves the piece belongs to the seat and is not yet on the board. Never mutates. |
| `apply(action)` | Rejects a **duplicate idempotency key** first, validates again, then makes **one** `state:transact` with `expected_revision` and `idempotency_key`, so stale and duplicate actions change nothing. Returns `true` or `false, reason`. |
| `pendingDecisions()` | One `{ seat, kind = "turn", instruction }` for the side to move; none once the game is over. |
| `rules(topic, seat)` | Short original text: `summary` (default), `actions`, `board`. Written for this project, not copied from a rulebook. |
| `victory()` | `{ status = "playing" | "won" | "draw", winner, seat, line }`. |
| `serialize()` / `restore(snapshot, options)` | `{ version, game, seats, state = sdk/state snapshot }`. Restore is strict: another game, other seats or a board that does not match the stored result is refused and nothing changes. Pass the runtime `state_options` (`secrets`, `clock`) again on restore; snapshots never hold them (see `sdk/state/README.md`). |
| `reconcileBoard(objects, bindings)` | A pure plan: which pieces to bind to which GUID (by memo), what to spawn, which pieces to move to their state position, which registry entries to drop. `tts_board.lua` carries it out. |

### Actions

One shape for models, humans and the host:

```lua
{ id = "d3" or "drop:<guid>:r<rev>", type = "place",   -- type is optional ("place")
  actor = "Red",                                       -- the seat (TTS colour)
  params = { cell = 5, piece = "o2" },                 -- piece only for physical moves
  expected_revision = 7,
  idempotency_key = "Red:d3:r7" }
```

The agent queue's envelope (`{ id, actor, kind, expected_revision,
idempotency_key, params }`, see [Agent queue](agents.md)) already has this
shape: the model only fills `params`, after the provider checked it against
the adapter's schema. Model output is data; it is never executed.

### State

Entities in `sdk/state`: `game` `{ turn, status, winner, line, number }` and
one per piece, `x1`..`x5` and `o1`..`o4` `{ mark, cell }` (cell 0 = not on
the grid). The board is derived from the pieces, so there is one source of
truth. Every change is one transaction: setup, each move, each accepted
dispute and **New game** (one transaction that sends every piece home).

### Seats

The host panel and the agent queue key seats by TTS colour. The adapter maps
marks to colours, by default **X = White** and **O = Red**, and
`game.seat_list()` gives the panel its seat list, so only those two rows show.

## Agents

`mod/global.lua` registers each seat with the queue with:

* `schema = ttt.ACTION_SCHEMA`: `{ cell: integer 1..9 }`, no other field.
  The provider sends it as the tool's parameters (or asks for JSON text) and
  rejects anything else as `malformed`, which the queue retries with feedback.
* `system_prompt = game.system_prompt(seat)`: the seat's mark, the rules
  summary and the action format (under the 2000-character limit).
* The prompt itself is built only by `sdk/security/observation` from
  `observe(seat)` and `legalActions(seat)`, so the model sees the legal
  action list as JSON.

The queue tags each request with the revision. The adapter's transaction
bumps the revision, so the queue gets a **revision view**,
`game.queue_revision()`, whose `bump()` only reads the revision ("do not
double bump", `sdk/state/README.md`). Any adapter that applies through
`state:transact` needs the same view.

`tick()` in `mod/global.lua` enqueues a decision for every AI seat listed by
`pendingDecisions()` and cancels queued decisions the game no longer waits
for. Human seats get no decision: they move pieces on the table.

## Human moves on the board

1. `onObjectDrop(player_color, object)` builds an event `{ kind, guid,
   player, data = { x, z } }` and passes it to `sdk/board/reconcile`.
2. The reconciler ignores our own scripted moves (the suppression guard),
   objects that are not mapped pieces and events without a player.
3. The adapter's `board_adapter.interpret` turns a drop on the grid into a
   place action for the cell under the piece. A drop off the grid, or back on
   the same cell, is uninterpretable and **reverted**: the piece goes back to
   its cell or home slot, and the player gets a private chat line.
4. `validate` runs. A legal move is applied in one transaction and the piece
   snaps onto the cell. An illegal move (wrong turn, someone else's piece,
   occupied cell, a placed piece moved) goes to the **host adjudicator**: the
   **Disputed moves** section appears in the panel and the AI pauses until
   every dispute is settled. **Accept** applies it in one transaction (the
   host is trusted; an occupied cell still cannot be accepted), **Revert**
   moves the piece back.

Every scripted move runs inside `guard:run`, because TTS does not document
whether scripted moves fire object events (audit EVT-15). The wiring spec
checks the worst case: every scripted move echoed as a drop by a player.

## The board

`board.lua` describes 18 objects, all built-in TTS types (names verified
against the TTS API documentation's "Built-in Object" page): 9 locked,
non-interactable `BlockSquare` tiles flattened into the grid, 5 X pieces
(`BlockSquare` cubes, red tint) and 4 O pieces (`Chess_Pawn`, blue tint).
No Workshop asset, no image or model URL. Each object carries its key in
`memo` (`mm_ttt:x1`, `mm_ttt:cell5`), which the save keeps (audit SP-8).
After a load, `tts_board.sync()` rebuilds the GUID map from the memos
instead of trusting saved GUIDs (decision D19), respawns anything missing and
moves pieces to where the state has them.

## Save and load

`onSave` stores, through `sdk/state/persist`: `host_config`, `connector`,
`game` (the adapter snapshot), `board` (the registry) and `agents` (the
queue). Disputed moves are memory-only by design (#9): after a load the board
is projected from the saved state, so old disputes are void.

`onLoad` (which also runs on rewind) retires the previous game first: its
queue is paused and every callback carries a load generation, so a reply to a
request from before the load never reaches the new game. The restored queue
is invalidated and paused (audit D15); a fresh game starts paused too, so no
model is called before the host presses **Start AI**.

## Tests

| What | Where | Label |
| --- | --- | --- |
| Every rule, all 8 lines for both marks, draw, rules text | `tests/spec/adapters/tictactoe/rules_spec.lua` | mocked (pure) |
| Contract, turn order, restart, rejections without mutation, serialize/restore, reconciliation and adjudication of human moves | `adapter_spec.lua` | mocked (pure) |
| Layout and object descriptions | `board_spec.lua` | mocked (pure) |
| Board driver: spawn, memo rebind, guard, revert | `tts_board_spec.lua` | mocked (object stub) |
| Panel section and its XML | `panel_section_spec.lua` | mocked |
| Human vs AI, reverts, echoes, disputes, New game, Retry, save/load with GUID changes and a late reply | `wiring_spec.lua` | mocked |
| Complete AI vs AI games, determinism, invalid answers, save/load mid-game | `harness_spec.lua` and `make harness` | mocked |

The **headless harness** (`tests/harness/`) loads the real `mod/global.lua`
with mocked TTS globals (`tests/stubs/` plus `tests/harness/tts_world.lua`)
and a scripted, seeded "model" transport that reads the legal actions out of
the prompt and answers in the OpenAI tool-call format, sometimes wrongly on
purpose. `make harness` (part of `make check`) plays ten games twice with the
same seed and fails unless every game ends with a result, the table matches
the state and both runs agree:

```sh
make harness
lua5.2 tests/harness/run_tictactoe.lua --seed 4 --games 20 --mistakes 30 --save-load-at 3
```

## In-game checks (for the owner checklist, #11; not yet run)

| Check | Status |
| --- | --- |
| The grid and 9 pieces spawn on a fresh table at a sensible height; tiles cannot be picked up | not yet run |
| Dropping a piece on a cell during your turn snaps it there; off-grid drops go back home | not yet run |
| An illegal drop shows under **Disputed moves**; Accept and Revert work; the AI pauses meanwhile | not yet run |
| Human vs AI and AI vs AI games finish with a local model and through the Connector | not yet run |
| Save mid-game, load: pieces stay, the AI waits for **Start AI**, no late move lands | not yet run |
| Scripted piece moves do not trigger rejections (EVT-15, probe P10) | not yet run |
| Nothing private in chat, logs or the save | not yet run |
| Pull the network (or block the endpoint) while the AI thinks: after the retries the panel says the service is not answering; reconnect, **Retry AI move**, the game goes on unchanged (#12) | not yet run |
| Stop the Connector mid-game: same message; start it again, **Retry AI move** (#12) | not yet run |
| Save and load (and rewind) while an AI request is in flight: no late move lands, the AI waits for **Start AI** (#12) | not yet run |
| A wrong API key: the panel and host chat say to check the key; nothing is retried; no key text appears anywhere (#12) | not yet run |
| A slow model with a longer host timeout is not cut off at 60 s (#12) | not yet run |

## Adding another game (optional adapter)

First ask whether the game needs an adapter at all: the generic sandbox
plays existing tables without one. Write one only for rule checks, scoring or
automation that is worth the upkeep. If you do:

1. Copy the split: `rules.lua` (pure), `board.lua` (layout), `adapter.lua`
   (contract on `sdk/state`), `tts_board.lua` (TTS side, injected functions).
2. Keep every mutation in one `state:transact` with `expected_revision` and
   `idempotency_key`; return reasons a model can act on.
3. Put only what a seat may see into `observe(seat)` and add a leak test.
4. Give the queue a revision view and a schema; keep model output as data.
5. Use built-in objects or assets you may redistribute; never Workshop assets
   or rulebook text.
6. Add a harness run so complete games play in `make check`.
