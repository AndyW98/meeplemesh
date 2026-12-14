-- sdk/ui/connect_flow.lua: the guided "Connect a model" setup flow (#37).
--
-- A section of the host panel (sdk/ui/host_panel.lua, controller:add_section).
-- It offers three plain-language choices; "Cloud provider" walks the host through
-- getting, starting and setting up the MeepleMesh Connector, detects it on its own
-- (polling the loopback status endpoint while the flow is open) and then fills in
-- the connection settings from what the Connector reports.
--
-- TTS cannot start programs or (as far as its documentation says) open a web page in
-- the system browser (audit LUA-4/LUA-5, probe P09), so the download address is
-- shown as text the host can copy. Nothing secret passes through here: the
-- Connector only reports "key configured" flags.
--
-- Element ids: M.IDS (all under mm_flow_ / mm_connect_), see mod/global.xml.
-- Lua 5.2 / MoonSharp only (audit D2).

local client_mod = require("sdk.connector.client")
local tts_api = require("sdk.tts_api")
local host_config = require("sdk.ui.host_config")

local M = {}

M.POLL_S = 3 -- modest: one loopback request per candidate port at most

M.IDS = {
    open = "mm_connect_open",
    summary = "mm_connect_summary",
    panel = "mm_flow",
    close = "mm_flow_close",
    choices = "mm_flow_choices",
    choose_local = "mm_flow_choose_local",
    choose_cloud = "mm_flow_choose_cloud",
    choose_custom = "mm_flow_choose_custom",
    cloud = "mm_flow_cloud",
    steps = "mm_flow_steps",
    step1 = "mm_flow_step1",
    step2 = "mm_flow_step2",
    step3 = "mm_flow_step3",
    step4 = "mm_flow_step4",
    url = "mm_flow_url",
    status = "mm_flow_status",
    next = "mm_flow_next",
    providers = "mm_flow_providers",
    settings_row = "mm_flow_settings_row",
    settings_url = "mm_flow_settings_url",
    connected_row = "mm_flow_connected_row",
    provider = "mm_flow_provider",
    model = "mm_flow_model",
    retry = "mm_flow_retry",
    test = "mm_flow_test",
    test_status = "mm_flow_test_status",
    done = "mm_flow_done",
    back = "mm_flow_back",
    -- Model picker: a search field and a page of matching models.
    picker = "mm_flow_model_picker",
    search = "mm_flow_model_search",
    picker_count = "mm_flow_model_count",
    picker_prev = "mm_flow_model_prev",
    picker_next = "mm_flow_model_next",
}

--- Rows in one page of the model picker; the option buttons are mm_flow_model_opt_1..N.
M.PICKER_ROWS = 8
for i = 1, M.PICKER_ROWS do M.IDS["model_opt_" .. i] = "mm_flow_model_opt_" .. i end

--- Models whose id holds every word of the query (case-insensitive, plain text).
function M.filter_models(list, query)
    local words = {}
    for w in tostring(query or ""):lower():gmatch("%S+") do words[#words + 1] = w end
    local out = {}
    for _, id in ipairs(list or {}) do
        local lower, ok = id:lower(), true
        for _, w in ipairs(words) do
            if not lower:find(w, 1, true) then
                ok = false
                break
            end
        end
        if ok then out[#out + 1] = id end
    end
    return out
end

M.COLORS = { error = "#FF6B6B", warning = "#FFC857", ok = "#8BE28B", info = "#CCCCCC" }
M.PICKER_TEXT, M.PICKER_CURRENT = "#E6E9EF", "#8AB4F8" -- picker rows; the current model in accent

M.STEPS = {
    "1. Get the MeepleMesh Connector. Copy this address into your web browser and download the "
        .. "Connector for your computer (Windows, Mac or Linux):",
    "2. Open the downloaded file. Your computer may warn you because the Connector is not signed; "
        .. "the guide \"Connect a cloud model\" shows what to click. Leave its window open while you play.",
    "3. A page opens in your web browser. Choose your provider, paste your API key and click Save. "
        .. "The key stays on your computer and never enters Tabletop Simulator.",
    "4. Come back here. This panel finds the Connector by itself in a few seconds.",
}

-- #58: TTS (v20.0.2 beta) may hold the request to the Connector until the
-- host answers its separate "Network access" prompt; the Lua API shows no
-- state for that wait, so pending states carry this conditional hint.
M.NETWORK_HINT = "Still waiting? Tabletop Simulator may be asking for network access: click the shield icon at "
    .. "the bottom left of the screen and allow " .. client_mod.HOST .. " (port " .. client_mod.DEFAULT_PORT
    .. "). The check goes on once you answer."

-- #86/#87: the probe's first port did not answer (TTS holds the request while
-- its network-access prompt is open; Lua sees no callback until the timeout).
-- That is shown as waiting for the host, never as "not running". "%p" = port.
M.WAITING_STATUS = "Waiting for Tabletop Simulator: click Allow in its network prompt."
M.WAITING_NEXT = "Tabletop Simulator asks before a mod connects to " .. client_mod.HOST .. " (port %p). "
    .. "If you do not see the prompt, click the shield icon at the bottom left of the screen, next to chat. "
    .. "Nothing to allow? Check that the Connector is running (steps 1 and 2 below)."

-- state -> { level, status text, next step } ("%s" = provider label)
M.STATES = {
    idle = { "info", "Not checked yet.", "Click Check again." },
    searching = { "info", "Looking for the MeepleMesh Connector on this computer...", M.NETWORK_HINT },
    waiting_permission = { "warning", M.WAITING_STATUS, M.WAITING_NEXT },
    not_running = { "warning", "The Connector is not running yet.",
        "Follow steps 1 and 2 below. This panel checks again every few seconds." },
    tts_blocked = { "error", "Tabletop Simulator blocked the connection to the Connector on this computer.",
        "Your TTS version may not allow connections to 127.0.0.1. See \"TTS blocks the Connector\" in the "
            .. "\"Connect a cloud model\" guide. Meanwhile, use a local model or the advanced option." },
    incompatible = { "error", "This Connector is newer than this MeepleMesh mod.",
        "Update the MeepleMesh mod, or download the Connector from the same release as the mod." },
    no_key = { "warning", "The Connector is running, but no API key is saved yet.",
        "Step 3: in the Connector page in your web browser, choose your provider, paste your key and click "
            .. "Save. If you closed the page, copy the address below into your browser." },
    checking = { "info", "Connector found. Checking your key with %s...", M.NETWORK_HINT },
    key_rejected = { "error", "%s rejected the API key saved in the Connector.",
        "Copy a fresh key from your provider's website, paste it on the Connector page (address below) "
            .. "and click Save. This panel notices the new key by itself." },
    unreachable = { "error", "The Connector is running, but cannot reach %s.",
        "Check your internet connection, firewall or antivirus. This panel tries again every few seconds." },
    provider_error = { "error", "%s answered with an error.",
        "Wait a minute and click Check again. If it keeps happening, copy diagnostics from the Connector page." },
    connected = { "ok", "Connected through the MeepleMesh Connector.",
        "Pick a provider and model below, then click Test connection or Done." },
}

-- States that keep polling while the flow is open.
local POLLING = { waiting_permission = true, not_running = true, tts_blocked = true, incompatible = true, no_key = true,
    key_rejected = true, unreachable = true, provider_error = true, searching = true }

local function bool(v) return v and "true" or "false" end

local Flow = {}
Flow.__index = Flow

--- Create the flow. opts (all optional):
--   client  sdk.connector.client instance (default: a new one over WebRequest)
--   wait    table with time(fn, s) / stop(id) (default: TTS Wait)
--   saved   table from flow:saved() in a previous onSave
function M.new(opts)
    opts = opts or {}
    local saved = type(opts.saved) == "table" and opts.saved or {}
    local self = setmetatable({}, Flow)
    self.client = opts.client or client_mod.new({ wait = opts.wait })
    self.wait = opts.wait
    self.open = false
    self.view = "choices"
    self.state = "idle"
    self.generation = 0
    self.timer = nil
    self.seen = saved.seen == true
    self.port = type(saved.port) == "number" and saved.port or nil
    self.provider = type(saved.provider) == "string" and saved.provider:match("^[%w_%-]+$") and saved.provider or nil
    self.status = nil
    self.models = {}
    self.picker_open = false
    self.search = ""
    self.page = 1
    self.checked_for = nil
    self.message = nil
    self.waiting_port = nil
    return self
end

--- The models matching the search, and the page clamped to them.
function Flow:picker_page()
    local matches = M.filter_models(self.models, self.search)
    local pages = math.max(1, math.ceil(#matches / M.PICKER_ROWS))
    if self.page > pages then self.page = pages end
    if self.page < 1 then self.page = 1 end
    return matches, pages
end

--- Non-secret state for onSave.
function Flow:saved()
    return { seen = self.seen, port = self.port, provider = self.provider }
end

function Flow:wait_api()
    local w = self.wait or rawget(_G, "Wait")
    if type(tts_api.field(w, "time")) == "function" then return w end -- userdata in TTS
    return nil
end

function Flow:stop_polling()
    if self.timer then
        local w = self:wait_api()
        if w and w.stop then pcall(w.stop, self.timer) end
        self.timer = nil
    end
end

function Flow:provider_label(id)
    for _, p in ipairs(self.status and self.status.providers or {}) do
        if p.id == id then return p.label end
    end
    return id or "your provider"
end

function Flow:configured()
    return client_mod.configured(self.status)
end

--- Pick the provider to use: the saved one if it still has a key, else the
-- Connector's default if it has one, else the first with a key.
function Flow:pick_provider()
    local list = self:configured()
    local function has(id)
        for _, p in ipairs(list) do
            if p.id == id then return p end
        end
        return nil
    end
    return has(self.provider) or has(self.status and self.status.default_provider) or list[1]
end

---------------------------------------------------------------------------
-- Detection

function Flow:schedule(ctrl)
    self:stop_polling()
    if not self.open or self.view ~= "cloud" or not POLLING[self.state] then return end
    local w = self:wait_api()
    if not w then return end
    local generation = self.generation
    self.timer = w.time(function()
        self.timer = nil
        if generation == self.generation then self:poll(ctrl, false, true) end
    end, M.POLL_S)
end

function Flow:apply_connection(ctrl, entry)
    local patch = { mode = "connector", base_url = client_mod.base_url(self.port, entry.id) }
    local current = ctrl.config.model
    local model = self.chosen_model
    if not model or model == "" then
        model = (current ~= "" and self.connected_provider == entry.id) and current or entry.default_model
    end
    if model and model ~= "" then patch.model = model end
    ctrl:update_connection(patch)
    self.connected_provider = entry.id
end

function Flow:after_check(ctrl, entry, result)
    local r = result.result
    self.message = result.message
    if r == "ok" or r == "unverified" then
        self.state = "connected"
        self.verified = r == "ok"
        self.seen = true
        self:apply_connection(ctrl, entry)
        if r == "ok" then
            local generation = self.generation
            self.client:models(self.port, entry.id, function(list)
                if generation ~= self.generation then return end
                self.models = list
                ctrl:render()
            end)
        end
    elseif r == "key_rejected" then
        self.state = "key_rejected"
    elseif r == "unreachable" or r == "timeout" then
        self.state = "unreachable"
    elseif r == "no_key" then
        self.state = "no_key"
    else
        self.state = "provider_error"
    end
end

--- State for a probe that found no Connector. "not_running" only when the
-- first port answered (e.g. connection refused); a first port that only timed
-- out means TTS is probably waiting for the host to allow it (#87).
function Flow:not_found_state(found)
    if found.blocked then return "tts_blocked" end
    if found.incompatible then return "incompatible" end
    if found.waiting then
        self.waiting_port = found.port
        return "waiting_permission"
    end
    return "not_running"
end

--- probe() notice: the first port has not answered for a few seconds.
function Flow:on_probe_wait(ctrl, generation, port)
    if generation ~= self.generation or self.state == "connected" then return end
    self.waiting_port = port
    self.state = "waiting_permission"
    ctrl:render()
end

--- One detection round: find the Connector, then check the chosen provider's key.
-- `auto` (the timer's re-checks): a quick probe that tries the other ports only
-- when another program holds the first one (#105).
function Flow:poll(ctrl, fresh, auto)
    self.generation = self.generation + 1
    local generation = self.generation
    self.client:probe(self.port, function(found)
        if generation ~= self.generation then return end
        if not found.found then
            self.status = nil
            self.checked_for = nil
            self.state = self:not_found_state(found)
            self:schedule(ctrl)
            ctrl:render()
            return
        end
        self.port = found.port
        self.status = found.status
        local entry = self:pick_provider()
        if not entry then
            self.state = "no_key"
            self.checked_for = nil
            self:schedule(ctrl)
            ctrl:render()
            return
        end
        self.provider = entry.id
        local key = entry.id .. "@" .. tostring(found.port)
        if self.state == "connected" and self.checked_for == key and not fresh then
            ctrl:render()
            return
        end
        if self.checked_for ~= key then self.state = "checking" end
        ctrl:render()
        self.client:check(found.port, entry.id, fresh, function(result)
            if generation ~= self.generation then return end
            self.checked_for = key
            self:after_check(ctrl, entry, result)
            self:schedule(ctrl)
            ctrl:render()
        end)
    end, function(port) self:on_probe_wait(ctrl, generation, port) end, { quick = auto == true })
end

---------------------------------------------------------------------------
-- Opening and closing

--- Open the flow (from the "Setup guide" button, or automatically on first use).
-- In Connector mode it goes straight to the Connector view and checks at once,
-- so a returning host with the Connector running lands on "Connected".
function Flow:open_flow(ctrl)
    self.open = true
    if ctrl.config.mode == "connector" then
        self:show_cloud(ctrl, false)
    else
        self.view = "choices"
    end
end

function Flow:close_flow()
    self.open = false
    self.generation = self.generation + 1
    self:stop_polling()
end

function Flow:show_cloud(ctrl, fresh)
    self.view = "cloud"
    if self.state ~= "connected" then self.state = "searching" end
    self:poll(ctrl, fresh)
end

--- Called by mod/global.lua after the host opened the panel: the first time
-- (nothing set up in this save yet) the flow opens by itself.
function Flow:on_panel_opened(ctrl)
    if ctrl.panel_open and not self.seen and not self.open then
        self:open_flow(ctrl)
        ctrl:render()
        return true
    end
    return false
end

--- On load in Connector mode: one quiet check, so a Connector that moved to
-- another port is found again. Does not open the flow.
function Flow:refresh_on_load(ctrl)
    if ctrl.config.mode ~= "connector" then return end
    local saved_port, saved_provider = client_mod.parse_base_url(ctrl.config.base_url)
    self.generation = self.generation + 1
    local generation = self.generation
    self.client:probe(saved_port or self.port, function(found)
        if generation ~= self.generation then return end
        if not found.found then
            self.state = self:not_found_state(found)
            ctrl:render()
            return
        end
        self.port, self.status = found.port, found.status
        if saved_port and saved_port ~= found.port then
            ctrl:update_connection({ base_url = client_mod.base_url(found.port, saved_provider) })
        end
        local entry = self:pick_provider()
        self.state = entry and "found" or "no_key"
        ctrl:render()
    end, function(port) self:on_probe_wait(ctrl, generation, port) end)
end

function Flow:dispose()
    self:close_flow()
    self.client:cancel_all()
end

---------------------------------------------------------------------------
-- Events (host only; host_panel checks the player)

local function cycle(list, current)
    if #list == 0 then return nil end
    for i, v in ipairs(list) do
        if v == current then return list[(i % #list) + 1] end
    end
    return list[1]
end

-- Model picker clicks. Returns true when id was one of its controls.
function Flow:on_picker_click(ctrl, id)
    local IDS = M.IDS
    if id == IDS.model then
        self.picker_open = #self.models > 0 and not self.picker_open
        self.page = 1
    elseif id == IDS.picker_prev then
        self.page = self.page - 1
    elseif id == IDS.picker_next then
        self.page = self.page + 1
    else
        local row = tonumber(tostring(id):match("^mm_flow_model_opt_(%d+)$"))
        if not row then return false end
        local matches = self:picker_page()
        local choice = matches[(self.page - 1) * M.PICKER_ROWS + row]
        if choice then
            self.chosen_model = choice
            self.picker_open = false
            ctrl:update_connection({ model = choice })
        end
    end
    return true
end

function Flow:on_click(ctrl, _player, id)
    local IDS = M.IDS
    if id == IDS.open then
        self:open_flow(ctrl)
    elseif id == IDS.close or id == IDS.done then
        if id == IDS.done then self.seen = true end
        self:close_flow()
    elseif id == IDS.back then
        self:stop_polling()
        self.generation = self.generation + 1
        self.view = "choices"
    elseif id == IDS.choose_local then
        ctrl:update_connection({ mode = "local" })
        self.seen = true
        self:close_flow()
    elseif id == IDS.choose_custom then
        ctrl:update_connection({ mode = "custom" })
        self.seen = true
        self:close_flow()
    elseif id == IDS.choose_cloud then
        if ctrl.config.mode ~= "connector" then
            ctrl:update_connection({ mode = "connector" })
            self.state = "idle"
        end
        self:show_cloud(ctrl, false)
    elseif id == IDS.retry then
        self.state = "searching"
        self.checked_for = nil
        self:show_cloud(ctrl, true)
    elseif id == IDS.provider then
        local ids = {}
        for _, p in ipairs(self:configured()) do ids[#ids + 1] = p.id end
        local nxt = cycle(ids, self.provider)
        if nxt and nxt ~= self.provider then
            self.provider = nxt
            self.chosen_model = nil
            self.models = {}
            self.picker_open = false
            self.page = 1
            self.checked_for = nil
            self.state = "checking"
            self:poll(ctrl, false)
        end
    elseif self:on_picker_click(ctrl, id) then
        return
    elseif id == IDS.test then
        ctrl:start_test()
    end
end

function M.owns(id)
    if type(id) ~= "string" then return false end
    return id:sub(1, 8) == "mm_flow_" or id == M.IDS.open or id == M.IDS.summary
end

---------------------------------------------------------------------------
-- Rendering

local function set(d, id, attr, value)
    d[id] = d[id] or {}
    d[id][attr] = value
end

function Flow:state_texts()
    local entry = M.STATES[self.state]
    if not entry then return "info", "", "" end
    local label = self:provider_label(self.provider)
    local status = entry[2]:gsub("%%s", function() return label end)
    local port = tostring(self.waiting_port or self.port or client_mod.DEFAULT_PORT)
    local nxt = entry[3]:gsub("%%p", function() return port end)
    if self.state == "provider_error" and self.message then nxt = self.message .. " " .. nxt end
    if self.state == "connected" then
        local version = self.status and self.status.version
        if version then status = "Connected through the MeepleMesh Connector " .. version .. "." end
        if not self.verified then
            nxt = label .. " cannot check keys in advance; click Test connection to be sure. " .. nxt
        end
    end
    return entry[1], status, nxt
end

function Flow:summary()
    if self.state == "connected" or self.state == "found" then
        local names = {}
        for _, p in ipairs(self:configured()) do names[#names + 1] = p.label end
        if #names == 0 then return "Connector found, but no API key is saved yet. Open the setup guide.", "warning" end
        return "Connector found on this computer. Keys saved for: " .. table.concat(names, ", ") .. ".", "ok"
    elseif self.state == "waiting_permission" then
        return "Waiting for Tabletop Simulator: click Allow in its network prompt.", "warning"
    elseif self.state == "not_running" then
        return "The Connector is not running. Start it, or open the setup guide.", "warning"
    elseif self.state == "tts_blocked" then
        return "TTS blocked the connection to the Connector. Open the setup guide.", "error"
    elseif self.state == "no_key" then
        return "The Connector has no API key yet. Open the setup guide.", "warning"
    elseif self.state == "key_rejected" or self.state == "unreachable" or self.state == "provider_error" then
        return "There is a problem with the Connector. Open the setup guide.", "error"
    end
    return "Your provider key stays in the MeepleMesh Connector on this computer. Click Setup guide.", "info"
end

function Flow:render(ctrl, d)
    local IDS = M.IDS
    local in_flow = self.open and ctrl.panel_open
    set(d, IDS.panel, "active", bool(in_flow))
    set(d, IDS.choices, "active", bool(self.view == "choices"))
    set(d, IDS.cloud, "active", bool(self.view == "cloud"))
    set(d, IDS.choose_local, "text", host_config.MODE_LABELS["local"])
    set(d, IDS.choose_cloud, "text", "Cloud provider (uses MeepleMesh Connector)")
    set(d, IDS.choose_custom, "text", host_config.MODE_LABELS.custom)

    local summary, summary_level = self:summary()
    set(d, IDS.summary, "value", summary)
    set(d, IDS.summary, "color", M.COLORS[summary_level])

    local connected = self.state == "connected"
    set(d, IDS.steps, "active", bool(not connected))
    for i = 1, 4 do set(d, IDS["step" .. i], "value", M.STEPS[i]) end
    set(d, IDS.url, "text", client_mod.RELEASES_URL)

    local level, status, nxt = self:state_texts()
    if connected and ctrl.config.model == "" then
        nxt = "Choose a model with the Model button, or type its name in the Model field of the settings."
    end
    set(d, IDS.status, "value", status)
    set(d, IDS.status, "color", M.COLORS[level] or M.COLORS.info)
    set(d, IDS.next, "value", nxt)

    local names = {}
    for _, p in ipairs(self:configured()) do names[#names + 1] = p.label end
    set(d, IDS.providers, "value", self.status and ("Providers with a key: "
        .. (#names > 0 and table.concat(names, ", ") or "none yet")) or "")

    local show_settings = self.status ~= nil and self.status.settings_url ~= nil and not connected
    set(d, IDS.settings_row, "active", bool(show_settings))
    set(d, IDS.settings_url, "text", show_settings and self.status.settings_url or "")

    set(d, IDS.connected_row, "active", bool(connected))
    set(d, IDS.provider, "text", "Provider: " .. self:provider_label(self.provider))
    local model = ctrl.config.model ~= "" and ctrl.config.model or "(none)"
    if #self.models > 0 then
        set(d, IDS.model, "text", "Model: " .. model .. (self.picker_open and "  (close list)" or "  (choose)"))
    else
        set(d, IDS.model, "text", "Model: " .. model .. " (type another in settings)")
    end
    set(d, IDS.model, "interactable", bool(#self.models > 0))
    self:render_picker(ctrl, d, connected)
    set(d, IDS.test, "interactable", bool(connected and ctrl.test.state ~= "testing"))
    set(d, IDS.test_status, "value", connected and ctrl.test.text or "")
    set(d, IDS.test_status, "color", M.COLORS[ctrl.test.level] or M.COLORS.info)
end

-- The model picker: shown while connected with a model list and opened by the Model button.
function Flow:render_picker(ctrl, d, connected)
    local IDS = M.IDS
    local open = connected and self.picker_open and #self.models > 0
    set(d, IDS.picker, "active", bool(open))
    set(d, IDS.search, "text", self.search)
    local matches, pages = self:picker_page()
    local first = (self.page - 1) * M.PICKER_ROWS
    for i = 1, M.PICKER_ROWS do
        local id = IDS["model_opt_" .. i]
        local choice = matches[first + i]
        set(d, id, "active", bool(open and choice ~= nil))
        set(d, id, "text", choice or "")
        set(d, id, "textColor", choice == ctrl.config.model and M.PICKER_CURRENT or M.PICKER_TEXT)
    end
    local count
    if #matches == 0 then
        count = "No model matches \"" .. self.search .. "\". Change the search and press Enter."
    else
        count = string.format("%d-%d of %d models", first + 1, math.min(first + M.PICKER_ROWS, #matches), #matches)
        if self.search:match("%S") then count = count .. " matching \"" .. self.search .. "\"" end
        if pages > 1 then count = count .. string.format(" (page %d of %d)", self.page, pages) end
    end
    set(d, IDS.picker_count, "value", count)
    set(d, IDS.picker_prev, "interactable", bool(self.page > 1))
    set(d, IDS.picker_next, "interactable", bool(self.page < pages))
end

--- The section table for controller:add_section().
function Flow:section()
    local flow = self
    return {
        owns = M.owns,
        on_click = function(ctrl, player, id) flow:on_click(ctrl, player, id) end,
        render = function(ctrl, d) flow:render(ctrl, d) end,
        -- The address fields are read-only; if TTS lets text change anyway, put
        -- it back on the next render.
        -- The search field filters the model list when the host presses Enter or
        -- clicks away (onEndEdit; TTS has no safe per-keystroke event, audit UI-4).
        on_end_edit = function(ctrl, _player, value, id)
            if id == M.IDS.search then
                flow.search = tostring(value or ""):match("^%s*(.-)%s*$"):sub(1, 100)
                flow.page = 1
            end
            ctrl.applied[id .. "\0text"] = nil
        end,
    }
end

return M
