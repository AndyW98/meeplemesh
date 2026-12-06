# Inference providers

How MeepleMesh talks to language-model endpoints from Tabletop Simulator (TTS).
Issue #3. The module contract (functions, result tables, error classes, mock
transport) is in [`sdk/providers/README.md`](https://github.com/AndyW98/meeplemesh/blob/main/sdk/providers/README.md);
this page covers endpoints, verification status and the manual live check.

**Labels:** **verified** = actually run in TTS or CI with evidence recorded;
**mocked** = run against stubs; **documented only** = from a primary source
but not run; **untested** = not run at all.

## What is verified

| Item | Status | Evidence |
| --- | --- | --- |
| Request building, response parsing, structured output, schema validation | mocked | `tests/spec/providers/*_spec.lua` (busted, Lua 5.2) |
| Every error class, retry/backoff limits, timeouts, stale/duplicate discard, cancel | mocked | `tests/spec/providers/providers_spec.lua` |
| Key never in errors, results, logs/chat, `onSave`-able settings or recorded requests | mocked | `providers_spec.lua`, "secrets never leak" |
| Default transport maps onto `WebRequest.custom` (D6) | mocked (WebRequest stub) | `providers_spec.lua`, "default WebRequest transport" |
| Bundled providers load without a host `require` | run locally (Lua 5.2, stubs) | bundle smoke test during #3, not in CI |
| `WebRequest.custom` with JSON body and `Authorization` header in TTS | **untested** | needs probe P04 |
| Lua-side timeout plus `dispose()` in TTS (D7) | **untested** | needs probe P05 |
| TTS `JSON.encode/decode` matches the stub (null handling, `{}` vs `[]`, key order, malformed input) | **untested** | needs probe P01 (audit LUA-11) |
| `Time.time` as the latency clock | **untested** | documented TTS class, not probed; falls back to `os.time()` |
| Plain `http://` to `localhost`/LAN (D9) | **untested, blocked** | needs probe P04 (WR-16, WR-17, WR-19) |
| Any real endpoint | **untested** | see [Manual live check](#manual-live-check) |

## Endpoints

All endpoints use the OpenAI-compatible `POST <base_url>/chat/completions`
API, non-streaming (audit D8). `base_url` includes the version path (usually
`/v1`). None of these has been run with MeepleMesh yet.

| Endpoint | Example `base_url` | Key | Tool calls | Status |
| --- | --- | --- | --- | --- |
| OpenAI | `https://api.openai.com/v1` | required | yes | **untested** |
| OpenRouter | `https://openrouter.ai/api/v1` | required; optional `HTTP-Referer`/`X-Title` headers | depends on model | **untested** |
| Ollama (OpenAI-compatible API) | `http://127.0.0.1:11434/v1` | none | depends on model | **untested**; plain HTTP blocked on P04 |
| LM Studio | `http://127.0.0.1:1234/v1` | none | depends on model | **untested**; plain HTTP blocked on P04 |
| llama.cpp `llama-server` | `http://127.0.0.1:8080/v1` | none (optional) | depends on build/model | **untested**; plain HTTP blocked on P04 |
| vLLM | `http://<lan-host>:8000/v1` | optional | depends on model | **untested**; LAN blocked on P04 |
| MeepleMesh Connector (#37) | `http://127.0.0.1:47326/p/<provider>/v1` (set by the setup guide; port 47326-47329) | none in TTS (the Connector injects it) | as the upstream | **untested in TTS** (mocked only); plain HTTP blocked on P04; see [connector.md](connector.md) |

The ports are those servers' usual defaults; check your own setup. "Depends on
model" means: if the model ignores or rejects tools, set `tool_calls = false`
in the config and the provider will extract JSON from the reply text instead
(optionally with `json_mode` for servers that support `response_format`).

### Keys (audit section 6, D12)

- Preferred for cloud providers: a local proxy holds the key and TTS sends
  no key (`api_key = nil`, so no `Authorization` header is sent).
- Otherwise the key lives only in host Lua memory for the session. The
  provider keeps it in a closure, sends it only as `Authorization: Bearer`
  over the endpoint you configured, and redacts it from every message.
- Use `provider.settings()` or `providers.safe_settings(config)` for anything
  persisted in `onSave`; they contain `has_api_key`, never the key.
- Requests run on the **host's** machine only (WR-9): `127.0.0.1` means the
  host's computer, and after a host change the endpoint may be unreachable.

## Manual live check

Optional; it needs TTS on the owner's machine and is **not part of CI**. Use
a **local development save** only. Prefer a keyless local server so no key
is involved; if a cloud key is used, type it only into the snippet in your
local working copy, never commit it, and delete it afterwards.

1. Start a local OpenAI-compatible server (for example Ollama or LM Studio)
   and note `base_url` and model. Run probe P04 first: if plain HTTP to
   `127.0.0.1` fails there, this check will fail with `network` too.
2. In your working copy (do not commit), add this to `mod/global.lua`
   inside `onLoad`, after the existing `print`:

   ```lua
   local providers = require("sdk.providers")
   providers.test_connection({ base_url = "http://127.0.0.1:11434/v1", model = "<model>", timeout_s = 60 },
       function(r)
           print("[MeepleMesh] live check ok=" .. tostring(r.ok) .. " latency_ms=" .. tostring(r.latency_ms)
               .. " model=" .. tostring(r.model) .. " error=" .. tostring(r.error and r.error.class))
       end)
   ```

3. `make deploy` into the loaded local save and read the host chat.
4. Repeat with a structured request (`p:request(messages, { schema = ... })`)
   if the model supports tools, and once with `tool_calls = false`.
5. Revert `mod/global.lua` (`git checkout mod/global.lua`).
6. Record the result below: date, TTS version and branch, OS, server and
   version, model, `ok`, latency, error class. Never record the key, headers
   or full responses.

### Recorded live results

| Date | TTS version / branch | Endpoint | Model | Result |
| --- | --- | --- | --- | --- |
| — | — | — | — | **not yet run** (needs the owner's machine) |
