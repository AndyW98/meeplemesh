# sdk/state

**Owns:** canonical game entities, state revisions, the event log,
transactions, seeded RNG and snapshots (serialize/restore). The authoritative
state lives in host Lua; board objects are only a projection of it.

**Does not own:** game rules (adapters), board objects (`sdk/board`),
persistence of secrets (never).

Status: empty. Planned from iteration 2 (#6). #5 uses a minimal revision stub
until then.
