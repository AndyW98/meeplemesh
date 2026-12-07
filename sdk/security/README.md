# sdk/security

**Owns:** seat-scoped observations and permissions, redaction helpers, and the
secret-handling rules from the TTS API audit (section 6): keys are never
written to saves, logs, chat or source. No arbitrary Lua execution.

**Does not own:** UI widgets (`sdk/ui`), HTTP (`sdk/providers`).

Status: helpers are added by #3, #4 and #5 as they need them. Unit tests are
**mocked**.

| File | Role | Issue |
| --- | --- | --- |
| `observation.lua` | Seat-isolated capture of `observe(seat)` + optional `legalActions(seat)` (without it the prompt says actions are not pre-checked); the only agent prompt builder | #5, #64 |
| `redact.lua` | Redact keys/control characters and truncate text for logs and feedback | #5 |

See [docs/developer/agents.md](../../docs/developer/agents.md#isolation).
