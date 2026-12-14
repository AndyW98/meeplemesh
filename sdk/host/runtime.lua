-- sdk/host/runtime.lua: the MeepleMesh host core (issue #66).
--
--   local runtime = require("sdk.host.runtime")
--   local rt = runtime.new({
--       ui = target,               -- { set_attribute(id, attr, v), set_value(id, v) }, see sdk/ui/target.lua
--       mode = game_mode,          -- see "Game mode contract" below
--       test_connection = fn,      -- sdk/providers test_connection
--       allow_key_entry = false,
--   })
--   function onLoad(state) rt:on_load(state) end
--   function onSave() return rt:on_save() end
--   ... (every handler: see mod/global.lua and mod/controller.lua)
--
-- What used to be the body of mod/global.lua, minus the game: the host panel
-- (sdk/ui), the "Connect a model" flow, update checks, seats and players, the
-- agent decision queue loop (providers per AI seat, queueing the decisions the
-- game waits for) and persistence (sdk/host/save.lua). It runs the same way
-- whether its host is the Global script (a game built for MeepleMesh) or the
-- MeepleMesh controller object's script beside an existing mod (#66): the
-- entry script defines the TTS event handlers and forwards them here, and the
-- UI target decides where the panel lives.
--
-- Game mode contract (all plain Lua; the runtime never knows the game):
--   mode.build(sections, api) -> game instance g (may raise on a programming
--     error). `sections` are the decoded save sections; `api` is below.
--   g.adapter               queue adapter (observe/apply required; see sdk/agents)
--   g.revision              revision counter for the queue (get/bump)
--   g.seat_list()           list of seat names (TTS colours)
--   g.seat_config(seat)     { schema, system_prompt, color } for queue seats
--   g.pending()             list of { seat, kind, instruction } the game waits for
--   g.serialize(sections)   write the mode's own sections (plain, non-secret)
--   optional: g.sections() (panel sections, added after the connect flow),
--   g.on_applied(event) (after the AI applied an action; event is the queue's
--   "applied" event with seat and action), g.on_loaded() (end of
--   onLoad, before providers), g.on_ui_settle() (after a host UI action,
--   before providers), g.on_ui_synced() (after providers), g.on_object_event(
--   kind, player_color, object), g.dispose(),
--   g.rules_for(seat, decision) (the queue's rulebook hook, sdk/connector/rules),
--   g.hold_retry(decision_id) (true: Start AI / Retry leave that decision
--   waiting, e.g. for an answer), g.awaiting_text(event) (host chat line for a
--   decision that waits for the host; false: say nothing; nil: default),
--   g.on_chat(message, colour) (a player's chat line; see on_chat below).
--
-- api given to the mode: agents() (the queue), panel(), seat_kind(seat),
-- tick(), render(), sync_providers(), toggle_ai(), retry_ai(),
-- without_tick(fn), forget_decisions(), clock(), print(text).
--
-- Pure Lua with TTS globals read defensively (nil outside TTS).

local version = require("sdk.version")
local tts_api = require("sdk.tts_api")
local host_panel = require("sdk.ui.host_panel")
local connect_flow = require("sdk.ui.connect_flow")
local providers = require("sdk.providers")
local queue_mod = require("sdk.agents.queue")
local agent_log = require("sdk.agents.log")
local agent_messages = require("sdk.agents.messages")
local updates_mod = require("sdk.updates.checker")
local updates_section = require("sdk.updates.panel_section")
local save_mod = require("sdk.host.save")

local M = {}

local Runtime = {}
Runtime.__index = Runtime

local function host_print(text)
    -- print() reaches the host's chat only (audit UI-8); log() may be public
    -- (UI-9), so it is never used for anything sensitive.
    print(text)
end

-- The host-only line after "loaded" that says whether settings came back
-- (#91). TTS calls onSave only when the game saves (manual save, auto-save,
-- rewind checkpoints; audit SP-3); "Save & Play" in the scripting editor
-- reloads without calling onSave (SP-6, documented only), so settings
-- changed since the last saved game are lost there. Whether a rewind
-- checkpoint survives Save & Play is UNVERIFIED (owner in-game check, #91).
M.NOTICE_RESTORED = "[MeepleMesh] Settings restored from this save."
M.NOTICE_DEFAULTS = "[MeepleMesh] No saved MeepleMesh settings in this save, so it starts with defaults. "
    .. "Settings are kept when the game is saved (Games > Save & Load > Save). Save & Play in the "
    .. "scripting editor reloads the last saved game without saving first, so changes made since are lost."

--- The load notice, or nil. script_state: the text onLoad got; sections:
-- what the saver read from it; newer: a newer MeepleMesh's save. A newer,
-- corrupt or foreign save gets no notice here (the saver already explained
-- it, or stays silent for a foreign script_state, as before).
function M.load_notice(script_state, sections, newer)
    if newer then return nil end
    if type(sections) == "table" and next(sections) ~= nil then return M.NOTICE_RESTORED end
    if script_state == nil or script_state == "" then return M.NOTICE_DEFAULTS end
    return nil
end

--- Seconds for the suppression guard and the state's event log. Time.time is
-- documented as seconds since load (unverified, P05); os.time() otherwise.
function M.clock()
    local now = tts_api.field(rawget(_G, "Time"), "time") -- Time is userdata in TTS
    if type(now) == "number" then return now end
    return os.time()
end

local function seated_players()
    local list = {}
    local player = rawget(_G, "Player")
    if not player or not player.getPlayers then return list end
    for _, p in ipairs(player.getPlayers()) do
        list[#list + 1] = { color = p.color, name = p.steam_name }
    end
    return list
end

-- The real host, for checking the player passed to UI handlers (audit SA-2:
-- the handlers are globals another script could call with a forged player).
-- Player.getPlayers / getSpectators and Player.host are documented API; that
-- the host always appears in one of the two lists is UNVERIFIED (owner probe;
-- from an object script: P12 C8). If no host is found, host_panel falls back
-- to the argument's own flag.
local function current_host()
    local player = rawget(_G, "Player")
    if not player then return nil end
    for _, name in ipairs({ "getPlayers", "getSpectators" }) do
        local list_fn = tts_api.field(player, name) -- Player is userdata in TTS
        if type(list_fn) == "function" then
            local ok, list = pcall(list_fn)
            if ok and type(list) == "table" then
                for _, p in ipairs(list) do
                    if tts_api.field(p, "host") == true then return p end
                end
            end
        end
    end
    return nil
end

--- New runtime. options: ui (required), mode (required: { build }),
-- test_connection, allow_key_entry (default false).
function M.new(options)
    assert(type(options) == "table", "runtime needs options")
    assert(type(options.ui) == "table" and type(options.ui.set_attribute) == "function"
        and type(options.ui.set_value) == "function", "runtime needs a ui target")
    assert(type(options.mode) == "table" and type(options.mode.build) == "function", "runtime needs a mode")
    local self = setmetatable({
        ui = options.ui,
        mode = options.mode,
        test_connection = options.test_connection,
        allow_key_entry = options.allow_key_entry == true,
        saver = save_mod.new({ print = host_print }),
        panel = nil,
        flow = nil,
        updates = nil,
        game = nil,
        agents = nil,
        generation = 0,
        live = {},          -- seat -> id of the queued decision for that seat
        provider_sig = {},  -- seat -> signature of the settings its provider was built from
        ticking = false,
        retick = false,
    }, Runtime)
    self.api = self:make_api()
    return self
end

function Runtime:make_api()
    local rt = self
    return {
        agents = function() return rt.agents end,
        panel = function() return rt.panel end,
        seat_kind = function(seat) return rt:seat_kind(seat) end,
        tick = function() rt:tick() end,
        render = function() rt:render() end,
        sync_providers = function() rt:sync_providers() end,
        toggle_ai = function() rt:toggle_ai() end,
        retry_ai = function() rt:retry_ai() end,
        without_tick = function(fn)
            local was = rt.ticking
            rt.ticking = true -- no re-queueing while the game resets
            local ok, err = pcall(fn)
            rt.ticking = was
            if not ok then error(err, 0) end
        end,
        forget_decisions = function()
            rt.live = {}
            if rt.agents then rt.agents:cancel_all() end
        end,
        clock = M.clock,
        print = host_print,
    }
end

function Runtime:refresh_players(exclude)
    if not self.panel then return end
    self.panel:set_players(seated_players(), exclude)
    self.panel:render()
end

--- "human", "ai" or "empty" for a seat, from the host panel's saved settings.
function Runtime:seat_kind(seat)
    local saved = self.panel and self.panel:saved()
    local entry = saved and saved.seats and saved.seats[seat]
    return entry and entry.kind or "empty"
end

-- Give every AI seat a provider built from the host panel settings, and take
-- it away from seats that are not AI or when the settings are not ready.
-- A provider is rebuilt only when its settings changed.
function Runtime:sync_providers()
    local game, agents, panel = self.game, self.agents, self.panel
    if not game or not agents or not panel then return end
    local ready = panel:can_start()
    for _, seat in ipairs(game.seat_list()) do
        local cfg, sig = nil, nil
        if ready and self:seat_kind(seat) == "ai" then
            cfg = panel:request_config(seat)
            sig = table.concat({ tostring(cfg.mode), tostring(cfg.base_url), tostring(cfg.model),
                tostring(cfg.timeout_s), cfg.api_key and "key" or "nokey" }, "|")
        end
        if sig ~= self.provider_sig[seat] then
            local provider = nil
            if sig then
                provider = providers.new({ base_url = cfg.base_url, model = cfg.model, api_key = cfg.api_key,
                    timeout_s = cfg.timeout_s })
            end
            self.provider_sig[seat] = provider and sig or nil
            -- The decision timer follows the host's timeout too: a fixed 60 s
            -- would cut off a slow model the host gave more time.
            if provider and type(cfg.timeout_s) == "number" then agents:set_timeout(seat, cfg.timeout_s) end
            agents:set_provider(seat, provider)
        end
    end
end

-- Queue a decision for every AI seat the game waits for, and cancel queued
-- decisions the game no longer waits for (turn passed, seat now Human, game
-- over). Re-entrant calls (queue events raised while this runs) are folded
-- into one more pass.
function Runtime:tick()
    local game, agents = self.game, self.agents
    if not game or not agents then return end
    if self.ticking then
        self.retick = true
        return
    end
    self.ticking = true
    repeat
        self.retick = false
        local want = {}
        for _, d in ipairs(game.pending()) do want[d.seat] = d end
        for _, seat in ipairs(game.seat_list()) do
            local id = self.live[seat]
            if id and not agents:decision_state(id) then
                self.live[seat] = nil
            elseif id and (not want[seat] or self:seat_kind(seat) ~= "ai") then
                self.live[seat] = nil
                agents:cancel(id)
            end
        end
        for _, seat in ipairs(game.seat_list()) do
            local d = want[seat]
            if d and not self.live[seat] and self:seat_kind(seat) == "ai" then
                local id = agents:enqueue({ seat = seat, kind = d.kind, instruction = d.instruction })
                if id and agents:decision_state(id) then self.live[seat] = id end
            end
        end
    until not self.retick
    self.ticking = false
end

function Runtime:render()
    if self.panel then self.panel:render() end
end

--- Forget what the UI shows and send everything again (after the UI target
-- rebuilt the panel, e.g. a merged Global UI a frame later).
function Runtime:refresh_ui()
    if self.panel then self.panel:refresh() end
end

-- Agent queue events, for the queue of one load generation only.
function Runtime:agent_events(gen)
    return function(event)
        if gen ~= self.generation then return end
        local game = self.game
        if event.type == "applied" then
            if game and game.on_applied then game.on_applied(event) end
            self:tick()
            self:render()
        elseif event.type == "stale" or event.type == "cancelled" or event.type == "duplicate" then
            self:tick()
            self:render()
        elseif event.type == "awaiting_human" then
            -- print() reaches the host only (audit UI-8); fixed text, no private data.
            local line = nil
            if game and game.awaiting_text then
                local ok, t = pcall(game.awaiting_text, event)
                if ok then line = t end
            end
            if line == nil then line = agent_messages.awaiting(event.seat, event.reason) end
            if line then host_print("[MeepleMesh] " .. line) end
            self:render()
        elseif event.type == "request" then
            self:render()
            -- #105: show the "still waiting" hint once the request has run a while
            self:render_later(agent_messages.THINKING_NOTICE_S + 1, gen)
        end
    end
end

--- Render again after `seconds` (TTS Wait), for the same load generation.
-- No-op without Wait (unit tests without the stubs).
function Runtime:render_later(seconds, gen)
    local wait = rawget(_G, "Wait")
    local time_fn = wait and tts_api.field(wait, "time")
    if type(time_fn) ~= "function" then return false end
    return (pcall(time_fn, function()
        if gen == self.generation then self:render() end
    end, seconds))
end

function Runtime:retry_ai()
    if not self.agents then return end
    local game = self.game
    for _, id in ipairs(self.agents:status().awaiting) do
        local hold = game and game.hold_retry and game.hold_retry(id)
        if not hold then self.agents:retry(id) end
    end
end

function Runtime:toggle_ai()
    local agents = self.agents
    if not agents then return end
    if agents:status().paused then
        self:sync_providers()
        self:tick() -- drop decisions the game no longer waits for before resuming
        agents:resume()
        -- #57: Start AI is the one action after a load: a move that waited
        -- for the host (it failed before the save) is asked again too.
        self:retry_ai()
    else
        agents:pause()
    end
    self:tick()
end

-- After any host UI action: let the game settle (disputes), refresh
-- providers, let the game project itself and queue AI work. tick() runs
-- before the AI resumes, so a decision the game no longer waits for (the host
-- just made that move) is cancelled instead of being sent on the wrong turn.
function Runtime:after_ui()
    local game = self.game
    if not game then return end
    self:tick()
    if game.on_ui_settle then game.on_ui_settle() end
    self:sync_providers()
    if game.on_ui_synced then game.on_ui_synced() end
    self:tick()
    self:render()
end

--- Build the game and its queue for this load from the saved sections.
function Runtime:build_game(sections)
    local game = self.mode.build(sections, self.api)
    self.game = game
    local agents = queue_mod.new({
        adapter = game.adapter,
        revision = game.revision,
        log = agent_log.new({ clock = M.clock }), -- kept in memory; no chat sink (D14)
        on_event = self:agent_events(self.generation),
        rules_for = game.rules_for, -- optional rulebook excerpts (#9, #15)
    })
    self.agents = agents
    for _, seat in ipairs(game.seat_list()) do
        assert(agents:add_seat(seat, game.seat_config(seat)))
    end
    self.live, self.provider_sig = {}, {}
    -- Saved decisions come back paused and invalidated (D15): no reply to a
    -- request from before the load is ever applied. A fresh game starts
    -- paused too, so no model is called before the host presses Start AI.
    local ok = false
    if type(sections.agents) == "table" then
        ok = agents:restore(sections.agents)
        if ok then
            for _, d in ipairs(sections.agents.decisions or {}) do
                if type(d) == "table" and type(d.seat) == "string" then self.live[d.seat] = d.id end
            end
        end
    end
    if not ok then agents:pause() end
end

-- Old game of a previous load (rewind): stop it so nothing late reaches it.
function Runtime:retire_game()
    self.generation = self.generation + 1
    if self.agents then self.agents:pause() end
    if self.game and self.game.dispose then self.game.dispose() end
    self.game, self.agents = nil, nil
    self.live, self.provider_sig = {}, {}
    self.ticking, self.retick = false, false
end

-- script_state is "" on a fresh game (audit SP-4). onLoad also runs on
-- rewind, which drops any in-memory key and in-flight connection test.
function Runtime:on_load(script_state)
    host_print("[MeepleMesh] " .. version.describe() .. " loaded")
    if self.panel then self.panel:dispose() end -- rewind: drop the old panel and its key
    if self.flow then self.flow:dispose() end   -- and stop the old flow's polling
    self:retire_game()                          -- and the old game: its late replies are ignored
    if self.updates then self.updates:dispose() end -- and the old update check
    local json = rawget(_G, "JSON")
    local sections = self.saver:load(script_state, json and json.decode)
    local notice = M.load_notice(script_state, sections, self.saver:newer() ~= nil)
    if notice then host_print(notice) end
    self:build_game(sections)
    local game = self.game
    local panel = host_panel.new({
        ui = self.ui,
        version = version,
        test_connection = self.test_connection,
        allow_key_entry = self.allow_key_entry,
        saved = sections.host_config,
        players = seated_players(),
        current_host = current_host,
        seat_list = game.seat_list(),
    })
    self.panel = panel
    self.flow = connect_flow.new({ saved = sections.connector })
    panel:add_section(self.flow:section())
    if game.sections then
        for _, section in ipairs(game.sections()) do panel:add_section(section) end
    end
    self.updates = updates_mod.new({ state = sections.updates })
    panel:add_section(updates_section.new({ checker = self.updates }))
    panel:render()
    -- Automatic update check (skipped on dev builds and when opted out). The
    -- one-line notice goes to the host only. Nothing is downloaded or installed.
    local checker = self.updates
    if checker:on_load() then
        checker:subscribe(function(c)
            local line = c:take_announcement()
            if line then host_print(line) end
        end)
    end
    -- Connector mode: find the Connector again (it may have moved to another port).
    self.flow:refresh_on_load(panel)
    if game.on_loaded then game.on_loaded() end
    self:sync_providers()
    self:tick()
    self:render()
end

-- onSave runs on every save and rewind checkpoint (~10 s, SP-3): keep it
-- small. Only the non-secret settings whitelist is saved (D12, D13); the
-- envelope scans every string for the in-memory key before it is written and
-- never overwrites a newer save (sdk/host/save.lua).
function Runtime:on_save()
    local json = rawget(_G, "JSON")
    if not self.panel or not json then return "" end
    if self.saver:newer() then return self.saver:newer() end
    local panel = self.panel
    local sections = { host_config = panel:saved(), connector = self.flow and self.flow:saved() or nil }
    if self.game then
        self.game.serialize(sections)
        sections.agents = self.agents:serialize()
    end
    if self.updates then sections.updates = self.updates:export_state() end -- plain, non-secret (#33)
    return self.saver:save(sections, json.encode, function(s) return panel:leaks_key(s) end)
end

function Runtime:on_player_connect()
    self:refresh_players(nil)
    self:after_ui()
end

function Runtime:on_player_disconnect(player)
    -- The leaving player may still be listed during this event (unverified).
    self:refresh_players(player and player.color)
    local wait = rawget(_G, "Wait")
    if wait then
        wait.frames(function()
            self:refresh_players(nil)
            self:after_ui()
        end, 1)
    end
end

function Runtime:on_player_change_color()
    self:refresh_players(nil)
    self:after_ui()
end

--- A TTS object event (kind is the handler name, e.g. "onObjectDrop";
-- extra event arguments follow the object, e.g. the old GUID of
-- onObjectStateChange).
function Runtime:on_object_event(kind, player_color, object, ...)
    local game = self.game
    if game and game.on_object_event then game.on_object_event(kind, player_color, object, ...) end
end

--- A chat line typed by a player (the entry script's onChat). The game
-- handles its own commands (generic mode: "!object", "!answer"). Returns
-- nothing, so the message stays visible and other scripts' onChat handlers
-- still run (audit EVT-14: a returned value may stop later handlers).
function Runtime:on_chat(message, sender)
    local game = self.game
    if not game or not game.on_chat then return end
    local colour = tts_api.field(sender, "color")
    local ok, handled = pcall(game.on_chat, message, colour)
    if ok and handled then self:after_ui() end
end

--- The running game instance (for tests and host controls), or nil.
function Runtime:current_game()
    return self.game
end

-- XML UI event handlers. TTS passes (player, value, id); the panel ignores
-- everyone but the host.
function Runtime:ui_click(player, _value, id)
    local panel = self.panel
    if not panel then return end
    local was_open = panel.panel_open
    if panel:on_click(player, id) then self:after_ui() end
    -- First time the host opens the panel in this save: start the setup guide.
    if self.flow and not was_open and panel.panel_open then self.flow:on_panel_opened(panel) end
end

function Runtime:ui_end_edit(player, value, id)
    if self.panel and self.panel:on_end_edit(player, value, id) then self:after_ui() end
end

-- Key field: onEndEdit only, never onValueChanged (audit UI-4, D12).
function Runtime:ui_key_end_edit(player, value, id)
    if self.panel then self.panel:on_key_end_edit(player, value, id) end
end

return M
