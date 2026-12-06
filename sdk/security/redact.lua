-- sdk/security/redact.lua: make a value safe for logs and feedback text.
--
-- Removes known secrets (API keys, sensitive header values) and common key
-- shapes (via sdk/providers/errors.lua), strips control characters and
-- truncates. It cannot know what is game-private: callers keep private game
-- data out of logs by construction (sdk/agents/log.lua accepts only a fixed
-- set of metadata fields), and use this as a second line of defence.

local errors = require("sdk.providers.errors")

local M = {}

M.DEFAULT_MAX = 200

--- Redacted, single-line, truncated string form of `value`.
-- `secrets` is an optional list of strings to remove; `max_len` defaults to 200.
function M.text(value, secrets, max_len)
    max_len = max_len or M.DEFAULT_MAX
    local text = errors.redact(tostring(value == nil and "" or value), secrets)
    text = string.gsub(text, "%c", " ")
    if #text > max_len then text = string.sub(text, 1, max_len) .. "..." end
    return text
end

return M
