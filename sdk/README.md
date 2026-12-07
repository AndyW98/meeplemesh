# sdk/

The game-independent MeepleMesh SDK. Nothing in `sdk/` may know about a
specific game: no faction names, board layouts or rules, and no `require` of
anything under `adapters/`. Game knowledge lives in `adapters/` (see
`docs/ARCHITECTURE.md`, "Adapter contract"). A test
(`tests/tools/test_layout.py`) fails if `sdk/` references `adapters`.

Modules are plain Lua 5.2 files (the dialect TTS runs, audit decision D2).
Each module returns a table and loads its dependencies with
`require("sdk.<module>")` using a string literal. TTS has no runtime `require`
(audit D1), so the build bundles every module into one script; see
[docs/developer/building.md](../docs/developer/building.md).

| Path | Owns | Issue |
| --- | --- | --- |
| `version.lua` | Build version and release channel, injected by the build | #2 |
| `state/` | Canonical entities, revisions, event log, transactions, RNG, snapshots | #6 |
| `agents/` | Seat sessions, decision queue, timeouts, retries, cancellation | #5 |
| `providers/` | Inference providers (OpenAI-compatible first) and transports | #3 |
| `ui/` | Host configuration and per-seat model UI | #4 |
| `board/` | GUID-to-entity mapping, reconciliation, animations, human action capture | later |
| `security/` | Seat-scoped observations, permissions, secret handling | #3, #4, #5 |
| `sandbox/` | Generic mode: table reader, object descriptors, stable handles, per-seat observations (no rules engine needed) | #14, #15 |
