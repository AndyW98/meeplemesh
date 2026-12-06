-- sdk/providers/errors.lua: error classes, HTTP classification and redaction.
--
-- Every provider error is a table { class = <string>, message = <string>,
-- status = <number|nil>, retriable = <boolean>, details = <table|nil> }.
-- Messages are always passed through redact() before they leave this module
-- family, so an API key can never appear in them (audit section 6, D12).

local M = {}

M.CLASSES = {
    invalid_config = "invalid_config", -- bad base URL/model/headers, or an HTTP 4xx other than 401/403/429
    network = "network",               -- request did not complete (WebRequest is_error, status 0)
    timeout = "timeout",               -- no reply within timeout_s (Lua-side timer, audit D7)
    auth = "auth",                     -- HTTP 401 or 403
    rate_limit = "rate_limit",         -- HTTP 429
    server = "server",                 -- HTTP 5xx
    malformed = "malformed",           -- body is not the expected JSON, or output fails the schema
    empty = "empty",                   -- well-formed reply without content or tool call
    refusal = "refusal",               -- the model refused (refusal field or content_filter)
}

-- Classes worth retrying with backoff. Everything else fails at once.
M.RETRIABLE = { network = true, timeout = true, rate_limit = true, server = true }

local REDACTED = "[REDACTED]"
local MAX_MESSAGE = 300

-- Header names whose values are secrets (matched case-insensitively, substring).
local SENSITIVE_HEADER_WORDS = { "auth", "key", "token", "secret", "cookie", "password" }

--- True if a header with this name may carry a credential.
function M.is_sensitive_header(name)
    local lower = string.lower(tostring(name))
    for _, word in ipairs(SENSITIVE_HEADER_WORDS) do
        if string.find(lower, word, 1, true) then return true end
    end
    return false
end

local function replace_plain(text, needle, replacement)
    local out, start = {}, 1
    while true do
        local i, j = string.find(text, needle, start, true)
        if not i then break end
        out[#out + 1] = string.sub(text, start, i - 1)
        out[#out + 1] = replacement
        start = j + 1
    end
    out[#out + 1] = string.sub(text, start)
    return table.concat(out)
end

--- Remove secrets from `text`. `secrets` is a list of strings (API key and
-- sensitive header values). Also masks bearer tokens and common key shapes,
-- in case a server echoes part of a key back in an error body. Key shapes are
-- matched only at a word start ("sk-" at the beginning of the text or directly
-- after a non-alphanumeric character), so words like "task-runner" are not masked.
function M.redact(text, secrets)
    text = tostring(text or "")
    for _, secret in ipairs(secrets or {}) do
        if type(secret) == "string" and #secret >= 4 then
            text = replace_plain(text, secret, REDACTED)
        end
    end
    text = string.gsub(text, "([Bb]earer%s+)[%w%-%._~%+/=%*]+", "%1" .. REDACTED)
    text = string.gsub(text, "^sk%-[%w%-_%*]+", REDACTED)
    text = string.gsub(text, "([^%w])sk%-[%w%-_%*]+", "%1" .. REDACTED)
    return text
end

--- Build an error table. `secrets` is used to redact the message.
function M.new(class, message, secrets, extra)
    assert(M.CLASSES[class], "unknown error class")
    message = M.redact(message, secrets)
    if #message > MAX_MESSAGE then message = string.sub(message, 1, MAX_MESSAGE) .. "..." end
    local err = { class = class, message = message, retriable = M.RETRIABLE[class] == true }
    for k, v in pairs(extra or {}) do err[k] = v end
    return err
end

--- Class for an HTTP status code that is not 2xx.
function M.class_for_status(status)
    if status == 401 or status == 403 then return "auth" end
    if status == 429 then return "rate_limit" end
    if status >= 500 then return "server" end
    if status >= 400 then return "invalid_config" end
    if status == 0 then return "network" end
    -- 1xx/3xx reaching us (redirects are followed by TTS, audit WR-20).
    return "malformed"
end

local STATUS_HINTS = {
    auth = "check the API key or proxy credentials",
    rate_limit = "rate limited by the endpoint",
    server = "the endpoint reported a server error",
    invalid_config = "the endpoint rejected the request; check the base URL, model and headers",
    network = "the request did not complete",
    malformed = "unexpected HTTP status",
}

--- Error for a non-2xx HTTP response. `server_message` is an optional short
-- message extracted from the error body (redacted and truncated here).
function M.from_status(status, server_message, secrets, extra)
    local class = M.class_for_status(status)
    local message = "HTTP " .. tostring(status) .. ": " .. STATUS_HINTS[class]
    if server_message and server_message ~= "" then
        message = message .. " (" .. tostring(server_message) .. ")"
    end
    extra = extra or {}
    extra.status = status
    return M.new(class, message, secrets, extra)
end

return M
