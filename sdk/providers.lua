-- sdk/providers.lua: inference provider entry point (issue #3).
--
--   local providers = require("sdk.providers")
--   local p, err = providers.new({ base_url = "https://host/v1", model = "m", api_key = key })
--   local handle = p:request(messages, { schema = action_schema }, function(result) ... end)
--   handle.cancel()
--   providers.test_connection(config, function(result) ... end)
--   providers.set_transport(require("sdk.providers.mock_transport").new())
--
-- The full contract is in sdk/providers/README.md. Highlights:
--   * the callback runs exactly once, unless the request is cancelled first
--     (then never). It may run before request() returns (synchronous
--     transports such as the mock, or invalid input).
--   * timeouts are Lua-side timers (Wait.time); late and duplicate transport
--     responses are discarded (audit D7). No streaming (D8).
--   * the API key lives only in a closure; it is never a field of the provider
--     table, never in settings(), error messages or recorded requests (D12).
--   * model output is validated as data and never executed.

local errors = require("sdk.providers.errors")
local tts_api = require("sdk.tts_api")
local openai = require("sdk.providers.openai")
local webrequest_transport = require("sdk.providers.webrequest_transport")

local M = {}

M.errors = errors
M.CLASSES = errors.CLASSES

M.DEFAULTS = {
    timeout_s = 60,     -- per attempt; WebRequest has no documented timeout (WR-10)
    max_retries = 2,    -- retries after the first attempt, retriable classes only
    retry_base_s = 1,   -- backoff: base * 2^(attempt-1) ...
    retry_max_s = 8,    -- ... capped here, also caps Retry-After
}
local MAX_TIMEOUT_S = 600
local MAX_RETRIES = 5

local transport = webrequest_transport
local clock = nil

--- Replace the transport (see sdk/providers/webrequest_transport.lua for the
-- interface). Pass nil to restore the default WebRequest transport.
function M.set_transport(t)
    if t ~= nil then
        assert(type(t) == "table" and type(t.send) == "function", "transport needs a send(request, callback) function")
    end
    transport = t or webrequest_transport
end

function M.get_transport()
    return transport
end

--- Replace the clock used for latency (a function returning seconds).
-- Default: TTS Time.time if present (unverified), else os.time() (1 s steps).
function M.set_clock(fn)
    clock = fn
end

local function now()
    if clock then return clock() end
    local time = rawget(_G, "Time")
    local seconds = tts_api.field(time, "time") -- Time is userdata in TTS
    if type(seconds) == "number" then return seconds end
    return os.time()
end

local function wait_api()
    local wait = rawget(_G, "Wait")
    if type(tts_api.field(wait, "time")) == "function" then return wait end -- userdata in TTS
    return nil
end

local function has_control_chars(s)
    return string.find(s, "%c") ~= nil
end

local function is_number_in(value, low, high)
    return type(value) == "number" and value == value and value >= low and value <= high
end

--- Validate and normalise a config. Returns (config, secrets) or (nil, error).
-- Never puts a key or header value into an error message.
local function normalise(config)
    local function bad(message) return nil, errors.new("invalid_config", message) end
    if type(config) ~= "table" then return bad("config must be a table") end

    local base_url = config.base_url
    if type(base_url) ~= "string" or not string.match(base_url, "^[Hh][Tt][Tt][Pp][Ss]?://[^%s/@]+") then
        return bad("base_url must start with http:// or https:// followed by a host")
    end
    if string.find(base_url, "%s") or has_control_chars(base_url) then
        return bad("base_url must not contain spaces or control characters")
    end
    if string.find(string.match(base_url, "^%a+://([^/]*)"), "@", 1, true) then
        return bad("base_url must not contain credentials (user@host)")
    end
    if string.find(base_url, "[?#]") then
        return bad("base_url must not contain a query or fragment (never put a key in the URL)")
    end
    if type(config.model) ~= "string" or config.model == "" or has_control_chars(config.model) then
        return bad("model must be a non-empty string")
    end

    local api_key = config.api_key
    if api_key == "" then api_key = nil end
    if api_key ~= nil then
        if type(api_key) ~= "string" then return bad("api_key must be a string or nil") end
        if string.find(api_key, "[%s%c]") then return bad("api_key contains spaces or control characters") end
    end

    local secrets = { api_key }
    local headers = {}
    if config.headers ~= nil then
        if type(config.headers) ~= "table" then return bad("headers must be a table") end
        for name, value in pairs(config.headers) do
            if type(name) ~= "string" or not string.match(name, "^[%w%-_]+$") then
                return bad("header names must be letters, digits, '-' or '_'")
            end
            if type(value) ~= "string" or has_control_chars(value) then
                return bad("header " .. name .. " must be a string without control characters")
            end
            if errors.is_sensitive_header(name) then secrets[#secrets + 1] = value end
            headers[name] = value
        end
    end

    local timeout_s = config.timeout_s
    if timeout_s == nil then timeout_s = M.DEFAULTS.timeout_s end
    if not is_number_in(timeout_s, 0.001, MAX_TIMEOUT_S) then
        return bad("timeout_s must be a number between 0 and " .. MAX_TIMEOUT_S)
    end
    local max_retries = config.max_retries
    if max_retries == nil then max_retries = M.DEFAULTS.max_retries end
    if not is_number_in(max_retries, 0, MAX_RETRIES) or max_retries % 1 ~= 0 then
        return bad("max_retries must be a whole number from 0 to " .. MAX_RETRIES)
    end
    if config.tool_calls ~= nil and type(config.tool_calls) ~= "boolean" then
        return bad("tool_calls must be true or false")
    end

    return {
        base_url = base_url,
        model = config.model,
        api_key = api_key,
        headers = headers,
        timeout_s = timeout_s,
        max_retries = max_retries,
        tool_calls = config.tool_calls,
        retry_base_s = M.DEFAULTS.retry_base_s,
        retry_max_s = M.DEFAULTS.retry_max_s,
    }, secrets
end

--- Non-secret view of a config, safe for onSave, UI and logs: no key, no
-- sensitive header values. Returns nil for an invalid config.
function M.safe_settings(config)
    local c = normalise(config)
    if not c then return nil end
    local headers
    for name, value in pairs(c.headers) do
        if not errors.is_sensitive_header(name) then
            headers = headers or {}
            headers[name] = value
        end
    end
    return {
        base_url = c.base_url,
        model = c.model,
        headers = headers,
        timeout_s = c.timeout_s,
        max_retries = c.max_retries,
        tool_calls = c.tool_calls,
        has_api_key = c.api_key ~= nil,
    }
end

local function backoff_delay(c, attempt, retry_after)
    local delay = c.retry_base_s * 2 ^ (attempt - 1)
    if type(retry_after) == "number" and retry_after > delay then delay = retry_after end
    if delay > c.retry_max_s then delay = c.retry_max_s end
    return delay
end

-- Run one logical request (with retries). Returns the handle.
local function run(c, secrets, request, opts, callback)
    local max_retries = c.max_retries
    if opts.max_retries ~= nil then
        if is_number_in(opts.max_retries, 0, MAX_RETRIES) then max_retries = math.floor(opts.max_retries) end
    end
    local timeout_s = c.timeout_s
    if is_number_in(opts.timeout_s, 0.001, MAX_TIMEOUT_S) then timeout_s = opts.timeout_s end

    local state = { done = false, attempt = 0, open = nil, timer = nil, backoff = nil, transport = nil }
    local handle = {}
    local started_at = now()

    local function stop_timers()
        local wait = wait_api()
        if wait and state.timer then wait.stop(state.timer) end
        if wait and state.backoff then wait.stop(state.backoff) end
        state.timer, state.backoff = nil, nil
    end

    local function finish(result)
        if state.done then return end
        state.done = true
        state.open = nil
        stop_timers()
        result.attempts = state.attempt
        result.latency_ms = math.floor((now() - started_at) * 1000 + 0.5)
        callback(result)
    end

    local start_attempt

    local function fail(err, retry_after)
        if state.done then return end
        if err.retriable and state.attempt <= max_retries then
            local delay = backoff_delay(c, state.attempt, retry_after)
            local wait = wait_api()
            if wait then
                state.backoff = wait.time(function()
                    state.backoff = nil
                    start_attempt()
                end, delay)
            else
                start_attempt()
            end
            return
        end
        finish({ ok = false, error = err, model = err.model })
    end

    local function on_response(this, response)
        -- Stale (timed out, cancelled, superseded) or duplicate: discard (D7).
        if state.done or state.open ~= this then return end
        state.open = nil
        local wait = wait_api()
        if wait and state.timer then wait.stop(state.timer) end
        state.timer = nil

        if type(response) ~= "table" then
            fail(errors.new("network", "the transport returned no response", secrets))
            return
        end
        if response.error then
            -- The WebRequest error string can contain the URL (audit L12); keep it short and redacted.
            fail(errors.new("network", "request failed: " .. tostring(response.error), secrets))
            return
        end
        local status = tonumber(response.status) or 0
        if status < 200 or status > 299 then
            local err = errors.from_status(status, openai.error_message(response.body), secrets)
            fail(err, response.retry_after)
            return
        end
        local result, err = openai.parse_response(response.body, opts, secrets)
        if not result then
            fail(err)
            return
        end
        result.ok = true
        finish(result)
    end

    function start_attempt()
        if state.done then return end
        state.attempt = state.attempt + 1
        local this = state.attempt
        state.open = this
        local wait = wait_api()
        if wait then
            state.timer = wait.time(function()
                if state.done or state.open ~= this then return end
                state.open = nil
                state.timer = nil
                if state.transport then pcall(state.transport.cancel) end
                fail(errors.new("timeout", "no reply within " .. timeout_s .. " s", secrets))
            end, timeout_s)
        end
        local ok, sent = pcall(transport.send, request, function(response) on_response(this, response) end)
        if not ok then
            if state.open == this then
                state.open = nil
                fail(errors.new("network", "the transport failed to send the request", secrets))
            end
            return
        end
        -- A synchronous transport may already have answered and started a
        -- newer attempt; only keep the handle of the latest attempt.
        if state.attempt == this then state.transport = sent end
    end

    --- Cancel: no callback will run. Returns true if the request was still pending.
    function handle.cancel()
        if state.done then return false end
        state.done = true
        state.cancelled = true
        state.open = nil
        stop_timers()
        if state.transport and type(state.transport.cancel) == "function" then
            pcall(state.transport.cancel) -- best effort (WR-11); late replies are discarded anyway
        end
        return true
    end

    function handle.is_done() return state.done end
    function handle.is_cancelled() return state.cancelled == true end
    function handle.attempts() return state.attempt end

    start_attempt()
    return handle
end

--- Create a provider. Returns (provider) or (nil, error).
-- The provider table holds no secret; the key is captured in closures only.
function M.new(config)
    local c, secrets = normalise(config)
    if not c then return nil, secrets end
    local provider = {}

    --- Send `messages` ({ {role=, content=}, ... }). opts (all optional):
    --   schema, tool_name, tool_description, tools (bool), json_mode (bool),
    --   temperature, top_p, max_tokens, seed, stop, timeout_s, max_retries.
    -- callback(result): see sdk/providers/README.md. Returns a handle.
    function provider.request(_, messages, opts, callback)
        if type(opts) == "function" and callback == nil then opts, callback = nil, opts end
        opts = opts or {}
        assert(type(callback) == "function", "request needs a callback")
        local request, err = openai.build_request(c, messages, opts, secrets)
        if not request then
            callback({ ok = false, error = err, attempts = 0 })
            return { cancel = function() return false end, is_done = function() return true end,
                is_cancelled = function() return false end, attempts = function() return 0 end }
        end
        return run(c, secrets, request, opts, callback)
    end

    --- Non-secret settings (safe for onSave and display).
    function provider.settings()
        return M.safe_settings(config)
    end

    return provider
end

--- Check an endpoint for the configuration UI (#4). Sends one tiny chat
-- completion without retries. callback(result) runs exactly once with
-- { ok, latency_ms, model (as reported by the endpoint), error = { class, message } }.
function M.test_connection(config, callback)
    assert(type(callback) == "function", "test_connection needs a callback")
    local provider, err = M.new(config)
    if not provider then
        callback({ ok = false, error = { class = err.class, message = err.message } })
        return
    end
    local messages = { { role = "user", content = "Connection test. Reply with the single word OK." } }
    provider:request(messages, { max_retries = 0 }, function(result)
        if result.ok then
            callback({ ok = true, latency_ms = result.latency_ms, model = result.model })
        else
            callback({
                ok = false,
                latency_ms = result.latency_ms,
                model = result.model,
                error = { class = result.error.class, message = result.error.message },
            })
        end
    end)
end

return M
