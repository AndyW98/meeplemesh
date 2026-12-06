# tests/stubs/ (MOCKS)

**Everything in this directory is a mock of the Tabletop Simulator API, not
the real thing.** Tests that run against these stubs are reported as
**mocked**. They prove our Lua logic, not TTS behaviour; anything that depends
on real TTS behaviour still needs an in-game check (see
`docs/developer/tts-api-audit.md` and `tools/probes/`).

| File | Stubs | Imitates (audit IDs) |
| --- | --- | --- |
| `tts.lua` | `print`, `log`, `printToAll`, `printToColor`, `broadcastToAll`, `broadcastToColor` (captured) | UI-8, UI-9 |
| `tts.lua` | `Wait.time/frames/condition/stop/stopAll` with a fake clock (`env.wait:advance(s)`) | documented Wait API |
| `tts_ui.lua` | `UI.setAttribute/getAttribute/setValue/getValue` (recorded), `Player.getPlayers()` (`env.players`), minimal `JSON` (only if no `JSON` global exists; sorts keys, unlike TTS) | UI-6, LUA-11 |
| `tts.lua` | `WebRequest.custom/get/post` that only records requests; tests complete them with `env:respond(i, {...})` (set `response_headers` for `getResponseHeader`) | WR-1..WR-7, WR-11 |
| `tts.lua` | `JSON.encode/decode` (pure-Lua codec) | LUA-11 |

The `JSON` stub may differ from TTS's `JSON` in ways not yet probed (P01):
it sorts object keys, encodes `{}` as `{}`, decodes `null` to nil and raises
on malformed input. SDK code must not depend on any of these; it goes through
`sdk/providers/codec.lua`, which tolerates either errors or nil results.

`sdk/providers/mock_transport.lua` is a second, SDK-level mock (a scripted
inference transport); it is labelled `MOCK` and documented in
`sdk/providers/README.md`.
