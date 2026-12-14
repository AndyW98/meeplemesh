-- sdk/ui/host_panel.lua: controller for the host configuration panel (#4).
--
-- Pure Lua with injected dependencies; no TTS globals. mod/global.lua passes
-- in a `ui` adapter (wrapping TTS UI.setAttribute / UI.setValue) and routes
-- XML events here. The XML lives in mod/global.xml and uses the element ids
-- in M.IDS / M.seat_ids(); tests/spec/ui/global_xml_spec.lua checks they match.
--
-- Privacy (audit D10-D12):
--   * Every handler ignores players who are not the host (defence in depth;
--     the panel itself is visibility="Host").
--   * The API key, when in-TTS entry is enabled (OFF by default, gated on
--     probe P07), is kept in a private table outside the controller, read
--     only from onEndEdit, the field is cleared at once, and it is never put
--     in the saved settings, chat, log or panel text.
--
-- Extension point for #37 ("Connect a model" guided flow): register a
-- section with controller:add_section{...}. Sections own element ids under
-- their own prefix inside the reserved XML container M.IDS.connect_slot and
-- can update the connection settings with controller:update_connection().

local host_config = require("sdk.ui.host_config")
local tts_api = require("sdk.tts_api")
local seats = require("sdk.ui.seats")

local M = {}

M.IDS = {
    toggle = "mm_toggle",
    panel = "mm_panel",
    close = "mm_close",
    version = "mm_version",
    mode = "mm_mode",
    mode_hint = "mm_mode_hint",
    preset_row = "mm_preset_row",
    preset = "mm_preset",
    base_url = "mm_base_url",
    base_url_msg = "mm_base_url_msg",
    model = "mm_model",
    model_msg = "mm_model_msg",
    timeout = "mm_timeout",
    timeout_msg = "mm_timeout_msg",
    connect_slot = "mm_connect_slot",
    key_row = "mm_key_row",
    key = "mm_key",
    key_clear = "mm_key_clear",
    key_status = "mm_key_status",
    key_warning = "mm_key_warning",
    test = "mm_test",
    test_status = "mm_test_status",
    test_hint = "mm_test_hint",
    start_status = "mm_start_status",
}

M.COLORS = { error = "#FF6B6B", warning = "#FFC857", ok = "#8BE28B", info = "#CCCCCC" }

--- Element ids of one seat row.
function M.seat_ids(seat)
    local base = "mm_seat_" .. seat
    return {
        row = base,
        label = base .. "_label",
        kind = base .. "_kind",
        model = base .. "_model",
        budget = base .. "_budget",
        timeout = base .. "_timeout",
        info = base .. "_info",
    }
end

M.KEY_WARNING_DISABLED = "Typing an API key in TTS is turned off: TTS has no masked input and it is not yet "
    .. "verified that typed text stays out of saves and other players' games (probe P07). Use the "
    .. "MeepleMesh Connector or an endpoint that needs no key."
M.KEY_WARNING_ENABLED = "Warning: this field is NOT masked. The key is kept in memory only, never saved, "
    .. "and must be typed again after every load. Other programs on this computer can reach TTS's "
    .. "editor port."

M.CLASS_HINTS = {
    invalid_config = "Check the settings above.",
    network = "Is the server running and the URL right? Check TTS's network access (shield icon, bottom left).",
    timeout = "No answer in time. If Tabletop Simulator is still asking for network access (shield icon, "
        .. "bottom left), allow the address and test again; otherwise try a longer timeout.",
    auth = "The endpoint rejected the credentials.",
    rate_limit = "Rate limited by the provider. Wait and retry.",
    server = "The server reported an error.",
    malformed = "The reply was not understood.",
    empty = "The model returned an empty reply.",
    refusal = "The model refused the test prompt.",
}

local MAX_STATUS = 200

--- "host:port" of an http(s) URL, for telling the host which address TTS
-- asks about (the port defaults to 80/443). nil if the URL has no host.
function M.endpoint_label(url)
    if type(url) ~= "string" then return nil end
    local scheme, authority = url:match("^(%a[%w+.-]*)://([^/?#]+)")
    if not authority then return nil end
    authority = authority:gsub("^.*@", "") -- never show user:password@
    if authority == "" then return nil end
    if authority:match(":%d+$") then return authority end
    local port = scheme:lower() == "https" and "443" or "80"
    return authority .. ":" .. port
end

--- Hint shown while a connection test is pending (#58). TTS (v20.0.2 beta)
-- can hold a script's web request until the host answers its "Network
-- access" prompt (opened from a shield icon at the bottom left), and the Lua API exposes no state for that wait
-- (WebRequest has only is_done / is_error / error; audit WR-22), so the
-- hint is conditional.
function M.network_hint(label)
    local where = label or "this address"
    return "Still waiting? Tabletop Simulator may be asking for network access: click the shield icon at "
        .. "the bottom left of the screen and allow " .. where .. ". The test goes on once you answer."
end

--- Hint after a connection test timed out (#103): the request may have waited
-- on TTS's network prompt for the whole timeout, so say that before
-- suggesting a longer timeout.
function M.timeout_hint(label)
    if not label then return M.CLASS_HINTS.timeout end
    return "No answer in time. If Tabletop Simulator is still asking for network access (shield icon, "
        .. "bottom left), allow " .. label .. " and test again; otherwise try a longer timeout."
end

--- Seat readiness and connection state in one line (#103). Valid settings are
-- not the same as a working connection: a failed or missing test is said.
-- Returns text, level ("ok", "warning", "error", "info").
M.READY_TEXT = {
    ok = { "AI seats: ready (connection tested)", "ok" },
    idle = { "AI seats: settings valid, connection not tested yet", "warning" },
    testing = { "AI seats: settings valid, testing the connection...", "info" },
    failed = { "AI seats: settings valid, but the connection test failed", "error" },
}

--- The line a game panel shows while the AI is paused and could start (#103).
M.PAUSED_READY_TEXT = {
    ok = { "AI ready: press Start AI to let the AI seats play.", "warning" },
    idle = { "AI ready, but the connection is not tested yet: press Test connection, or Start AI to try it.",
        "warning" },
    testing = { "Connection test running: wait for its result, then press Start AI.", "info" },
    failed = { "The last connection test failed: fix the connection or test again before Start AI.", "error" },
}

-- Secrets live here, keyed weakly by controller, so they are not reachable
-- by walking or serializing the controller table.
local secrets = setmetatable({}, { __mode = "k" })

--- Is `player` the host? TTS passes the clicking Player instance (a userdata,
-- audit LUA-12) to XML UI handlers, but the handlers are Lua globals, so
-- another script in the same game could call them with a forged argument
-- such as `{ host = true }` (audit SA-2). The argument's own `host` flag is
-- therefore not enough: when `current_host` (opts) names the real host, the
-- argument must match it - same kind of value (userdata if the real host is
-- one), same colour and, when known, the same steam_id. If no host can be
-- found (Player API missing), the flag alone decides, as before.
-- Limitation: a script can pass the real host's own Player instance (any
-- script can read Player[colour]); TTS has no isolation between scripts.
local function is_host(self, player)
    if tts_api.field(player, "host") ~= true then return false end -- players are userdata in TTS
    local find = self and self.current_host
    if type(find) ~= "function" then return true end
    local ok, real = pcall(find)
    if not ok or real == nil then return true end
    if type(real) == "userdata" and type(player) ~= "userdata" then return false end
    local color = tts_api.field(player, "color")
    if type(color) ~= "string" or color ~= tts_api.field(real, "color") then return false end
    local real_id = tts_api.field(real, "steam_id")
    if real_id ~= nil and tts_api.field(player, "steam_id") ~= real_id then return false end
    return true
end

local function bool(v) return v and "true" or "false" end

--- Replace every occurrence of `secret` in `text` (plain match).
local function redact(text, secret)
    text = tostring(text or "")
    if secret and secret ~= "" then
        local out, start = {}, 1
        while true do
            local i, j = text:find(secret, start, true)
            if not i then break end
            out[#out + 1] = text:sub(start, i - 1)
            out[#out + 1] = "[redacted]"
            start = j + 1
        end
        out[#out + 1] = text:sub(start)
        text = table.concat(out)
    end
    if #text > MAX_STATUS then text = text:sub(1, MAX_STATUS) .. "..." end
    return text
end

M.redact = redact

local Controller = {}
Controller.__index = Controller

--- Create a controller.
-- opts.ui               required: { set_attribute = fn(id, attr, value), set_value = fn(id, text) }
-- opts.version          table with describe() (sdk.version)
-- opts.test_connection  optional fn(config, callback): see #3's contract
-- opts.seat_list        optional list of seat names (default: TTS colours)
-- opts.allow_key_entry  optional, default false (gated on probe P07, D12)
-- opts.saved            optional saved table from a previous onSave
-- opts.players          optional seated players ({color=..., name=...}); new
--                       seats start as Human where someone sits, else Empty
-- opts.current_host     optional fn() -> the real host's Player instance (or
--                       nil), used to check the player passed to handlers
function M.new(opts)
    assert(type(opts) == "table" and type(opts.ui) == "table", "host_panel.new needs opts.ui")
    local seat_list, err = seats.normalize_seat_list(opts.seat_list, seats.DEFAULT_SEATS)
    if not seat_list then
        error("host_panel: " .. err, 2)
    end
    local self = setmetatable({}, Controller)
    self.ui = opts.ui
    self.version = opts.version
    self.test_connection = opts.test_connection
    self.allow_key_entry = opts.allow_key_entry == true
    self.current_host = opts.current_host
    self.seat_list = seat_list
    self.config = host_config.from_saved(opts.saved)
    self.occupied = {}
    self.panel_open = false
    self.test = { state = "idle", text = "Not tested yet", level = "info" }
    self.generation = 0
    self.sections = {}
    self.applied = {}
    self:set_players(opts.players or {})
    return self
end

---------------------------------------------------------------------------
-- State

--- Seated players changed: `players` is a list of {color=..., name=...};
-- `exclude` is an optional colour to treat as empty.
function Controller:set_players(players, exclude)
    self.occupied = seats.occupancy(players, self.seat_list, exclude)
    seats.ensure(self.config, self.seat_list, self.occupied)
end

--- Non-secret settings for onSave (audit D13).
function Controller:saved()
    return host_config.to_saved(self.config)
end

function Controller:has_key()
    return secrets[self] ~= nil
end

--- True if `text` contains the in-memory API key. Never returns the key;
-- used by the save secret scan (sdk/state/persist.lua is_secret).
function Controller:leaks_key(text)
    local key = secrets[self]
    if not key or type(text) ~= "string" or #key < 4 then return false end
    return string.find(text, key, 1, true) ~= nil
end

--- The config a provider request should use, for `seat` or the default.
-- Adds the in-memory key only in custom mode (local: no key; connector:
-- the Connector holds the key), and only to an https or loopback URL.
function Controller:request_config(seat)
    local cfg = host_config.effective(self.config, seat)
    if self.config.mode == "custom" and secrets[self] and host_config.key_allowed(cfg.base_url) then
        cfg.api_key = secrets[self]
    end
    return cfg
end

--- For #5: can AI seats start? Returns ok, reasons.
function Controller:can_start()
    return host_config.can_start(self.config, self.seat_list, self.occupied)
end

--- Connection state from the last test: "ok", "failed", "testing" or "idle"
-- (not tested since the settings last changed). "invalid" counts as failed.
function Controller:connection_state()
    local state = self.test and self.test.state or "idle"
    if state == "invalid" then return "failed" end
    if state == "ok" or state == "failed" or state == "testing" then return state end
    return "idle"
end

--- The paused-and-ready line for a game panel (#103): text, level.
function Controller:paused_ready_text()
    local entry = M.PAUSED_READY_TEXT[self:connection_state()]
    return entry[1], entry[2]
end

--- Invalidate an in-flight connection test (settings changed or reload).
function Controller:invalidate_test(text)
    if self.test.state == "testing" then
        self.generation = self.generation + 1
        self.test = { state = "idle", text = text or "Settings changed: test again", level = "info" }
    elseif self.test.state ~= "idle" then
        self.test = { state = "idle", text = text or "Settings changed: test again", level = "info" }
    end
end

--- For sections (#37): change connection fields. `patch` may hold mode,
-- base_url and model. Returns true if anything changed.
function Controller:update_connection(patch)
    local changed = false
    if patch.mode and patch.mode ~= self.config.mode then
        changed = host_config.set_mode(self.config, patch.mode) or changed
    end
    if patch.base_url and patch.base_url ~= self.config.base_url then
        host_config.set_base_url(self.config, patch.base_url)
        changed = true
    end
    if patch.model and patch.model ~= self.config.model then
        self.config.model = host_config.trim(patch.model)
        changed = true
    end
    if changed then self:invalidate_test() end
    return changed
end

--- Register a panel section (#37). `section` fields:
--   owns(id) -> bool            ids this section handles
--   on_click(ctrl, player, id)  optional
--   on_end_edit(ctrl, player, value, id)  optional
--   render(ctrl, desired)       optional; add {id = {attr = value}} entries
-- Handlers are only called for the host.
function Controller:add_section(section)
    assert(type(section) == "table" and type(section.owns) == "function", "section needs owns(id)")
    self.sections[#self.sections + 1] = section
end

local function section_for(self, id)
    for _, s in ipairs(self.sections) do
        if s.owns(id) then return s end
    end
    return nil
end

---------------------------------------------------------------------------
-- Events (routed from mod/global.lua). All return true if handled.

function Controller:toggle(player, open)
    if not is_host(self, player) then return false end
    if open == nil then open = not self.panel_open end
    self.panel_open = open
    self:render()
    return true
end

local function seat_from_id(self, id)
    for _, name in ipairs(self.seat_list) do
        local ids = M.seat_ids(name)
        for field, element in pairs(ids) do
            if element == id then return name, field end
        end
    end
    return nil
end

function Controller:on_click(player, id)
    if not is_host(self, player) then return false end
    local section = section_for(self, id)
    if section then
        if section.on_click then section.on_click(self, player, id) end
        self:render()
        return true
    end
    local IDS = M.IDS
    if id == IDS.toggle then return self:toggle(player)
    elseif id == IDS.close then return self:toggle(player, false)
    elseif id == IDS.mode then
        host_config.set_mode(self.config, host_config.cycle(host_config.MODES, self.config.mode))
        self:invalidate_test()
    elseif id == IDS.preset then
        local ids = {}
        for i, p in ipairs(host_config.LOCAL_PRESETS) do ids[i] = p.id end
        host_config.set_preset(self.config, host_config.cycle(ids, self.config.preset))
        self:invalidate_test()
    elseif id == IDS.test then
        self:start_test()
    elseif id == IDS.key_clear then
        secrets[self] = nil
        self:invalidate_test()
    else
        local seat, field = seat_from_id(self, id)
        if not seat then return false end
        local entry = self.config.seats[seat]
        if field == "kind" then
            entry.kind = host_config.cycle(host_config.SEAT_KINDS, entry.kind)
        elseif field == "budget" then
            entry.budget = host_config.cycle(host_config.BUDGETS, entry.budget)
        else
            return false
        end
    end
    self:render()
    return true
end

function Controller:on_end_edit(player, value, id)
    if not is_host(self, player) then return false end
    local section = section_for(self, id)
    if section then
        if section.on_end_edit then section.on_end_edit(self, player, value, id) end
        self:render()
        return true
    end
    local IDS = M.IDS
    value = tostring(value or "")
    if id == IDS.base_url then
        host_config.set_base_url(self.config, value)
        self:invalidate_test()
    elseif id == IDS.model then
        self.config.model = host_config.trim(value)
        self:invalidate_test()
    elseif id == IDS.timeout then
        self.config.timeout_s = host_config.parse_timeout(value, false)
        self:invalidate_test()
    else
        local seat, field = seat_from_id(self, id)
        if not seat then return false end
        local entry = self.config.seats[seat]
        if field == "model" then
            entry.model = host_config.trim(value)
        elseif field == "timeout" then
            entry.timeout_s = host_config.parse_timeout(value, true)
        else
            return false
        end
    end
    self:render()
    return true
end

--- Key field onEndEdit. The field is cleared first, whoever typed and
-- whatever the flag says; the value is kept only if entry is enabled, the
-- typist is the host and the mode is custom.
function Controller:on_key_end_edit(player, value, id)
    if id ~= M.IDS.key then return false end
    self.ui.set_attribute(M.IDS.key, "text", "")
    self.applied[M.IDS.key .. "\0text"] = ""
    if not self.allow_key_entry or not is_host(self, player) or self.config.mode ~= "custom" then
        return false
    end
    local key = host_config.trim(tostring(value or ""))
    if key ~= "" then
        secrets[self] = key
        self:invalidate_test()
    end
    self:render()
    return true
end

---------------------------------------------------------------------------
-- Connection test (non-blocking; the provider answers through a callback)

local function describe_result(result, secret, label)
    if type(result) ~= "table" then
        return "Test failed: no result", "error"
    end
    if result.ok then
        local text = "Connected"
        if result.model then text = text .. " to " .. redact(result.model, secret) end
        if type(result.latency_ms) == "number" then
            text = text .. " in " .. math.floor(result.latency_ms + 0.5) .. " ms"
        end
        return text, "ok"
    end
    local err = type(result.error) == "table" and result.error or {}
    local class = M.CLASS_HINTS[err.class] and err.class or "unknown"
    local text = "Failed (" .. class .. ")"
    if err.message and err.message ~= "" then
        text = text .. ": " .. redact(err.message, secret)
    end
    if class == "timeout" then
        -- #103: TTS can hold the request until the host answers its network prompt, and the
        -- Lua API cannot tell (audit WR-22), so a timeout names the address to allow first.
        text = text .. " " .. M.timeout_hint(label)
    elseif M.CLASS_HINTS[class] then
        text = text .. " " .. M.CLASS_HINTS[class]
    end
    return redact(text, secret), "error"
end

function Controller:start_test(player)
    if player ~= nil and not is_host(self, player) then return false end
    if self.test.state == "testing" then return false end
    local errors = host_config.validate_connection(self.config)
    if host_config.first_message(errors) then
        self.test = { state = "invalid", text = "Fix the highlighted fields first", level = "error" }
        self:render()
        return false
    end
    if type(self.test_connection) ~= "function" then
        self.test = { state = "failed", text = "Connection test is not available in this build", level = "error" }
        self:render()
        return false
    end
    self.generation = self.generation + 1
    local generation, done = self.generation, false
    self.test = { state = "testing", text = "Testing connection...", level = "info" }
    self:render()
    local function finish(result)
        if done then return end
        done = true
        if generation ~= self.generation then return end -- stale: settings changed
        local text, level = describe_result(result, secrets[self], M.endpoint_label(self.config.base_url))
        self.test = { state = level == "ok" and "ok" or "failed", text = text, level = level }
        self:render()
    end
    local ok = pcall(self.test_connection, self:request_config(nil), finish)
    if not ok then
        -- The provider's error text is not shown: it could contain request details.
        finish({ ok = false, error = { class = "invalid_config", message = "The test could not start" } })
    end
    return true
end

---------------------------------------------------------------------------
-- Rendering: desired attribute values, applied as a diff

local function set(desired, id, attr, value)
    desired[id] = desired[id] or {}
    desired[id][attr] = value
end

local function message(desired, id, err, warn)
    if err then
        set(desired, id, "value", err)
        set(desired, id, "color", M.COLORS.error)
        set(desired, id, "active", "true")
    elseif warn then
        set(desired, id, "value", warn)
        set(desired, id, "color", M.COLORS.warning)
        set(desired, id, "active", "true")
    else
        set(desired, id, "value", "")
        set(desired, id, "active", "false")
    end
end

local function timeout_text(value)
    if value == nil then return "" end
    return tostring(value)
end

--- Desired state of every element: { [id] = { [attr] = string } }.
-- attr "value" means element text (UI.setValue); others are attributes.
-- Button labels use the "text" attribute: in TTS UI.setValue does not
-- relabel a Button (audit UI-15, #56).
function Controller:desired()
    local IDS, cfg, d = M.IDS, self.config, {}
    set(d, IDS.panel, "active", bool(self.panel_open))
    set(d, IDS.version, "value", self.version and self.version.describe() or "")

    set(d, IDS.mode, "text", host_config.MODE_LABELS[cfg.mode] or "?")
    local hints = {
        ["local"] = "Runs a model server on this computer, e.g. Ollama or LM Studio. No key needed.",
        connector = "Your provider key stays in the MeepleMesh Connector on this computer, never in TTS.",
        custom = "Any OpenAI-compatible endpoint. For experts.",
    }
    set(d, IDS.mode_hint, "value", hints[cfg.mode] or "")
    set(d, IDS.preset_row, "active", bool(cfg.mode == "local"))
    local preset = host_config.local_preset(cfg.preset)
    set(d, IDS.preset, "text", preset and preset.label or "Other local URL")
    -- Reserved for #37's guided Connector setup; shown in connector mode.
    set(d, IDS.connect_slot, "active", bool(cfg.mode == "connector"))

    local errors, warnings = host_config.validate_connection(cfg)
    set(d, IDS.base_url, "text", cfg.base_url or "")
    message(d, IDS.base_url_msg, errors.base_url, warnings.base_url)
    set(d, IDS.model, "text", cfg.model or "")
    message(d, IDS.model_msg, errors.model, nil)
    set(d, IDS.timeout, "text", timeout_text(cfg.timeout_s))
    message(d, IDS.timeout_msg, errors.timeout_s, nil)

    -- Key row: only custom mode needs a key, and only if entry is enabled.
    set(d, IDS.key_warning, "active", bool(cfg.mode == "custom"))
    set(d, IDS.key_warning, "value", self.allow_key_entry and M.KEY_WARNING_ENABLED or M.KEY_WARNING_DISABLED)
    set(d, IDS.key_row, "active", bool(self.allow_key_entry and cfg.mode == "custom"))
    set(d, IDS.key_status, "value", self:has_key()
        and "Key set for this session (memory only)" or "No key set")

    set(d, IDS.test, "interactable", bool(self.test.state ~= "testing"))
    set(d, IDS.test_status, "value", self.test.text)
    set(d, IDS.test_status, "color", M.COLORS[self.test.level] or M.COLORS.info)
    local testing = self.test.state == "testing"
    set(d, IDS.test_hint, "active", bool(testing))
    set(d, IDS.test_hint, "value", testing and M.network_hint(M.endpoint_label(cfg.base_url)) or "")

    for _, name in ipairs(self.seat_list) do
        local ids, seat = M.seat_ids(name), cfg.seats[name]
        local seat_errors = host_config.validate_seat(seat, self.occupied[name])
        set(d, ids.row, "active", "true")
        set(d, ids.label, "value", name)
        set(d, ids.kind, "text", host_config.SEAT_KIND_LABELS[seat.kind] or "?")
        local ai = seat.kind == "ai"
        set(d, ids.model, "text", seat.model or "")
        set(d, ids.model, "interactable", bool(ai))
        set(d, ids.budget, "text", host_config.BUDGET_LABELS[seat.budget] or "?")
        set(d, ids.budget, "interactable", bool(ai))
        set(d, ids.timeout, "text", timeout_text(seat.timeout_s))
        set(d, ids.timeout, "interactable", bool(ai))
        local info, level = seats.describe(seat, self.occupied[name])
        local err = host_config.first_message(seat_errors)
        if err and ai and level ~= "error" then info, level = err, "error" end
        set(d, ids.info, "value", info)
        set(d, ids.info, "color", M.COLORS[level] or M.COLORS.info)
    end
    -- Rows for colours the seat list does not use are hidden.
    for _, name in ipairs(seats.DEFAULT_SEATS) do
        if not d[M.seat_ids(name).row] then
            set(d, M.seat_ids(name).row, "active", "false")
        end
    end

    local ok, reasons = self:can_start()
    if ok then
        local entry = M.READY_TEXT[self:connection_state()]
        set(d, IDS.start_status, "value", entry[1])
        set(d, IDS.start_status, "color", M.COLORS[entry[2]] or M.COLORS.info)
    else
        set(d, IDS.start_status, "value", "AI seats can't start: " .. reasons[1]
            .. (#reasons > 1 and (" (+" .. (#reasons - 1) .. " more)") or ""))
        set(d, IDS.start_status, "color", M.COLORS.error)
    end

    for _, s in ipairs(self.sections) do
        if s.render then s.render(self, d) end
    end
    return d
end

--- Retire this controller (onLoad after a rewind or reload creates a new
-- one): late connection-test results and events no longer touch the UI, and
-- the in-memory key is dropped (audit D15).
function Controller:dispose()
    self.disposed = true
    self.generation = self.generation + 1
    secrets[self] = nil
end

--- Apply what changed since the last render. Returns the number of calls.
-- Element text ("value") is applied before attributes, ids in sorted order,
-- so the call sequence is deterministic.
function Controller:render()
    if self.disposed then return 0 end
    local d = self:desired()
    local ids = {}
    for id in pairs(d) do ids[#ids + 1] = id end
    table.sort(ids)
    local calls = 0
    for _, id in ipairs(ids) do
        local attrs = {}
        for attr in pairs(d[id]) do attrs[#attrs + 1] = attr end
        table.sort(attrs, function(a, b)
            if a == "value" or b == "value" then return a == "value" and b ~= "value" end
            return a < b
        end)
        for _, attr in ipairs(attrs) do
            local value, cache = d[id][attr], id .. "\0" .. attr
            if self.applied[cache] ~= value then
                if attr == "value" then
                    self.ui.set_value(id, value)
                else
                    self.ui.set_attribute(id, attr, value)
                end
                self.applied[cache] = value
                calls = calls + 1
            end
        end
    end
    return calls
end

--- Forget what was applied (after the UI was rebuilt) and render everything.
function Controller:refresh()
    self.applied = {}
    return self:render()
end

return M
