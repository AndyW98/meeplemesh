# sdk/providers

**Owns:** inference providers (OpenAI-compatible chat completions first, then
local/custom and OpenRouter), request construction, response parsing and
structured-output validation, and the transport abstraction over TTS
`WebRequest` (with a mock transport for tests).

**Does not own:** credential storage (`sdk/security`; keys are never saved),
agent scheduling, retry-with-feedback for invalid moves and pause-on-exhaustion
(`sdk/agents`), action schemas for a game (adapters).

Status: implemented by #3; unit tests are **mocked**. Nothing here has run in
TTS or against a real endpoint yet. See
[docs/developer/providers.md](../../docs/developer/providers.md) for the
endpoint table, the manual live check and what is verified.

| File | Role |
| --- | --- |
| `sdk/providers.lua` | Entry point: `new`, `test_connection`, `set_transport`, `safe_settings` |
| `openai.lua` | Builds `/chat/completions` requests, parses replies, extracts JSON |
| `schema.lua` | Validates decoded output against an action schema (JSON Schema subset) |
| `errors.lua` | Error classes, HTTP classification, redaction |
| `codec.lua` | `pcall`-guarded wrapper over the TTS `JSON` global |
| `webrequest_transport.lua` | Default transport over `WebRequest.custom` |
| `mock_transport.lua` | **MOCK** scripted transport for tests and offline demos |

## Usage

```lua
local providers = require("sdk.providers")

local p, err = providers.new({
    base_url = "https://api.example.com/v1",  -- "/chat/completions" is appended
    model = "some-model",
    api_key = key_from_memory,                -- nil for keyless/local/proxy endpoints
    headers = { ["X-Title"] = "MeepleMesh" }, -- optional, string -> string
    timeout_s = 60,                           -- optional, per attempt, 0 < t <= 600
    max_retries = 2,                          -- optional, 0..5, retriable classes only
    tool_calls = true,                        -- optional, false = JSON-in-text mode
})
if not p then show(err.message) end           -- err.class == "invalid_config"

local handle = p:request(messages, { schema = action_schema }, function(result)
    if result.ok then use(result.action) else report(result.error) end
end)
handle.cancel()  -- optional
```

## Contract

### `providers.new(config)` -> `provider` or `nil, error`

Validates the config (see the usage block). Rejected with `invalid_config`:
non-`http(s)` URLs, URLs with spaces, credentials (`user@host`), a query or
fragment (never put a key in a URL, audit L12), an empty model, a non-string
key or one with whitespace, header names outside `[A-Za-z0-9_-]`, header
values with control characters, out-of-range `timeout_s`/`max_retries`.
An empty-string key is treated as no key. Error messages never contain the
key or header values.

The returned table holds **no secrets**: the key and headers live in closures
only, so serialising the provider cannot leak them.

### `provider:request(messages, opts, callback)` -> `handle`

- `messages`: list of `{ role = "system"|"user"|"assistant"|"tool", content = string }`
  (`name`, `tool_call_id` passed through).
- `opts` (all optional): `schema` (action schema table), `tool_name`
  (default `submit_action`), `tool_description`, `tools` (boolean, overrides
  `config.tool_calls`), `json_mode` (send `response_format = json_object` when
  not using tools), `temperature`, `top_p`, `max_tokens`, `seed`, `stop`,
  `timeout_s`, `max_retries`. `opts` may be omitted: `p:request(messages, callback)`.
- `callback(result)` runs **exactly once**, unless the handle is cancelled
  first (then never). It can run before `request` returns (synchronous
  transport or invalid input), so do not rely on the handle inside it.

Success: `{ ok = true, content = string|nil, action = table|nil,
source = "tool_call"|"text"|nil, tool_call = {name, arguments}|nil, model,
finish_reason, usage, attempts, latency_ms }`. `action` is set only when
`opts.schema` was given and the output passed validation.

Failure: `{ ok = false, error = { class, message, retriable, status?,
details?, source? }, model?, attempts, latency_ms }`.

Handle: `cancel()` (true if it was pending; stops timers, best-effort
`dispose()`, audit WR-11), `is_done()`, `is_cancelled()`, `attempts()`.

### Structured output

With `opts.schema`, the schema is sent as the `parameters` of one function
tool and `tool_choice` forces that tool. The arguments (a JSON string, or an
object from lenient servers) are decoded and validated. If the model answers
in text instead, or `tools = false`, the first JSON object in the text
(code fences allowed) is used. Output that cannot be decoded or fails the
schema becomes a `malformed` error with `details` (paths, never long values).
**Nothing from the model is ever executed;** it is data handed to the caller,
who still checks legality against game state. Retrying with feedback is the
agent layer's job (#5).

Schema subset (`schema.lua`): `type` (incl. lists), `properties`, `required`,
`additionalProperties` (false or a schema), `items`, `minItems`, `maxItems`,
`minLength`, `maxLength`, `minimum`, `maximum`, `enum`, `const`. JSON `null`
decodes to nil and counts as missing.

### Error classes and retries

| Class | Cause | Retried |
| --- | --- | --- |
| `invalid_config` | bad config or messages; HTTP 4xx other than 401/403/429 | no |
| `network` | request did not complete (`is_error`, status 0, transport failure) | yes |
| `timeout` | no reply within `timeout_s` (Lua timer) | yes |
| `auth` | HTTP 401 or 403 | no |
| `rate_limit` | HTTP 429 | yes |
| `server` | HTTP 5xx, or an error object without a usable code in a 2xx body | yes |
| `malformed` | body not JSON, no choices/message, output not JSON or fails the schema | no |
| `empty` | empty body, no choices, no content and no tool call | no |
| `refusal` | `message.refusal` set or `finish_reason = "content_filter"` | no |

Backoff before retry *n*: `1 s * 2^(n-1)`, raised to `Retry-After` if larger,
capped at 8 s. Defaults: 2 retries (3 attempts). Without `Wait` (outside TTS)
retries run immediately.

### Timeouts, late and duplicate responses (audit D7)

Each attempt starts a `Wait.time` timer. On expiry the transport is cancelled
(best effort) and the attempt fails with `timeout`. Every transport callback
is tagged with its attempt number; anything for a closed, superseded or
cancelled attempt, and any second delivery, is discarded. No streaming (D8).

### `providers.test_connection(config, callback)`

For the configuration UI (#4). Sends one short chat completion
("Reply with the single word OK"), no retries, no `max_tokens`. Calls
`callback` exactly once with
`{ ok, latency_ms, model, error = { class, message } }`, where `model` is
what the endpoint reported. Invalid configs fail synchronously with
`invalid_config` and send nothing. The key is never echoed.

### Transports

```lua
handle = transport.send({ url, method, headers, body }, function(response) end)
-- response = { error = string|nil, status = number, body = string|nil, retry_after = number|nil }
handle.cancel()
```

`providers.set_transport(t)` swaps it (nil restores the default);
`providers.get_transport()` returns the current one. `providers.set_clock(fn)`
sets the latency clock (seconds; default TTS `Time.time` if present, which is
**unverified**, else `os.time()`).

The default transport calls `WebRequest.custom(url, "POST", true, body,
headers, cb)` (D6): `is_error` -> `network`, otherwise `response_code` decides
(WR-5). `Retry-After` is read with `getResponseHeader` when available.

### Mock transport (`mock_transport.lua`, MOCK)

```lua
local mock = require("sdk.providers.mock_transport").new({ default = reply })
mock:queue(reply, ...)          -- FIFO, one per send()
mock:deliver(i, reply)          -- late/duplicate delivery to request i (ignores cancel)
mock.requests[i]                -- REDACTED copy: url, method, headers, body, has_authorization
mock.handles[i]                 -- cancelled, delivered (count)
```

Reply fields: `status`, `body` or `json`, `error`, `retry_after`, `delay`
(seconds via `Wait.time`; nil = synchronous), `duplicate`, `hold`,
`ignore_cancel`.

### Secrets (audit section 6, D12)

- Keys are held in memory only (closure upvalues), sent only as
  `Authorization: Bearer` (never in the URL or body). With `api_key = nil` no
  `Authorization` header is sent, for local servers and the planned local
  Connector proxy (#37) that injects keys outside TTS.
- `provider.settings()` / `providers.safe_settings(config)` give a
  non-secret view for `onSave` and display (`has_api_key`, non-sensitive
  headers only).
- Every error message is redacted (the key, sensitive header values,
  `Bearer ...`, `sk-...` shapes) and truncated; server error text is
  included only after redaction.
- The provider never calls `print`, `log` or `broadcast*`.
- Headers whose names contain `auth`, `key`, `token`, `secret`, `cookie` or
  `password` are treated as secrets.
