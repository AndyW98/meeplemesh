# sdk/providers

**Owns:** inference providers (OpenAI-compatible chat completions first, then
local/custom and OpenRouter), request construction, response parsing and
structured-output validation, and the transport abstraction over TTS
`WebRequest` (with a mock transport for tests).

**Does not own:** credential storage (`sdk/security`; keys are never saved),
agent scheduling (`sdk/agents`).

Status: empty. Implemented by #3.
