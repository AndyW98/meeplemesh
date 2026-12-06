-- sdk/agents/session.lua: one agent session per seat (issue #5).
--
-- A session holds the seat's configuration (provider, action schema, prompt,
-- limits), its pause state and a small bounded memory of its OWN recent
-- actions. It never holds game state or another seat's data. The provider
-- table holds no secret (sdk/providers keeps keys in closures), but it is
-- still never serialised: settings() returns only non-secret fields, and
-- after a load the host must attach a provider again (keys are memory-only,
-- audit D12).

local M = {}

M.DEFAULTS = {
    timeout_s = 60,            -- decision timeout per attempt (Lua timer, audit D7)
    max_invalid_retries = 2,   -- extra attempts after invalid/malformed actions
    max_failure_retries = 1,   -- extra attempts after timeouts/provider failures
    memory_size = 5,           -- own recent actions kept for the prompt
}

local MAX_TIMEOUT_S = 3600
local MAX_RETRIES = 10

local Session = {}
Session.__index = Session

local function valid_seat(seat)
    return type(seat) == "string" and string.find(seat, "^[%w_%-]+$") ~= nil and #seat <= 32
end
M.valid_seat = valid_seat

local function int_in(value, low, high)
    return type(value) == "number" and value == math.floor(value) and value >= low and value <= high
end

local function check_provider(provider)
    return provider == nil or (type(provider) == "table" and type(provider.request) == "function")
end

--- New session. Returns (session) or (nil, reason).
-- config: provider (from sdk.providers.new; may be nil until configured),
-- schema (action schema table, required), system_prompt, color (TTS player
-- color for private output), timeout_s, max_invalid_retries,
-- max_failure_retries, provider_retries (passed as opts.max_retries),
-- memory_size.
function M.new(seat, config)
    if not valid_seat(seat) then return nil, "seat must match [A-Za-z0-9_-]{1,32}" end
    config = config or {}
    if type(config.schema) ~= "table" then return nil, "schema (action schema table) is required" end
    if not check_provider(config.provider) then return nil, "provider must have a request function" end
    if config.system_prompt ~= nil and type(config.system_prompt) ~= "string" then
        return nil, "system_prompt must be a string"
    end
    if config.color ~= nil and type(config.color) ~= "string" then return nil, "color must be a string" end
    local s = setmetatable({
        seat = seat,
        provider = config.provider,
        schema = config.schema,
        system_prompt = config.system_prompt,
        color = config.color,
        timeout_s = M.DEFAULTS.timeout_s,
        max_invalid_retries = M.DEFAULTS.max_invalid_retries,
        max_failure_retries = M.DEFAULTS.max_failure_retries,
        memory_size = M.DEFAULTS.memory_size,
        provider_retries = nil,
        paused = false,
        pause_reason = nil,
        recent = {},
    }, Session)
    if config.timeout_s ~= nil then
        if type(config.timeout_s) ~= "number" or config.timeout_s <= 0 or config.timeout_s > MAX_TIMEOUT_S then
            return nil, "timeout_s must be in (0, 3600]"
        end
        s.timeout_s = config.timeout_s
    end
    for _, key in ipairs({ "max_invalid_retries", "max_failure_retries", "provider_retries" }) do
        if config[key] ~= nil then
            if not int_in(config[key], 0, MAX_RETRIES) then return nil, key .. " must be an integer 0..10" end
            s[key] = config[key]
        end
    end
    if config.memory_size ~= nil then
        if not int_in(config.memory_size, 0, 50) then return nil, "memory_size must be an integer 0..50" end
        s.memory_size = config.memory_size
    end
    return s
end

--- Attach or replace the provider (e.g. after load, when the key is re-entered).
function Session:set_provider(provider)
    assert(check_provider(provider), "provider must have a request function")
    self.provider = provider
end

--- Change the decision timeout (seconds per attempt, (0, 3600]), e.g. when
-- the host changes the model timeout. Returns true or (false, reason).
function Session:set_timeout(seconds)
    if type(seconds) ~= "number" or seconds ~= seconds or seconds <= 0 or seconds > MAX_TIMEOUT_S then
        return false, "timeout_s must be in (0, 3600]"
    end
    self.timeout_s = seconds
    return true
end

--- Remember a short summary of this seat's own action (bounded).
function Session:remember(text)
    if self.memory_size == 0 then return end
    self.recent[#self.recent + 1] = tostring(text)
    while #self.recent > self.memory_size do table.remove(self.recent, 1) end
end

--- Copy of the remembered summaries, oldest first.
function Session:memory()
    local out = {}
    for i, v in ipairs(self.recent) do out[i] = v end
    return out
end

function Session:forget()
    self.recent = {}
end

--- Non-secret, serialisable settings (no provider, no memory).
function Session:settings()
    return {
        seat = self.seat,
        color = self.color,
        timeout_s = self.timeout_s,
        max_invalid_retries = self.max_invalid_retries,
        max_failure_retries = self.max_failure_retries,
        provider_retries = self.provider_retries,
        memory_size = self.memory_size,
        has_provider = self.provider ~= nil,
    }
end

return M
