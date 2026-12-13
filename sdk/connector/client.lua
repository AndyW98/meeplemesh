-- sdk/connector/client.lua: finds the MeepleMesh Connector and reads its status (#37).
--
-- The Connector (connector/ in this repository) is a small program on the host's
-- computer that keeps provider API keys outside TTS. It listens on 127.0.0.1 only, on
-- the first free port of CANDIDATE_PORTS; this client probes the same list.
--
-- Everything here is non-blocking: results arrive through callbacks, each request has a
-- Lua-side timeout (WebRequest has none, audit WR-10), and late replies are ignored
-- (D7). Nothing secret is ever sent or received: the Connector's endpoints return
-- "key configured" flags only.
--
-- Untested in TTS: plain-HTTP requests to 127.0.0.1 (audit D9, probe P04). If TTS
-- blocks them, probe() reports `blocked = true` when the error text says so; that
-- detection is a heuristic until P04 records the real error strings.
--
-- Lua 5.2 / MoonSharp only (audit D2).

local codec = require("sdk.providers.codec")
local tts_api = require("sdk.tts_api")
local webrequest_transport = require("sdk.providers.webrequest_transport")

local M = {}

M.APP = "meeplemesh-connector"
M.API_VERSION = 1
-- Keep in sync with connector/internal/connector/listen.go (CandidatePorts).
M.DEFAULT_PORT = 47326
M.CANDIDATE_PORTS = { 47326, 47327, 47328, 47329 }
M.HOST = "127.0.0.1"
M.TIMEOUT_S = 3        -- status probes of the other ports (loopback: a running Connector answers at once)
-- The first port a probe tries (the last known port, else DEFAULT_PORT) waits
-- longer and is asked again before any other port is tried (#86). TTS holds a
-- request to a new address until the host answers its network-access prompt
-- (audit WR-22). The prompt is per destination, so moving on to the next port
-- after a short timeout opened one more prompt per port. While the prompt is
-- open, the request just hangs: there is no callback and no "pending" state
-- (observed in TTS v20.0.2 beta, #58/#86). UNVERIFIED: whether disposing the
-- hung request and asking the same address again keeps or reopens that prompt.
M.PROMPT_TIMEOUT_S = 30  -- per attempt on the first port
M.PROMPT_ATTEMPTS = 2    -- attempts on the first port before the other ports
M.PROMPT_NOTICE_S = 5    -- no answer by then: tell the caller TTS may be waiting for the host
-- If the first port only ever timed out, the probe stops there and reports
-- `waiting` (#105): moving on would open one more prompt per port while the
-- first prompt is still open (owner report, v1.6.0 controller in Root).
-- Longest probe: PROMPT_ATTEMPTS * PROMPT_TIMEOUT_S = 60 s; after an answer
-- on the first port, + 3 * TIMEOUT_S for the other ports.
M.CHECK_TIMEOUT_S = 25 -- key checks (the Connector asks the provider, up to 20 s)
M.RELEASES_URL = "https://github.com/AndyW98/meeplemesh/releases/latest"

local MAX_PROVIDERS = 20
local MAX_MODELS = 2000 -- OpenRouter lists about 460; this only guards a runaway list
local MAX_TEXT = 200

--- Base URL of the Connector's OpenAI-compatible API for `provider` (or the
-- Connector's default provider when nil).
function M.base_url(port, provider)
    local url = "http://" .. M.HOST .. ":" .. tostring(port or M.DEFAULT_PORT)
    if provider and provider ~= "" then url = url .. "/p/" .. provider end
    return url .. "/v1"
end

--- Port and provider from a base URL made by base_url(), or nil.
function M.parse_base_url(url)
    if type(url) ~= "string" then return nil end
    local port, rest = url:match("^http://127%.0%.0%.1:(%d+)(/.*)$")
    port = tonumber(port)
    if not port then return nil end
    local provider = rest:match("^/p/([%w_%-]+)/v1/?$")
    if not provider and not rest:match("^/v1/?$") then return nil end
    return port, provider
end

local function is_candidate(port)
    for _, p in ipairs(M.CANDIDATE_PORTS) do
        if p == port then return true end
    end
    return false
end

--- Error texts that suggest TTS itself refused the request (rather than nothing
-- listening). Heuristic, unverified until probe P04 records real messages.
local BLOCKED_PATTERNS = { "insecure", "not allowed", "cleartext", "blocked", "forbidden by", "denied" }

function M.looks_blocked(err)
    local text = string.lower(tostring(err or ""))
    for _, p in ipairs(BLOCKED_PATTERNS) do
        if text:find(p, 1, true) then return true end
    end
    return false
end

local function clean_text(value, limit)
    if type(value) ~= "string" then return nil end
    value = value:gsub("%c", " ")
    if #value > (limit or MAX_TEXT) then value = value:sub(1, limit or MAX_TEXT) end
    return value
end

local function clean_id(value)
    if type(value) ~= "string" or #value > 40 or not value:match("^[%w_%-]+$") then return nil end
    return value
end

--- Validate a status body. Returns (status) or (nil, reason).
-- reason: "not_connector" (something else answers on that port) or
-- "incompatible" (a Connector with a newer API).
function M.parse_status(body)
    local data = codec.decode(body)
    if type(data) ~= "table" or data.app ~= M.APP then return nil, "not_connector" end
    if type(data.api) ~= "number" or data.api > M.API_VERSION or data.api < 1 then
        return nil, "incompatible"
    end
    local status = {
        version = clean_text(data.version, 40) or "?",
        default_provider = clean_id(data.default_provider),
        settings_url = nil,
        key_store = clean_id(data.key_store),
        providers = {},
    }
    -- Only show a settings address on this computer.
    local url = clean_text(data.settings_url, 60)
    if url and url:match("^http://127%.0%.0%.1:%d+/$") then status.settings_url = url end
    if type(data.providers) == "table" then
        for _, p in ipairs(data.providers) do
            if #status.providers >= MAX_PROVIDERS then break end
            local id = type(p) == "table" and clean_id(p.id)
            if id then
                status.providers[#status.providers + 1] = {
                    id = id,
                    label = clean_text(p.label, 60) or id,
                    key_configured = p.key_configured == true,
                    default_model = clean_text(p.default_model, MAX_TEXT),
                    last_problem = clean_id(p.last_problem),
                }
            end
        end
    end
    return status
end

--- Providers that have a key, in the Connector's order.
function M.configured(status)
    local list = {}
    for _, p in ipairs(status and status.providers or {}) do
        if p.key_configured then list[#list + 1] = p end
    end
    return list
end

local Client = {}
Client.__index = Client

--- opts.transport: { send(request, on_response) } (default: WebRequest transport)
--- opts.wait: table with time(fn, seconds) and stop(id) (default: TTS Wait)
function M.new(opts)
    opts = opts or {}
    return setmetatable({
        transport = opts.transport or webrequest_transport,
        wait = opts.wait,
        generation = 0,
    }, Client)
end

function Client:wait_api()
    local w = self.wait or rawget(_G, "Wait")
    if type(tts_api.field(w, "time")) == "function" then return w end -- userdata in TTS
    return nil
end

--- Forget every request in flight: their callbacks will not run.
function Client:cancel_all()
    self.generation = self.generation + 1
end

--- GET http://127.0.0.1:<port><path>. callback(response) runs once with
-- { status, body } or { error } ({ error = "timeout", timeout = true } when
-- nothing answered in timeout_s), unless cancel_all() or the returned
-- cancel() is called first.
function Client:get(port, path, timeout_s, callback)
    local generation, done, timer, handle = self.generation, false, nil, nil
    local wait = self:wait_api()
    local function stop_timer()
        if timer and wait and wait.stop then pcall(wait.stop, timer) end
        timer = nil
    end
    local function finish(response)
        if done then return end
        done = true
        stop_timer()
        if generation ~= self.generation then return end
        callback(response)
    end
    local function cancel()
        if done then return end
        done = true
        stop_timer()
        if handle and handle.cancel then pcall(handle.cancel) end
    end
    if wait then
        timer = wait.time(function()
            timer = nil
            if handle and handle.cancel then pcall(handle.cancel) end
            finish({ error = "timeout", timeout = true })
        end, timeout_s)
    end
    handle = self.transport.send({
        url = "http://" .. M.HOST .. ":" .. tostring(port) .. path,
        method = "GET",
        headers = { Accept = "application/json" },
    }, function(r)
        if r.error then
            finish({ error = r.error })
        else
            finish({ status = r.status, body = r.body })
        end
    end)
    return { cancel = cancel }
end

--- Look for a running Connector, trying `preferred` (else DEFAULT_PORT) first,
-- then the other candidate ports. callback(result):
--   { found = true, port = n, status = <parse_status> }
--   { found = false, blocked = bool, incompatible = bool, waiting = bool,
--     port = <first port>, error = <first error text> }
-- waiting = true: the first port never answered (every attempt timed out), so
-- TTS is probably still waiting for the host to allow that address (#87);
-- false means it answered (e.g. connection refused: nothing listens there).
--
-- The first port gets PROMPT_ATTEMPTS attempts of PROMPT_TIMEOUT_S each (#86).
-- The other ports are tried only after it answered without the Connector,
-- never after it only timed out (#105). on_wait(port), optional, runs once when
-- the first port has not answered after PROMPT_NOTICE_S.
-- opts.quick (automatic re-checks): the other ports are tried only when the
-- first port answered over HTTP without being the Connector, i.e. another
-- program holds it and the Connector took a later port. A connection error
-- there means the Connector is not running, so a repeated check costs one
-- destination, not four prompts over time (#105).
-- Only one probe runs at a time: a new probe() abandons the previous one (its
-- request is disposed and its callbacks never run), so an old search cannot
-- go on to open prompts for the other ports.
function Client:probe(preferred, callback, on_wait, opts)
    local quick = type(opts) == "table" and opts.quick == true
    if self.current_probe then self.current_probe() end
    local first = (type(preferred) == "number" and is_candidate(preferred)) and preferred or M.DEFAULT_PORT
    local order = { first }
    for _, p in ipairs(M.CANDIDATE_PORTS) do
        if p ~= first then order[#order + 1] = p end
    end
    local wait = self:wait_api()
    local live, request, notice = true, nil, nil
    local function stop_notice()
        if notice and wait and wait.stop then pcall(wait.stop, notice) end
        notice = nil
    end
    local function abandon()
        live = false
        stop_notice()
        if request then request.cancel() end
    end
    self.current_probe = abandon
    local function done(result)
        if self.current_probe == abandon then self.current_probe = nil end
        live = false
        stop_notice()
        callback(result)
    end
    local generation = self.generation
    if wait and on_wait then
        notice = wait.time(function()
            notice = nil
            if live and generation == self.generation then on_wait(first) end
        end, M.PROMPT_NOTICE_S)
    end

    local blocked, incompatible, waiting, first_error = false, false, false, nil
    local function try(i, attempt)
        local port = order[i]
        if not port then
            done({ found = false, blocked = blocked, incompatible = incompatible, waiting = waiting,
                port = first, error = first_error })
            return
        end
        local timeout = i == 1 and M.PROMPT_TIMEOUT_S or M.TIMEOUT_S
        local answered = false
        local handle = self:get(port, "/meeplemesh/status", timeout, function(r)
            answered = true
            request = nil
            if not live then return end
            if r.timeout and i == 1 and attempt < M.PROMPT_ATTEMPTS then
                try(1, attempt + 1) -- same port again: TTS may still be showing its prompt
                return
            end
            if i == 1 then
                stop_notice()
                waiting = r.timeout == true
                if waiting then
                    -- #105: still no answer after every attempt. TTS is most likely holding the
                    -- request for its network prompt; another port would only open another one.
                    done({ found = false, blocked = false, incompatible = false, waiting = true,
                        port = first, error = r.error })
                    return
                end
            end
            if r.error then
                first_error = first_error or r.error
                if M.looks_blocked(r.error) then blocked = true end
            elseif r.status == 200 then
                local status, reason = M.parse_status(r.body)
                if status then
                    done({ found = true, port = port, status = status })
                    return
                end
                if reason == "incompatible" then incompatible = true end
            end
            if i == 1 and quick and not (r.status and not r.error) then
                -- quick re-check: a connection error on the first port means no Connector
                try(#order + 1, 1)
                return
            end
            try(i + 1, 1)
        end)
        if not answered then request = handle end -- a transport may answer at once
    end
    try(1, 1)
end

--- Ask the Connector to check a provider's key with the provider.
-- callback({ result = "ok"|"unverified"|"no_key"|"key_rejected"|"unreachable"|
--   "timeout"|"provider_error"|"unknown_provider"|"error", message = text })
function Client:check(port, provider, fresh, callback)
    local path = "/meeplemesh/check?provider=" .. (clean_id(provider) or "")
    if fresh then path = path .. "&fresh=1" end
    self:get(port, path, M.CHECK_TIMEOUT_S, function(r)
        if r.error then
            callback({ result = r.timeout and "timeout" or "error", message = nil })
            return
        end
        local data = codec.decode(r.body)
        if r.status ~= 200 or type(data) ~= "table" or not clean_id(data.result) then
            callback({ result = "error" })
            return
        end
        callback({ result = data.result, message = clean_text(data.message, MAX_TEXT) })
    end)
end

--- Model ids the provider lists (empty when it has no list). callback(list)
function Client:models(port, provider, callback)
    self:get(port, "/meeplemesh/models?provider=" .. (clean_id(provider) or ""), M.CHECK_TIMEOUT_S, function(r)
        local list = {}
        local data = (not r.error and r.status == 200) and codec.decode(r.body) or nil
        if type(data) == "table" and type(data.models) == "table" then
            for _, id in ipairs(data.models) do
                local text = clean_text(id, MAX_TEXT)
                if text and text ~= "" then list[#list + 1] = text end
                if #list >= MAX_MODELS then break end
            end
        end
        callback(list)
    end)
end

return M
