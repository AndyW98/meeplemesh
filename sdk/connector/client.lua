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
M.TIMEOUT_S = 3        -- status probes (loopback: a running Connector answers at once)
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
-- { status, body } or { error }, unless cancel_all() is called first.
function Client:get(port, path, timeout_s, callback)
    local generation, done, timer, handle = self.generation, false, nil, nil
    local wait = self:wait_api()
    local function finish(response)
        if done then return end
        done = true
        if timer and wait and wait.stop then pcall(wait.stop, timer) end
        if generation ~= self.generation then return end
        callback(response)
    end
    if wait then
        timer = wait.time(function()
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
end

--- Look for a running Connector, trying `preferred` first, then the candidate
-- ports. callback(result):
--   { found = true, port = n, status = <parse_status> }
--   { found = false, blocked = bool, incompatible = bool, error = <first error text> }
function Client:probe(preferred, callback)
    local order, seen = {}, {}
    if type(preferred) == "number" and is_candidate(preferred) then
        order[1], seen[preferred] = preferred, true
    end
    for _, p in ipairs(M.CANDIDATE_PORTS) do
        if not seen[p] then order[#order + 1] = p end
    end
    local blocked, incompatible, first_error = false, false, nil
    local function try(i)
        local port = order[i]
        if not port then
            callback({ found = false, blocked = blocked, incompatible = incompatible, error = first_error })
            return
        end
        self:get(port, "/meeplemesh/status", M.TIMEOUT_S, function(r)
            if r.error then
                first_error = first_error or r.error
                if M.looks_blocked(r.error) then blocked = true end
            elseif r.status == 200 then
                local status, reason = M.parse_status(r.body)
                if status then
                    callback({ found = true, port = port, status = status })
                    return
                end
                if reason == "incompatible" then incompatible = true end
            end
            try(i + 1)
        end)
    end
    try(1)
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
