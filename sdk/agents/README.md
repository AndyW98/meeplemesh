# sdk/agents

**Owns:** isolated per-seat agent sessions, the decision queue, timeouts,
retries, cancellation, pause/resume, bounded memory and provider routing.
Prompts are built only from `observe(seat)`; no API passes full state through.

**Does not own:** HTTP transport (`sdk/providers`), game rules (adapters).

Status: empty. Implemented by #5.
