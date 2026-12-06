# sdk/connector

**Owns:** the TTS side of the MeepleMesh Connector (#37): finding the
Connector on the host's computer (fixed loopback ports), reading its status
(version, providers, "key configured" flags), asking it to check a key and
listing models.

**Does not own:** the Connector program itself (`connector/`, Go), the guided
setup UI (`sdk/ui/connect_flow.lua`), sending chat requests (`sdk/providers`;
the Connector is just another OpenAI-compatible base URL with no key in TTS).

| Module | What | TTS globals |
| --- | --- | --- |
| `client.lua` | Candidate ports, base URLs, `probe`, `check`, `models`, status parsing; Lua-side timeouts, late replies dropped | `WebRequest` (via `sdk/providers/webrequest_transport.lua`), `Wait` (injectable) |

Nothing secret passes through this module: the Connector never returns a key.
Plain-HTTP requests to `127.0.0.1` are **untested in TTS** (audit D9, probe
P04). See [docs/developer/connector.md](../../docs/developer/connector.md).
