# sdk/security

**Owns:** seat-scoped observations and permissions, redaction helpers, and the
secret-handling rules from the TTS API audit (section 6): keys are never
written to saves, logs, chat or source. No arbitrary Lua execution.

**Does not own:** UI widgets (`sdk/ui`), HTTP (`sdk/providers`).

Status: empty. Helpers are added by #3, #4 and #5 as they need them.
