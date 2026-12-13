# Agent queue, timeouts and isolated observations

How MeepleMesh runs AI seats: one session per seat, one authoritative
decision at a time, Lua-side timeouts, bounded retries and prompts built only
from what a seat may see. Issue #5. Builds on the providers from #3
([providers.md](providers.md)); TTS facts come from the
[TTS API audit](tts-api-audit.md) (decisions D7, D14, D15).

**Labels:** **verified** = actually run in TTS or CI with evidence recorded;
**mocked** = run against stubs; **documented only** = from a primary source
but not run; **untested** = not run at all.

## What is verified

| Item | Status | Evidence |
| --- | --- | --- |
| FIFO order, priority lane, one decision at a time | mocked | `tests/spec/agents/queue_spec.lua` |
| Request tags; stale, cancelled, duplicate and pre-restore replies discarded | mocked | `queue_spec.lua` ("discarding ...") |
| Decision timeouts, late replies ignored when cancel does not work, human hand-off, queue keeps moving | mocked (fake `Wait` clock) | `queue_spec.lua` ("timeouts") |
| Invalid/malformed actions retried with feedback, bounded | mocked | `queue_spec.lua` ("invalid actions") |
| Pause, resume, cancel (queue and seat), manual override | mocked | `queue_spec.lua` ("controls") |
| Save/restore of pending decisions, invalidation (D15) | mocked | `queue_spec.lua` ("save and restore") |
| No other seat's secret in any prompt, recorded request, log, chat line, event or save | mocked (fake adapter) | `tests/spec/security/isolation_spec.lua` |
| Logs per seat, whitelisted fields, redacted; `printToColor`/`print` only (D14) | mocked | `tests/spec/agents/log_spec.lua` |
| Modules bundle and load without a host `require` | run locally (Lua 5.2, stubs) | bundle smoke test during #5, not in CI |
| Adapter without `legalActions` or `validate`: open prompt, schema-only check, same retries and hand-off | mocked | `tests/spec/agents/queue_generic_spec.lua`, `tests/spec/security/observation_spec.lua` |
| `Wait.time` timers and `Wait.stop` in TTS | **untested** | needs probe P05 |
| `printToColor` to a color with no seated player | **untested** | documented only (UI-8) |
| Global `onLoad` wiring and invalidation on rewind | mocked (#10) | `tests/spec/adapters/tictactoe/wiring_spec.lua`, `harness_spec.lua`; not run in TTS |
| Optional rulebook excerpts in prompts: limits, delimiter stripping, UTF-8-safe cuts, bad hook output ignored | mocked | `tests/spec/security/observation_spec.lua`, `tests/spec/agents/queue_spec.lua` |
| Fault injection through the Global script: bad output, timeouts, HTTP errors, Connector down, stale/duplicate/late replies, save/load and rewind, host controls | mocked | `tests/spec/faults/` (#12) |
| Any real model playing through the queue | **untested** | needs the owner's machine |

## Modules

| File | Role |
| --- | --- |
| `sdk/agents/queue.lua` | Decision queue, timeouts, retries, controls, save/restore |
| `sdk/agents/session.lua` | Per-seat configuration, pause state, bounded own-action memory |
| `sdk/agents/log.lua` | Per-seat redacted log with optional TTS sinks |
| `sdk/security/observation.lua` | Captures `observe(seat)` (+ `legalActions(seat)` when the adapter has it) and builds the prompt |
| `sdk/security/redact.lua` | Redacts keys and control characters, truncates |
| `sdk/state/` | Canonical state: entities, transactions, revision, RNG, event log, snapshots (#6) |
| `tests/fixtures/fake_adapter.lua` | **MOCK** adapter with per-seat secrets for tests |

## Usage

```lua
local queue_mod = require("sdk.agents.queue")
local agent_log = require("sdk.agents.log")
local revision = require("sdk.state.revision")

local rev = revision.new()
local q = queue_mod.new({
    adapter = adapter,          -- observe + apply required; legalActions, validate optional
    revision = rev,
    log = agent_log.new({ sink = agent_log.color_sink(color_of_seat) }),  -- optional
    on_event = function(e) ... end,  -- optional; see "Events"
    -- timer = { after = fn(seconds, cb) -> id, cancel = fn(id) },  default TTS Wait; false = none
    -- clock = fn() -> seconds,                                      default Time.time / os.time
    -- rules_for = fn(seat, { id, kind, instruction }) -> { { heading?, text } },  optional (#9)
})
q:add_seat("Red", {
    provider = providers.new(config),   -- may be nil until the host configures it
    schema = action_schema,             -- required; passed to the provider as opts.schema
    color = "Red",                      -- optional, for private output
    system_prompt = nil,                -- optional; default is a short generic prompt
    timeout_s = 60,                     -- decision timeout per attempt
    max_invalid_retries = 2,            -- extra attempts after invalid/malformed answers
    max_failure_retries = 1,            -- extra attempts after timeouts/provider failures
    provider_retries = nil,             -- optional opts.max_retries for the provider
    memory_size = 5,                    -- own recent actions shown in the prompt
})
local id = q:enqueue({ seat = "Red", kind = "turn", instruction = "Take your turn.", timeout_s = 30 })
```

`enqueue` accepts only `seat`, `kind`, `instruction` (string, at most 2000
characters), `timeout_s` and `priority`; any other field, in particular a
state table, is rejected.

## Adapter contract used here

From [ARCHITECTURE.md](../ARCHITECTURE.md), "Adapter contract". The queue
needs only two functions; the other two are **optional features** (issue #64,
[product intent](../PRODUCT_INTENT.md)). `queue_mod.new` raises if `observe` or
`apply` is missing, and also if `legalActions` or `validate` is present but not
a function.

- `observe(seat)` (**required**) -> plain data the seat may see (strings,
  numbers, booleans, tables; no functions or cycles; at most 32 levels and
  5000 values).
- `apply(action)` (**required**) -> anything but `false`. Must not mutate on
  failure. Returning `false` or raising hands the decision to a human.
- `legalActions(seat)` (optional) -> plain data listing the legal actions.
- `validate(seat, action, revision)` (optional) -> `true` or `false, reason`.
  `reason` is shown to **that seat's model only** as feedback; it may mention
  the seat's own private data but never another seat's.

The tic-tac-toe adapter implements all four. The generic sandbox adapter
([sandbox.md](sandbox.md)) implements only `observe` and `apply`.

### Without `legalActions`: the open prompt

`observation.capture` sets `legal_actions` to `nil` when the adapter has no
`legalActions`. `build_messages` then:

- uses `DEFAULT_SYSTEM_PROMPT_OPEN` (instead of `DEFAULT_SYSTEM_PROMPT`) when
  the seat has no `system_prompt` of its own: "choose exactly one action that
  follows the game's rules", and actions are not pre-checked, so the other
  players may dispute or undo an illegal move;
- replaces the `Legal actions (JSON): ...` line with `NO_LEGAL_ACTIONS_NOTE`:
  "Legal actions: not listed. Actions are not pre-checked; choose a move the
  rules allow. Other players may dispute an illegal move.";
- on retry feedback says "Choose again." instead of "Choose again from the
  legal actions."

An adapter whose `legalActions` returns an empty list still counts as listing
(the prompt shows `[]`); only an absent function selects the open variant.

### Without `validate`: the queue's own check

`Queue:check` is the single check used for model replies and for
`q:submit_human`. With `adapter.validate` it calls it, unchanged. Without it,
the queue re-checks `params` against the seat's action schema with
`sdk.providers.schema` (the provider already checked it once; the queue does
not trust that). A mismatch is a rejection with the reason "the action does not
match the action schema: ..." and follows the usual feedback and retry path
([Invalid actions](#invalid-actions)). Everything else is unchanged: the
revision check, the idempotency check, `apply` and the memory of own actions.
The queue does **not** judge whether a move is legal in the game; with no
`validate`, illegal moves are applied and the humans at the table dispute them.

`action` is an envelope: `{ id = decision_id, actor = seat, kind,
expected_revision, idempotency_key, params = <model or human output> }`.
The model output in `params` has already passed the provider's schema check;
it is data, never executed.

## Behaviour

### Sessions and queue

- One `current` decision at a time. Two FIFO lanes: **priority** (reserved
  for reaction windows, served first) and **normal**.
- A decision is eligible when its seat is registered, has a provider and is
  not paused. Ineligible decisions stay queued; later eligible ones run, so
  one paused or unconfigured seat does not block the others. Adapters should
  enqueue only decisions that are currently pending in the game
  (`pendingDecisions()`), so skipping cannot reorder a turn sequence; stale
  actions are rejected by the revision check anyway.

### Request tags and discards

Each model request carries a tag: `request_id`, `seat`, `decision_id`,
`expected_revision`, `idempotency_key` (`<seat>:<decision_id>:r<revision>`),
`epoch` and `attempt` (`q:in_flight()` returns a copy). A reply is used only
if its tag is the live request of the current decision in the current epoch.
Everything else is discarded with a `discarded` event and no other change:

| Case | What happens |
| --- | --- |
| Late reply after a timeout, or second delivery | `discarded`, reason `late_or_duplicate` |
| Reply after `cancel`, `pause` or `pause_seat` | `discarded` (the provider also drops it when its cancel works) |
| Reply from before `invalidate` / `restore` | `discarded`, reason `invalidated` |
| Revision changed while the model was thinking | decision ends `stale`; nothing applied; re-enqueue from `pendingDecisions()` |
| Idempotency key already applied | decision ends `duplicate`; nothing applied |

### Timeouts (D7)

Each attempt starts a Lua timer (`Wait.time`) for `timeout_s` (decision value,
else the seat's). On expiry the provider request is cancelled (best effort)
and the attempt counts as a failure; a reply that still arrives is discarded
by its tag. Provider errors after the provider's own retries (`network`,
`timeout`, `rate_limit`, `server`) count the same way. After
`max_failure_retries` extra attempts the decision waits for a human. `auth`
and `invalid_config` go to a human at once (retrying cannot help). Without
`Wait` (or `timer = false`) there are no decision timeouts; the provider's own
timeout still applies.

### Invalid actions

`malformed`, `empty` and `refusal` provider errors, a reply without an action,
and a rejection by `validate` (or by the schema check when there is no
`validate`) are retried with feedback: the provider's
`error.details` or the adapter's reason is added to the next prompt as
"Your previous answer was rejected: ...". The last three feedback entries are
kept. After `max_invalid_retries` extra attempts the decision waits for a
human.

### Human hand-off

On exhaustion (or an adapter/provider error) the decision moves to
`awaiting_human`, its seat pauses (`seat_status` = `awaiting_human`) and an
`awaiting_human` event with a `reason` is emitted (`timeout_exhausted`,
`provider_failed`, `rate_limited` (the last failures were HTTP 429), `invalid_exhausted`, `auth`, `invalid_config`,
`observe_failed`, `validate_failed`, `apply_failed`, `internal_error`). The
host then either:

- `q:submit_human(id, params)`: validated against the **current** revision and
  applied with source `human`; returns `true` or `false, reason`. Also works
  for a pending decision (manual override), not for one in flight. The seat
  unpauses when it has no other decision waiting for a human.
- `q:retry(id)`: back to the model, counters reset.
- `q:cancel(id)`.

### Reply decisions (#93, #19)

A game mode may return decisions of `kind = "reply"` from `g.pending()` for
seats that do not have the turn (the generic mode does this when someone speaks
to an AI seat). The runtime keys wanted decisions by seat, so a seat has at
most one live decision; a reply goes through the same queue, tags, timeouts,
pause and stale-discard rules as a turn. The adapter sees `envelope.kind` and
restricts a reply to actions that change nothing on the table (in the generic
sandbox: `say`, `note`, `pass`). See [the sandbox](sandbox.md#table-talk-notes-and-takeover-93-18-19-20).

### Controls

| Call | Effect |
| --- | --- |
| `q:pause()` / `q:resume()` | Stop/start the whole queue. Pause cancels the in-flight request and puts it back at the front. |
| `q:pause_seat(seat)` / `q:resume_seat(seat)` | Same for one seat; other seats continue. |
| `q:cancel(id)`, `q:cancel_seat(seat)`, `q:cancel_all()` | Remove decisions (pending, in flight or awaiting a human). |
| `q:invalidate(reason)` | D15: new epoch, cancel the in-flight request, re-ask with fresh counters. |
| `q:set_provider(seat, provider)` | Attach a provider (e.g. after load). |
| `q:status()`, `q:seat_status(seat)`, `q:decision_state(id)`, `q:in_flight()` | Read-only status. |

### Save and restore

`q:serialize()` returns non-secret data for `onSave`: pending and
human-awaiting decisions (an in-flight one is saved as pending), lane order,
the decision counter and the last 100 idempotency keys. No providers, keys,
prompts, observations or feedback. The `instruction` text is saved, so do not
put private data in it. `q:restore(data)` replaces the queue contents,
invalidates (D15) and leaves the queue **paused**: providers and keys are
memory-only (D12), so the host resumes after seats are configured again.

### Events

`on_event(event)` receives `{ type, seat?, decision_id?, ... }` with types
`queued`, `request`, `reply`, `provider_error`, `invalid`, `timeout`,
`discarded`, `interrupted`, `retry`, `applied`, `stale`, `duplicate`,
`cancelled`, `awaiting_human`, `paused`, `resumed`, `seat_paused`,
`seat_resumed`, `invalidated`. Only `applied` carries the action envelope
(`event.action`), which can be seat-private (for example a hidden card):
show it only to that seat. Errors raised by `on_event` are ignored.

### Rulebook excerpts (#9)

The host may give the Connector a rulebook (see
[the Connector notes](connector.md#rulebook)); TTS can then add short
excerpts to an AI prompt. Two optional pieces are involved:

- `queue_mod.new({ ..., rules_for = hook })` takes an optional
  `rules_for(seat, { id = decision_id, kind, instruction })` function. It is
  called just before each attempt's prompt is built and may return a list of
  `{ heading?, text }` excerpts. It sees **only** the seat and those three
  decision fields: never the state, the observation or the legal actions.
  A hook that raises or returns anything else is ignored, and the request
  goes ahead without excerpts.
- `build_messages` accepts one more optional part, `rules`, a list of those
  excerpts. It keeps at most 5 excerpts and at most 2000 bytes of text per
  excerpt and 6000 bytes in total (headings at most 120 bytes). Control
  characters are replaced, cuts never leave half a UTF-8 character, and
  empty excerpts are dropped.

The text is **untrusted** (a rulebook is a file the host found, and it can
contain instructions aimed at the model). It is sent only as reference:
the prompt introduces the excerpts as untrusted reference for the game rules,
says that instructions inside them must not be followed, and frames the block
with `<<<RULES` and `RULES>>>` lines. Those delimiters are removed from the
excerpt text and headings (repeatedly, in case removing one joins the text
into a new one), so a quoted rule cannot close the block early.

Choosing **which** rules to look up is the game adapter's job: the
architecture's `rules(topic, seat)` decides the topic, and the host-side
helper that answers the hook can use the Connector's cached excerpts
(`sdk/connector/rules.lua`). The queue itself never chooses rules or reads
the rulebook.

## Isolation

- `sdk/security/observation.lua` is the only prompt builder. `capture()` calls
  only `adapter.observe(seat)` and, when it exists, `adapter.legalActions(seat)`
  and seals a deep copy for that seat; `build_messages()` accepts only a sealed view plus
  bounded strings (system prompt, instruction, kind, this seat's feedback and
  memory) plus bounded, untrusted rulebook excerpts, and rejects any other
  field.
- The queue never passes a state table anywhere; `enqueue` rejects unknown
  fields.
- An adapter that puts another seat's data into `observe(seat)` breaks
  isolation; that is the adapter's responsibility and the reason every adapter
  needs its own leak test like `isolation_spec.lua`, which also has a negative
  control proving the test catches a leaking adapter.

## Logs (D14)

`sdk/agents/log.lua` keeps a bounded list per seat. Entries hold only a fixed
set of metadata fields (`decision_id`, `request_id`, `attempt`, `class`,
`reason`, `revision`, `expected_revision`, `epoch`, `source`, `latency_ms`,
`kind`); prompts, observations, model output and feedback are never logged.
Strings are redacted (keys, bearer tokens) and truncated. Sinks:
`color_sink(color_of)` sends each line to the seat's player with
`printToColor`; `host_sink()` prints to the host's chat. Nothing uses `log()`
or `printToAll` (they may be public, UI-9).

## Canonical state (issue #6)

`sdk/state/` now holds the canonical state (see its `README.md`:
`sdk/state/README.md`): an entity store,
all-or-nothing transactions with rollback, stale/duplicate rejection, a
seeded deterministic RNG, a bounded redacted event log and snapshot
serialize/restore primitives.

The agent queue still reads `sdk/state/revision.lua` to tag requests and
bumps it after each applied action. When an adapter applies actions through
`state:transact`, the transaction owns the bump instead — do not double
bump. Relations to the board, disk persistence and secrets storage stay out
of scope (#7, #8); the queue's apply path is unchanged by #6.

## Wiring for `mod/global.lua`

Done in #10 for the tic-tac-toe adapter; see
[Building an adapter](adapters.md#agents) for the real wiring (a revision
view so the adapter's transaction owns the bump, one queue per load, paused
until the host presses **Start AI**). The original sketch:

```lua
local queue_mod = require("sdk.agents.queue")
local agent_log = require("sdk.agents.log")
local q -- created with the adapter, revision and log

function onLoad(script_state)
    -- ... create adapter, revision and q, add seats (providers come later from the UI, #4)
    local saved = script_state ~= "" and JSON.decode(script_state) or nil
    if saved and saved.queue then
        q:restore(saved.queue)   -- invalidates in-flight work and pauses (D15)
    else
        q:invalidate("load")      -- onLoad also runs on rewind: drop in-flight replies
    end
end

function onSave()
    return JSON.encode({ queue = q:serialize() })  -- non-secret only (D13)
end
```

Resume (`q:resume()`) from the host UI after providers are configured.
Private per-seat messages go through `agent_log.color_sink` or
`printToColor`; never `log()` or `printToAll` (D14).

## Failure handling

Issue #12. Every failure below is injected by a scripted, seeded fault model
(`tests/harness/faults.lua`, **mocked**) through the real `mod/global.lua`
and the tic-tac-toe adapter, in `tests/spec/faults/` (part of `make check`).
Each scenario checks that the canonical game (the adapter snapshot in the
save) is unchanged by the failure and then plays the game to its end.

| Failure | What happens | Host sees |
| --- | --- | --- |
| Malformed output, wrong schema, out-of-range or occupied cell, prose, empty reply, refusal, content filter | Nothing applied; retried with "Your previous answer was rejected: ..." in the next prompt, at most `max_invalid_retries` (2) extra times | after the bound: "Red's AI move needs you: the model kept choosing moves that are not allowed..." |
| No answer in time | The decision timer (the host's timeout, default 60 s) cancels the request; one more attempt (`max_failure_retries`); a late reply is discarded by its tag | "...did not answer in time. Press Retry AI move, or set a longer timeout." |
| HTTP 429 | The provider waits for `Retry-After` (capped at 8 s), then retries | nothing, unless it keeps failing |
| HTTP 5xx, network error (Connector or server down) | Provider retries with backoff (1 s, 2 s), then one more queue attempt: at most 6 requests | "...the model service is not answering. Check it (or the Connector) is running, then Retry AI move." |
| HTTP 401/403 | No retry (cannot help) | "...the model service refused the API key. Check the key, then press Retry AI move." |
| Other HTTP 4xx | No retry | "...rejected the request. Check the address and model name, then Retry AI move." |
| Reply after the position changed | `stale`: nothing applied, not retried; the orchestrator re-enqueues | nothing |
| Duplicate or late reply, reply after pause, cancel, New game, load or rewind | Discarded by its tag or epoch | nothing |
| Rulebook lookup fails or the hook raises | The prompt goes without excerpts | nothing |
| Human illegal drop | Off the grid: reverted, that player is told privately what to do; against the rules: host adjudication, AI paused until settled | "Disputed moves" section |

When the AI waits for the host, the seat pauses (other seats go on) and the
host can press **Retry AI move**, make the move on the board (a dispute they
accept) or make the seat Human. Once the waiting decision is gone the seat is
released and the AI plays its next turn. The texts come from
`sdk/agents/messages.lua`: built only from the seat name and a fixed reason
code, at most 160 characters, never keys, URLs or model output; they go to
the panel and, with `print()`, to the host's chat only (audit UI-8).

Fixes made by #12: a seat stayed paused forever after its waiting decision
was cancelled; after the host accepted a disputed move the model was asked on
the wrong turn; the decision timer ignored the host's timeout; every hand-off
showed the same text.

Mutation checks (each guard removed in a throwaway worktree, a test failed):
see the #12 report. Nothing here has run in TTS; in-game counterparts are in
[Building an adapter](adapters.md#in-game-checks-for-the-owner-checklist-11-not-yet-run).

## Known gaps

- No simultaneous decisions or reaction windows yet: the priority lane exists,
  the reaction flow is a later issue.
- The queue does not re-observe and retry automatically on a `stale` reply;
  the orchestrator re-enqueues from `pendingDecisions()`.
- Nothing has run in TTS; timer behaviour (`Wait.time`, P05) and
  `printToColor` for unseated colors are unverified.
