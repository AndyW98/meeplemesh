# sdk/connector

**Owns:** the TTS side of the MeepleMesh Connector (#37): finding the
Connector on the host's computer (fixed loopback ports), reading its status
(version, providers, "key configured" flags), asking it to check a key,
listing models and looking up the host's rulebook (#9).

**Does not own:** the Connector program itself (`connector/`, Go), the guided
setup UI (`sdk/ui/connect_flow.lua`), sending chat requests (`sdk/providers`;
the Connector is just another OpenAI-compatible base URL with no key in TTS).

| Module | What | TTS globals |
| --- | --- | --- |
| `client.lua` | Candidate ports, base URLs, `probe`, `check`, `models`, status parsing; Lua-side timeouts, late replies dropped | `WebRequest` (via `sdk/providers/webrequest_transport.lua`), `Wait` (injectable) |
| `rules.lua` | Rulebook lookups for agent prompts (#9): `query_string`, `parse_hits`, `status`, `search`, a memory-only cache and `rules_for_hook` for `sdk/agents/queue.lua`; the Connector's limits are applied again on the TTS side | `WebRequest` (via `sdk/connector/client.lua`), `Wait` (injectable) |

`probe` asks the first port (the last known port, else 47326) twice with a
30 s timeout before it tries any other port, and the other ports with 3 s
each. TTS holds a request to a new address, with no callback, while its
network-access prompt is open, and it asks per host and port (audit WR-22,
#86): moving on after a short timeout opened one prompt per port. A result
with `waiting = true` means the first port never answered (probably the
prompt; shown as "click Allow", #87), `waiting = false` that it answered
(e.g. connection refused). `on_wait(port)` runs once after 5 s without an
answer. Starting a probe abandons the previous one. Unverified in TTS:
whether disposing a request that waits for the prompt and asking the same
address again keeps the prompt or opens a new one.

`rules.lua` asks the Connector for the few rulebook sections that fit a
decision. It asks `GET /meeplemesh/rules/status` and
`GET /meeplemesh/rules/search`, turns the words into a query (ASCII letters
and digits, spaces, `-`, `'` and non-ASCII UTF-8 characters are kept, other
characters become spaces, words are joined with `+`, at most 200 bytes, never
ending in half a character; case is left to the Connector) and keeps the
results of at most 20 lookups in a memory-only cache (oldest evicted, no
expiry; `clear()` empties it): the rulebook text is never saved and never
logged. Failed lookups are not cached. Every
excerpt is cut again on this side (5 hits, 2000 bytes of text each, 6000 bytes
in total, 120-byte heading), with cuts that keep whole characters, and the
text is passed on as untrusted. `rules_for_hook(query_for)` returns a
`rules_for` function for the agent queue: it answers from the cache when it
can, and on a miss starts one background search (one per query at a time)
whose result the next prompt asking for the same words can use; the cache is
keyed by the query string, not by the decision kind. The hook never raises.
`status` and `search` call back with `{ ok = true, ... }` or
`{ ok = false, reason }`, where `reason` is `no_rulebook` or `bad_query` (read
from the Connector's `error.code`, never `error.type`), `connector_error` (any
other code), `timeout`, `unreachable` or `malformed`. Choosing which rules to
look up is the game adapter's job.

Nothing secret passes through this module: the Connector never returns a key.
Plain-HTTP requests to `127.0.0.1` are **untested in TTS** (audit D9, probe
P04). See [docs/developer/connector.md](../../docs/developer/connector.md).
