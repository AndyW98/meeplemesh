# sdk/agents

**Owns:** isolated per-seat agent sessions, the decision queue, timeouts,
retries, cancellation, pause/resume, bounded memory and provider routing.
Prompts are built only from `observe(seat)`; no API passes full state through.

**Does not own:** HTTP transport (`sdk/providers`), game rules (adapters),
prompt construction and isolation (`sdk/security/observation.lua`).

Status: implemented by #5; unit tests are **mocked**. Nothing here has run in
TTS yet. See [docs/developer/agents.md](../../docs/developer/agents.md) for
the contract, what is verified and the `mod/global.lua` wiring.

## Adapter contract (optional features, issue #64)

The queue needs only two adapter functions:

* `observe(seat)` (required): the seat's private view, plain data.
* `apply(envelope)` (required): carry out the action; return `false` or raise
  to hand the decision to a human.
* `legalActions(seat)` (optional): a list of legal actions shown in the prompt.
  Without it the prompt says actions are not pre-checked.
* `validate(seat, envelope, revision)` (optional): `true`, or `false` plus a
  reason (fed back to that seat only). Without it, model and human actions are
  checked only against the seat's action schema (`sdk/providers/schema`,
  re-checked by the queue) and the revision/idempotency guards, then applied
  and recorded. Illegal moves are for the humans at the table to dispute.

The tic-tac-toe adapter implements all four; the generic sandbox adapter
(`sdk/sandbox/adapter.lua`) implements only `observe` and `apply`.

| File | Role |
| --- | --- |
| `queue.lua` | Decision queue: FIFO + priority lane, request tags, timeouts, retries, human hand-off, controls, save/restore |
| `session.lua` | Per-seat configuration, pause state, bounded memory of own actions |
| `log.lua` | Per-seat redacted log; `printToColor`/host `print` sinks only (D14) |
