-- sdk/ui/host_config.lua: host configuration model (issue #4).
--
-- Pure Lua, no TTS globals: defaults, connection modes, endpoint presets,
-- per-seat assignments, validation and the saved (non-secret) form.
--
-- Secrets: this module never stores, saves or returns an API key. The saved
-- form is built from an explicit whitelist of non-secret fields (audit D12,
-- D13), so a key can't reach onSave output even if a caller puts one in the
-- config table by mistake. The in-memory key, when in-TTS entry is enabled,
-- lives in sdk/ui/host_panel.lua and is only added to the request config.
--
-- Lua 5.2 / MoonSharp only (audit D2).

local M = {}

M.SCHEMA = 1

--- Connection modes. The guided "Connect a model" flow (#37) builds on these.
-- local:     a model server on the host's computer; no key.
-- connector: a cloud provider through the MeepleMesh Connector, a loopback
--            proxy that holds the key outside TTS (#37); no key in TTS.
-- custom:    advanced, any OpenAI-compatible base URL.
M.MODES = { "local", "connector", "custom" }
M.MODE_LABELS = {
    ["local"] = "Local model on this computer (no key)",
    connector = "Cloud provider via MeepleMesh Connector",
    custom = "Advanced: custom endpoint",
}

-- The MeepleMesh Connector's documented default port (#37,
-- docs/developer/connector.md). When it is busy the Connector uses the next of
-- 47327-47329; the setup flow (sdk/ui/connect_flow.lua) finds it and updates
-- the base URL. Keep in sync with sdk/connector/client.lua.
M.CONNECTOR_DEFAULT_PORT = 47326

--- Endpoint presets for local mode. Default ports are taken from each
-- server's own documentation and have NOT been tested from TTS: plain-HTTP
-- loopback requests are blocked on probe P04 (audit D9).
M.LOCAL_PRESETS = {
    { id = "ollama", label = "Ollama", base_url = "http://127.0.0.1:11434/v1" },
    { id = "lmstudio", label = "LM Studio", base_url = "http://127.0.0.1:1234/v1" },
    { id = "llamacpp", label = "llama.cpp server", base_url = "http://127.0.0.1:8080/v1" },
    { id = "other", label = "Other local URL", base_url = nil },
}

M.SEAT_KINDS = { "human", "ai", "empty" }
M.SEAT_KIND_LABELS = { human = "Human", ai = "AI", empty = "Empty" }
M.BUDGETS = { "low", "medium", "high" }
M.BUDGET_LABELS = { low = "Low", medium = "Medium", high = "High" }

M.DEFAULT_TIMEOUT_S = 60
M.MIN_TIMEOUT_S = 1
M.MAX_TIMEOUT_S = 600
M.MAX_URL_LENGTH = 2048
M.MAX_MODEL_LENGTH = 200

local function contains(list, value)
    for _, v in ipairs(list) do
        if v == value then return true end
    end
    return false
end

local function index_of(list, value)
    for i, v in ipairs(list) do
        if v == value then return i end
    end
    return nil
end

--- Next value after `value` in `list`, wrapping around (for cycle buttons).
function M.cycle(list, value)
    local i = index_of(list, value) or 0
    return list[(i % #list) + 1]
end

function M.trim(text)
    if type(text) ~= "string" then return text end
    return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

function M.connector_base_url(port)
    return "http://127.0.0.1:" .. tostring(port or M.CONNECTOR_DEFAULT_PORT) .. "/v1"
end

function M.local_preset(id)
    for _, preset in ipairs(M.LOCAL_PRESETS) do
        if preset.id == id then return preset end
    end
    return nil
end

--- Default base URL for a mode (and local preset).
function M.default_base_url(mode, preset_id)
    if mode == "local" then
        local preset = M.local_preset(preset_id or M.LOCAL_PRESETS[1].id)
        return preset and preset.base_url or ""
    elseif mode == "connector" then
        return M.connector_base_url()
    end
    return ""
end

function M.default_seat(kind)
    return { kind = kind or "empty", model = "", budget = "medium", timeout_s = nil }
end

--- A fresh configuration. Seats are added by sdk/ui/seats.lua.
function M.defaults()
    return {
        mode = "local",
        preset = M.LOCAL_PRESETS[1].id,
        base_url = M.default_base_url("local", M.LOCAL_PRESETS[1].id),
        model = "",
        timeout_s = M.DEFAULT_TIMEOUT_S,
        seats = {},
    }
end

--- Switch mode, resetting the base URL to the new mode's default.
function M.set_mode(config, mode)
    if not contains(M.MODES, mode) then return false end
    config.mode = mode
    if mode == "local" then
        config.preset = M.LOCAL_PRESETS[1].id
    end
    config.base_url = M.default_base_url(mode, config.preset)
    return true
end

--- Pick a local preset; "other" keeps the current URL for editing.
function M.set_preset(config, preset_id)
    local preset = M.local_preset(preset_id)
    if not preset then return false end
    config.preset = preset_id
    if preset.base_url then config.base_url = preset.base_url end
    return true
end

--- Set the base URL as typed. In local mode a URL that differs from the
-- preset switches the preset to "other".
function M.set_base_url(config, text)
    config.base_url = M.trim(text or "")
    if config.mode == "local" then
        local preset = M.local_preset(config.preset)
        if not preset or preset.base_url ~= config.base_url then
            config.preset = "other"
        end
    end
end

--- Parse a timeout typed by the host: a number of seconds, or "" for
-- "inherit" when `allow_empty`. Returns the stored value: a number, nil, or
-- the raw text (which validation then reports).
function M.parse_timeout(text, allow_empty)
    local trimmed = M.trim(tostring(text or ""))
    if trimmed == "" and allow_empty then return nil end
    local n = tonumber(trimmed)
    if n then return n end
    return trimmed
end

---------------------------------------------------------------------------
-- Validation

local function is_loopback(host)
    host = host:lower()
    return host == "127.0.0.1" or host == "localhost" or host == "[::1]"
end

local function valid_hostname(host)
    if host:match("^%[[%x:%.]+%]$") then return true end -- IPv6 literal
    if #host > 253 then return false end
    for label in (host .. "."):gmatch("([^%.]*)%.") do
        if label == "" or #label > 63 then return false end
        if not label:match("^[%w%-]+$") or label:match("^%-") or label:match("%-$") then
            return false
        end
    end
    return true
end

--- Check a base URL. Returns parts {scheme, host, port, path} or nil, message.
-- Rules: http or https only; no user:password@ (credentials in URLs leak
-- through errors and logs, audit L12); no query or fragment (keys must not be
-- passed in URLs); a valid host and port.
function M.parse_url(url)
    if type(url) ~= "string" or url == "" then
        return nil, "Enter a base URL, e.g. http://127.0.0.1:11434/v1"
    end
    if #url > M.MAX_URL_LENGTH then return nil, "URL is too long" end
    if url:find("%s") or url:find("%c") then return nil, "URL must not contain spaces" end
    local scheme, rest = url:match("^(%a[%w+.-]*)://(.*)$")
    if not scheme then return nil, "URL must start with http:// or https://" end
    scheme = scheme:lower()
    if scheme ~= "http" and scheme ~= "https" then
        return nil, "URL must start with http:// or https://"
    end
    if rest:find("[?#]") then
        return nil, "Remove the ?query or #fragment: never put keys or options in the URL"
    end
    local authority, path = rest:match("^([^/]*)(.*)$")
    if authority:find("@") then
        return nil, "Remove user:password@ from the URL: credentials must not go in URLs"
    end
    local host, port = authority:match("^(%[[^%]]*%]):?(%d*)$")
    if not host then
        host, port = authority:match("^([^:]*):?(%d*)$")
    end
    if not host or host == "" then return nil, "URL needs a host name" end
    if authority:sub(-1) == ":" then return nil, "Port after ':' is missing" end
    if not valid_hostname(host) then return nil, "Host name is not valid: " .. host end
    if port ~= "" then
        local n = tonumber(port)
        if not n or n < 1 or n > 65535 then return nil, "Port must be between 1 and 65535" end
        port = n
    else
        port = nil
    end
    return { scheme = scheme, host = host, port = port, path = path }
end

local function check_timeout(value, allow_nil)
    if value == nil and allow_nil then return nil end
    if type(value) ~= "number" or value ~= value then
        return "Timeout must be a number of seconds"
    end
    if value < M.MIN_TIMEOUT_S or value > M.MAX_TIMEOUT_S then
        return "Timeout must be between " .. M.MIN_TIMEOUT_S .. " and " .. M.MAX_TIMEOUT_S .. " seconds"
    end
    return nil
end

local function check_model(model, required)
    if type(model) ~= "string" then return "Model must be text" end
    if model == "" then
        return required and "Enter a model name" or nil
    end
    if #model > M.MAX_MODEL_LENGTH then return "Model name is too long" end
    if model:find("%c") then return "Model name contains control characters" end
    return nil
end

--- Validate the connection fields (mode, base URL, model, timeout).
-- Returns errors, warnings: tables keyed by field name ("mode", "base_url",
-- "model", "timeout_s") holding one message each; empty when valid.
function M.validate_connection(config)
    local errors, warnings = {}, {}
    if not contains(M.MODES, config.mode) then
        errors.mode = "Choose a connection mode"
    end
    local parts, url_err = M.parse_url(config.base_url)
    if not parts then
        errors.base_url = url_err
    elseif config.mode == "connector" and not is_loopback(parts.host) then
        errors.base_url = "The Connector runs on this computer: use http://127.0.0.1:<port>/v1"
    elseif config.mode == "local" and not is_loopback(parts.host) then
        warnings.base_url = "Not on this computer: requests leave your machine"
    elseif config.mode == "custom" and parts.scheme == "http" and not is_loopback(parts.host) then
        warnings.base_url = "Plain http to another machine is not encrypted: an API key is never sent there"
    end
    if parts and parts.scheme == "http" and is_loopback(parts.host) then
        -- Audit D9: plain-HTTP loopback from TTS is untested until probe P04.
        warnings.base_url = warnings.base_url or "Local http endpoints are untested in TTS (probe P04)"
    end
    errors.model = check_model(config.model, true)
    errors.timeout_s = check_timeout(config.timeout_s, false)
    return errors, warnings
end

--- May an API key be sent to `url`? Only over https, or to this computer
-- (audit SA-6): a key sent over plain http to another machine can be read by
-- anyone on the network path.
function M.key_allowed(url)
    local parts = M.parse_url(url)
    if not parts then return false end
    return parts.scheme == "https" or is_loopback(parts.host)
end

--- Validate one seat. Returns errors keyed by "kind", "model", "budget",
-- "timeout_s". `occupied` (optional) is true when a player sits there.
function M.validate_seat(seat, occupied)
    local errors = {}
    if type(seat) ~= "table" then
        errors.kind = "Seat is not configured"
        return errors
    end
    if not contains(M.SEAT_KINDS, seat.kind) then
        errors.kind = "Choose Human, AI or Empty"
    elseif seat.kind == "ai" and occupied then
        errors.kind = "A player is sitting here: make it Human or ask them to move"
    end
    errors.model = check_model(seat.model or "", false)
    if not contains(M.BUDGETS, seat.budget) then
        errors.budget = "Choose a budget"
    end
    errors.timeout_s = check_timeout(seat.timeout_s, true)
    return errors
end

local function first_message(errors)
    local keys = {}
    for k in pairs(errors) do keys[#keys + 1] = k end
    table.sort(keys)
    return keys[1] and errors[keys[1]] or nil
end

M.first_message = first_message

--- Can a game with AI seats start? Returns ok, reasons (list of strings).
-- `seat_order` lists the seats in display order; `occupancy` maps seat ->
-- true when a player sits there (both optional).
function M.can_start(config, seat_order, occupancy)
    occupancy = occupancy or {}
    local order = seat_order
    if not order then
        order = {}
        for name in pairs(config.seats or {}) do order[#order + 1] = name end
        table.sort(order)
    end
    local reasons, ai_seats, all_overridden = {}, 0, true
    for _, name in ipairs(order) do
        local seat = (config.seats or {})[name]
        if seat and seat.kind == "ai" then
            ai_seats = ai_seats + 1
            if (seat.model or "") == "" then all_overridden = false end
        end
        local msg = first_message(M.validate_seat(seat, occupancy[name]))
        if msg and seat and seat.kind == "ai" then
            reasons[#reasons + 1] = name .. ": " .. msg
        end
    end
    if ai_seats == 0 then
        return true, {}
    end
    local errors = M.validate_connection(config)
    if all_overridden then errors.model = nil end
    local fields = { "mode", "base_url", "model", "timeout_s" }
    for _, field in ipairs(fields) do
        if errors[field] then
            table.insert(reasons, 1, errors[field])
        end
    end
    return #reasons == 0, reasons
end

--- Settings a request for `seat` (or the default) should use. The seat's
-- model and timeout override the defaults when set. Never contains a key.
function M.effective(config, seat_name)
    local seat = seat_name and (config.seats or {})[seat_name] or nil
    local model = config.model
    local timeout = config.timeout_s
    local budget = "medium"
    if seat then
        if (seat.model or "") ~= "" then model = seat.model end
        if type(seat.timeout_s) == "number" then timeout = seat.timeout_s end
        budget = seat.budget or budget
    end
    return {
        mode = config.mode,
        base_url = config.base_url,
        model = model,
        timeout_s = timeout,
        budget = budget,
    }
end

---------------------------------------------------------------------------
-- Saved form (Global onSave JSON, audit D13)

local function saved_string(value, max_len)
    if type(value) ~= "string" then return "" end
    return value:sub(1, max_len)
end

local function saved_timeout(value)
    if type(value) == "number" and value == value and value >= M.MIN_TIMEOUT_S and value <= M.MAX_TIMEOUT_S then
        return value
    end
    return nil
end

--- The non-secret settings to persist, built from a whitelist. Invalid
-- timeouts are dropped (they reload as the default). No key fields, ever.
function M.to_saved(config)
    local seats = {}
    for name, seat in pairs(config.seats or {}) do
        if type(name) == "string" and type(seat) == "table" then
            seats[name] = {
                kind = contains(M.SEAT_KINDS, seat.kind) and seat.kind or "empty",
                model = saved_string(seat.model, M.MAX_MODEL_LENGTH),
                budget = contains(M.BUDGETS, seat.budget) and seat.budget or "medium",
                timeout_s = saved_timeout(seat.timeout_s),
            }
        end
    end
    return {
        schema = M.SCHEMA,
        mode = contains(M.MODES, config.mode) and config.mode or "local",
        preset = M.local_preset(config.preset) and config.preset or "other",
        base_url = saved_string(config.base_url, M.MAX_URL_LENGTH),
        model = saved_string(config.model, M.MAX_MODEL_LENGTH),
        timeout_s = saved_timeout(config.timeout_s),
        seats = seats,
    }
end

--- Rebuild a config from a saved table (or anything else: garbage gives the
-- defaults). Unknown fields, including any key-like field, are ignored.
function M.from_saved(saved)
    local config = M.defaults()
    if type(saved) ~= "table" or saved.schema ~= M.SCHEMA then
        return config
    end
    if contains(M.MODES, saved.mode) then config.mode = saved.mode end
    if M.local_preset(saved.preset) then config.preset = saved.preset end
    if type(saved.base_url) == "string" then
        config.base_url = saved.base_url:sub(1, M.MAX_URL_LENGTH)
    else
        config.base_url = M.default_base_url(config.mode, config.preset)
    end
    if type(saved.model) == "string" then config.model = saved.model:sub(1, M.MAX_MODEL_LENGTH) end
    config.timeout_s = saved_timeout(saved.timeout_s) or M.DEFAULT_TIMEOUT_S
    if type(saved.seats) == "table" then
        for name, seat in pairs(saved.seats) do
            if type(name) == "string" and type(seat) == "table" then
                config.seats[name] = {
                    kind = contains(M.SEAT_KINDS, seat.kind) and seat.kind or "empty",
                    model = saved_string(seat.model, M.MAX_MODEL_LENGTH),
                    budget = contains(M.BUDGETS, seat.budget) and seat.budget or "medium",
                    timeout_s = saved_timeout(seat.timeout_s),
                }
            end
        end
    end
    return config
end

return M
