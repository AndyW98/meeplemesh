# Architecture and product design

Read [product intent and invariants](PRODUCT_INTENT.md) first; this page describes how the code
implements them.

## Decisions

- **The existing mod owns the physical table.** For an existing Workshop mod, the objects on the
  table, and the mod's own scripts, are the source of truth. MeepleMesh reads them; it does not keep
  a parallel copy of the game. For a game MeepleMesh builds itself (the optional tic-tac-toe
  reference), its adapter may keep authoritative state and project it onto the board.
- **Rules are context for the model.** Rulebooks and player guidance go into the prompt as bounded,
  untrusted excerpts. No game needs a rules engine to be played.
- **Illegal moves are disputed, not prevented.** Structural checks (the object exists, belongs to
  no other seat's hand, the target exists) are enforced. Game legality is judged by people through
  disputes and host adjudication.
- **Inference over HTTP** via TTS `WebRequest`, directly to local servers or through the optional
  MeepleMesh Connector, which keeps cloud keys out of TTS. No external game server; native MCP is a
  development option only.
- **Install alongside existing mods.** MeepleMesh currently installs as the Global script. Running
  it from an object script next to a mod's own Global script is iteration 4 work (#66).

## Generic core (always on)

```
TTS table (existing mod)
  -> reader       live objects -> plain records (name, description, tags, type, face-down,
                  stack count, zones, hand owner, buttons); every TTS call guarded
  -> describe     records -> text descriptors + stable handles (cat_warrior_3), locations in words
  -> observe      per-seat view: public objects, own hand, others' hands/decks as counts only
  -> observation  leak checks, rulebook excerpts, prompt framing (untrusted content delimited)
  -> provider     model returns a structured action (JSON), never code
  -> actions      generic physical action -> structural checks -> move/flip/draw/... on the table
  -> disputes     any player objects -> host accepts or reverts
```

## Modules

- `sdk/sandbox` (iteration 4): the generic reader, descriptors, handles, seat observations and
  physical actions. It contains no game names and needs no mapping.
- `sdk/agents`: isolated seat sessions, decision queue, timeouts, retries, cancellation, provider
  routing, player-facing messages.
- `sdk/providers`: OpenAI-compatible chat completions (local, custom, OpenRouter and others through
  the Connector); structured-output validation.
- `sdk/security`: seat-scoped observations and leak checks; no execution of model output; rulebook
  and chat text treated as untrusted; secrets never in saves, logs or source.
- `sdk/state`: MeepleMesh's bookkeeping. It holds revisions, idempotency, transactions, the event
  log, RNG and snapshots for MeepleMesh's own decisions and disputes. An optional adapter may also
  use it for game state.
- `sdk/board`: GUID registry, suppression of MeepleMesh's own moves, human-move capture and
  reconciliation, disputed-move queue.
- `sdk/ui`, `sdk/updates`: host panel, per-seat setup, connection guide, update notices.
- `sdk/connector`: TTS client for the Connector, including rulebook lookups.
- `connector/` (Go): optional local credential proxy and rulebook search.
- `adapters/` (optional): game-specific enhancements. `adapters/tictactoe` is the reference example.
  Optional mapping files (#61) also live outside the core.

## Seat interface (generic mode)

The decision queue drives an **adapter-shaped interface**. In generic mode `sdk/sandbox` provides
it with no game knowledge:

| Function | Required | Generic mode | Optional adapter may add |
| --- | --- | --- | --- |
| `observe(seat)` | yes | seat-scoped table view | richer game summary |
| `apply(action)` | yes | carry out a generic physical action | game-specific effects |
| `legalActions(seat)` | **no** | absent: the prompt says actions are not pre-checked | a list of legal moves |
| `validate(seat, action, revision)` | **no** | structural checks only | full rule validation |
| `victory()`, `pendingDecisions()`, `rules(topic, seat)` | **no** | absent | game logic |
| `serialize()`, `restore()` | recommended | MeepleMesh bookkeeping and handles | game state |
| `interpret(proposal)` (board) | **no** | human moves are recorded as facts | turn a drop into a game action |

Actions carry an actor, a stable id, parameters by **handle** and the expected revision. Stale and
duplicate decisions are rejected without effect, and replies that arrive after a load are dropped.
Model output is parsed as data and never executed.

## Compatibility tiers

1. **Generic sandbox (baseline, required):** rulebook plus runtime metadata, generic actions,
   human disputes. No adapter, no mapping, no vision.
2. **Enhanced (optional):** per-mod mapping and labels (#61), scripted controls the host allows,
   vision-assisted labelling during setup.
3. **Adapter (optional):** game-specific validation, scoring or automation, as in the tic-tac-toe
   reference. Never claim complete rules support without tests.

## Evaluation games

Tic-tac-toe is an optional reference adapter. Root (iteration 4) is the first compatibility test,
and TI4 (iteration 6) the complexity and scalability test, of the **same** generic system. Neither
is a rules implementation. Other candidates for later evaluation: Catan, Dune Imperium, Scythe,
Diplomacy, Terraforming Mars, Wingspan, Hanabi.

## Agent lifecycle

Observe → plan → structured action → (optional validate) → carry out → announce → next decision.
Players may dispute any move. Invalid *output* (wrong schema, unknown handle) is retried with
feedback within a bound; on exhaustion the seat pauses for the host. Pending decisions are saved,
and in-flight requests are invalidated on restore. Persist summaries and histories, never
credentials.

## UX

Host configuration panel with endpoint, model, Connector, per-seat assignments, budgets and
connection test. Status, pause and retry; disputed moves; public chat announcements of AI moves.
Later: takeover, spectator and replay (iteration 5). Humans play on the existing 3D board.

## Security and limits

- The host is trusted. TTS save files and host scripts are not a security boundary against a
  malicious host.
- Other scripts in the same game (for example a Workshop mod's) are **not** trusted; see the
  credential audit (#65, `docs/developer/security-audit.md`).
- Enforce information isolation when requests are built; filter AI chat output for other seats'
  private data.
- No secrets in the repository, saves or logs.
- Rulebooks and assets remain user-provided or licensed; no Workshop asset is redistributed;
  audit licences before any integration.
- Benchmark local inference latency rather than promising performance.

## Version and update discovery

The installed build version and channel are embedded. Settings show the installed version, the last
check and the GitHub (and, if configured, Workshop) update status. Public release metadata is
checked on load, with caching, opt-out and manual refresh. Notices are non-intrusive and link to
the release; MeepleMesh never replaces an active save or runs downloaded scripts. Network failures
never interrupt play. See #33 and the release pipeline (#32).
