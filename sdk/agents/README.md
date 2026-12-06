# sdk/agents

**Owns:** isolated per-seat agent sessions, the decision queue, timeouts,
retries, cancellation, pause/resume, bounded memory and provider routing.
Prompts are built only from `observe(seat)`; no API passes full state through.

**Does not own:** HTTP transport (`sdk/providers`), game rules (adapters),
prompt construction and isolation (`sdk/security/observation.lua`).

Status: implemented by #5; unit tests are **mocked**. Nothing here has run in
TTS yet. See [docs/developer/agents.md](../../docs/developer/agents.md) for
the contract, what is verified and the `mod/global.lua` wiring.

| File | Role |
| --- | --- |
| `queue.lua` | Decision queue: FIFO + priority lane, request tags, timeouts, retries, human hand-off, controls, save/restore |
| `session.lua` | Per-seat configuration, pause state, bounded memory of own actions |
| `log.lua` | Per-seat redacted log; `printToColor`/host `print` sinks only (D14) |
