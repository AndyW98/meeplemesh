-- mod/global.lua: entry point of the MeepleMesh Global script.
--
-- The build bundles this file and every module it requires into
-- build/mod/global.lua, which is what TTS loads (audit D1). Keep this file
-- thin: it wires TTS events to SDK modules. Game rules, the board layout and
-- the game's panel section belong to the adapter (adapters/tictactoe, issue
-- #10); this file only connects them to the agent queue (sdk/agents), the
-- board reconciler and adjudicator (sdk/board) and the save (sdk/state).

local version = require("sdk.version")
local tts_api = require("sdk.tts_api")
local host_panel = require("sdk.ui.host_panel")
local connect_flow = require("sdk.ui.connect_flow")
local adjudication_section = require("sdk.ui.adjudication_section")
local persist = require("sdk.state.persist")
local providers = require("sdk.providers")
local queue_mod = require("sdk.agents.queue")
local agent_log = require("sdk.agents.log")
local agent_messages = require("sdk.agents.messages")
local registry_mod = require("sdk.board.registry")
local suppress_mod = require("sdk.board.suppress")
local reconcile_mod = require("sdk.board.reconcile")
local adjudicate_mod = require("sdk.board.adjudicate")
-- The game adapter (issue #10): the reference tic-tac-toe game.
local ttt = require("adapters.tictactoe.adapter")
local ttt_board = require("adapters.tictactoe.tts_board")
local ttt_section = require("adapters.tictactoe.panel_section")
local updates_mod = require("sdk.updates.checker")
local updates_section = require("sdk.updates.panel_section")

-- In-TTS API key entry (audit D12): OFF until probe P07 shows that text typed
-- into a visibility="Host" InputField reaches neither the save file nor other
-- players. When on, the key is held in memory only and never saved.
local ALLOW_IN_TTS_KEY_ENTRY = false

-- ===========================================================================
-- WIRING POINT (#3 + #4): connection test provider.
-- Contract: test_connection(config, callback) calls callback(result) exactly
-- once, result = { ok, latency_ms, model, error = { class, message } }.
local test_connection = require("sdk.providers").test_connection
-- ===========================================================================

local panel = nil
-- Guided "Connect a model" setup (#37): a section of the panel.
local flow = nil
-- The host adjudication queue (sdk/board/adjudicate.lua) for physical moves
-- the adapter refused; its panel section shows while a move waits.
local adjudicator = nil
-- Update checks (issue #33, sdk/updates): rebuilt on every onLoad; the old
-- checker is disposed so its late replies are ignored (audit D15).
local updates = nil

-- The running game (rebuilt on every onLoad, which also runs on rewind):
-- the adapter with its sdk/state state, the GUID registry, the suppression
-- guard for our own moves, the TTS board driver, the reconciler for human
-- moves and the agent decision queue. `generation` changes on every load,
-- so callbacks of an older game (late provider replies, spawn callbacks)
-- never touch the new one.
local game, registry, guard, board, reconciler, agents = nil, nil, nil, nil, nil, nil
local generation = 0
local live = {}          -- seat -> id of the queued decision for that seat
local provider_sig = {}  -- seat -> signature of the settings its provider was built from
local paused_for_dispute = false
local ticking, retick = false, false

-- Save-file state (issue #8, sdk/state/persist.lua): the untouched text of a
-- save written by a newer MeepleMesh (never overwritten), the text a failed
-- save keeps (the last successful onSave text, seeded from the text onLoad
-- decoded so a failed first save cannot wipe the save file), and separate
-- signatures of the last drop and error warnings, so neither repeats on every
-- checkpoint and one kind of warning cannot re-trigger the other.
local newer_save = nil
local last_good = ""
local warned_drop = nil
local warned_error = nil

-- Adapter from the panel controller to TTS's runtime UI (audit UI-6). The
-- nil checks only matter outside TTS (unit tests that don't stub UI).
local ui_adapter = {
    set_attribute = function(id, attr, value)
        if UI then UI.setAttribute(id, attr, value) end
    end,
    set_value = function(id, value)
        if UI then UI.setValue(id, value) end
    end,
}

local function seated_players()
    local list = {}
    if not Player or not Player.getPlayers then return list end
    for _, p in ipairs(Player.getPlayers()) do
        list[#list + 1] = { color = p.color, name = p.steam_name }
    end
    return list
end

-- The real host, for checking the player passed to UI handlers (audit SA-2:
-- the handlers are globals another script could call with a forged player).
-- Player.getPlayers / getSpectators and Player.host are documented API; that
-- the host always appears in one of the two lists is UNVERIFIED (owner probe).
-- If no host is found, host_panel falls back to the argument's own flag.
local function current_host()
    if not Player then return nil end
    for _, name in ipairs({ "getPlayers", "getSpectators" }) do
        local list_fn = tts_api.field(Player, name) -- Player is userdata in TTS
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

local function refresh_players(exclude)
    if not panel then return end
    panel:set_players(seated_players(), exclude)
    panel:render()
end

-- Game wiring (issue #10) -----------------------------------------------------

-- Seconds for the suppression guard and the state's event log. Time.time is
-- documented as seconds since load (unverified, P05); os.time() otherwise.
local function clock()
    local now = tts_api.field(Time, "time") -- Time is userdata in TTS
    if type(now) == "number" then return now end
    return os.time()
end

-- TTS object functions for the board driver; nil outside TTS (unit tests
-- without the object stubs), and then the board simply does nothing.
local function tts_board_api()
    if type(spawnObject) ~= "function" or type(getObjectFromGUID) ~= "function"
        or type(getAllObjects) ~= "function" then
        return nil
    end
    return {
        spawn = function(params) return spawnObject(params) end,
        get = function(guid) return getObjectFromGUID(guid) end,
        all = function() return getAllObjects() end,
    }
end

-- "human", "ai" or "empty" for a seat, from the host panel's saved settings.
local function seat_kind(seat)
    local saved = panel and panel:saved()
    local entry = saved and saved.seats and saved.seats[seat]
    return entry and entry.kind or "empty"
end

-- Give every AI seat a provider built from the host panel settings, and take
-- it away from seats that are not AI or when the settings are not ready.
-- A provider is rebuilt only when its settings changed.
local function sync_providers()
    if not game or not agents or not panel then return end
    local ready = panel:can_start()
    for _, seat in ipairs(game.seat_list()) do
        local cfg, sig = nil, nil
        if ready and seat_kind(seat) == "ai" then
            cfg = panel:request_config(seat)
            sig = table.concat({ tostring(cfg.mode), tostring(cfg.base_url), tostring(cfg.model),
                tostring(cfg.timeout_s), cfg.api_key and "key" or "nokey" }, "|")
        end
        if sig ~= provider_sig[seat] then
            local provider = nil
            if sig then
                provider = providers.new({ base_url = cfg.base_url, model = cfg.model, api_key = cfg.api_key,
                    timeout_s = cfg.timeout_s })
            end
            provider_sig[seat] = provider and sig or nil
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
local function tick()
    if not game or not agents then return end
    if ticking then
        retick = true
        return
    end
    ticking = true
    repeat
        retick = false
        local want = {}
        for _, d in ipairs(game.pendingDecisions()) do want[d.seat] = d end
        for _, seat in ipairs(game.seat_list()) do
            local id = live[seat]
            if id and not agents:decision_state(id) then
                live[seat] = nil
            elseif id and (not want[seat] or seat_kind(seat) ~= "ai") then
                live[seat] = nil
                agents:cancel(id)
            end
        end
        for _, seat in ipairs(game.seat_list()) do
            local d = want[seat]
            if d and not live[seat] and seat_kind(seat) == "ai" then
                local id = agents:enqueue({ seat = seat, kind = d.kind, instruction = d.instruction })
                if id and agents:decision_state(id) then live[seat] = id end
            end
        end
    until not retick
    ticking = false
end

local function render()
    if panel then panel:render() end
end

-- Agent queue events, for the queue of one load generation only.
local function agent_events(gen)
    return function(event)
        if gen ~= generation then return end
        if event.type == "applied" then
            if board then board:sync() end -- animate the AI's move (inside the guard)
            tick()
            render()
        elseif event.type == "stale" or event.type == "cancelled" or event.type == "duplicate" then
            tick()
            render()
        elseif event.type == "awaiting_human" then
            -- print() reaches the host only (audit UI-8); fixed text, no private data.
            print("[MeepleMesh] " .. agent_messages.awaiting(event.seat, event.reason))
            render()
        elseif event.type == "request" then
            render()
        end
    end
end

-- Status for the game's panel section.
local function game_status()
    if not game or not agents then return nil end
    local s = agents:status()
    local any_ai = false
    for _, seat in ipairs(game.seat_list()) do
        if seat_kind(seat) == "ai" then any_ai = true end
    end
    -- #57: the line always names the one control that makes the next AI
    -- move happen. While the AI is paused (always after a load, D15) Retry
    -- would send nothing, so it is hidden and Start AI asks again instead.
    local ready, reasons = true, nil
    if panel then ready, reasons = panel:can_start() end
    local ai, level
    level = "info"
    if not any_ai then
        ai = "No AI seat: make " .. game.seat_of("X") .. " (X) or " .. game.seat_of("O") .. " (O) an AI seat."
    elseif paused_for_dispute and s.paused then
        ai, level = "AI paused until the disputed moves are settled.", "warning"
    elseif not ready then
        ai, level = "AI can't start yet: " .. tostring(reasons and reasons[1] or "check the settings above") .. ".",
            "error"
    elseif s.paused and #s.awaiting > 0 then
        local first = agents:first_awaiting()
        local who = first and first.seat and (first.seat .. "'s") or "An"
        ai, level = "AI paused. " .. who .. " AI move did not go through: press Start AI to ask the model again.",
            "warning"
    elseif s.paused then
        ai, level = "AI ready: press Start AI to let the AI seats play.", "warning"
    elseif #s.awaiting > 0 then
        local first = agents:first_awaiting()
        ai, level = agent_messages.awaiting(first and first.seat, first and first.reason), "error"
    elseif s.current then
        ai = "AI thinking (" .. tostring(s.current.seat) .. ")."
    else
        ai = "AI running."
    end
    return { game = game.status_text(), ai = ai, ai_level = level, ai_running = not s.paused,
        can_retry = not s.paused and #s.awaiting > 0 }
end

local function new_game()
    if not game then return end
    local was = ticking
    ticking = true -- no re-queueing for the old position while it is reset
    game.new_game()
    live = {}
    agents:cancel_all()
    adjudicator:revert_all("new game")
    paused_for_dispute = false
    ticking = was
    board:sync()
    tick()
end

local function retry_ai()
    if not agents then return end
    for _, id in ipairs(agents:status().awaiting) do agents:retry(id) end
end

local function toggle_ai()
    if not agents then return end
    if agents:status().paused then
        paused_for_dispute = false
        sync_providers()
        tick() -- drop decisions the game no longer waits for before resuming
        agents:resume()
        -- #57: Start AI is the one action after a load: a move that waited
        -- for the host (it failed before the save) is asked again too.
        retry_ai()
    else
        agents:pause()
    end
    tick()
end

-- After any host UI action: settle disputes, refresh providers, project
-- the board and queue AI work. tick() runs before the AI resumes, so a
-- decision the game no longer waits for (the host just made that move) is
-- cancelled instead of being sent to the model on the wrong turn.
local function after_ui()
    if not game then return end
    tick()
    if paused_for_dispute and adjudicator:count() == 0 then
        paused_for_dispute = false
        agents:resume()
    end
    sync_providers()
    board:sync()
    tick()
    render()
end

--- Build the game for this load from the saved sections (or fresh).
local function build_game(sections)
    local state_options = { clock = clock }
    local restored = nil
    if sections.game ~= nil then
        local why
        restored, why = ttt.restore(sections.game, { state_options = state_options })
        if not restored then
            print("[MeepleMesh] The saved game could not be loaded (" .. tostring(why) .. "); starting a new game.")
        end
    end
    game = restored or assert(ttt.new({ state_options = state_options }))
    registry = sections.board ~= nil and registry_mod.restore(sections.board) or nil
    registry = registry or assert(registry_mod.new())
    guard = assert(suppress_mod.new({ clock = clock }))
    board = ttt_board.new({ game = game, registry = registry, guard = guard, api = tts_board_api() })
    local current_board = board
    local function on_revert(guid, entity, reason) current_board:revert(guid, entity, reason) end
    adjudicator = assert(adjudicate_mod.new({ state = game.state(), adapter = game.board_adapter,
        on_revert = on_revert }))
    reconciler = assert(reconcile_mod.new({ registry = registry, guard = guard, state = game.state(),
        adapter = game.board_adapter, on_revert = on_revert, adjudicator = adjudicator }))
    agents = queue_mod.new({
        adapter = game,
        revision = game.queue_revision(), -- the adapter's transaction owns the revision bump
        log = agent_log.new({ clock = clock }), -- kept in memory; no chat sink (D14)
        on_event = agent_events(generation),
    })
    for _, seat in ipairs(game.seat_list()) do
        assert(agents:add_seat(seat, { schema = ttt.ACTION_SCHEMA, system_prompt = game.system_prompt(seat),
            color = seat }))
    end
    live, provider_sig, paused_for_dispute = {}, {}, false
    -- Saved decisions come back paused and invalidated (D15): no reply to a
    -- request from before the load is ever applied. A fresh game starts
    -- paused too, so no model is called before the host presses Start AI.
    local ok = false
    if type(sections.agents) == "table" then
        ok = agents:restore(sections.agents)
        if ok then
            for _, d in ipairs(sections.agents.decisions or {}) do
                if type(d) == "table" and type(d.seat) == "string" then live[d.seat] = d.id end
            end
        end
    end
    if not ok then agents:pause() end
end

-- Old game of a previous load (rewind): stop it so nothing late reaches it.
local function retire_game()
    generation = generation + 1
    if agents then agents:pause() end
    if board then board:dispose() end
    game, registry, guard, board, reconciler, agents, adjudicator = nil, nil, nil, nil, nil, nil, nil
    live, provider_sig, paused_for_dispute = {}, {}, false
    ticking, retick = false, false
end

-- A human moved a mapped object: reconcile it as a proposal (sdk/board).
local function handle_object_event(kind, player_color, object)
    if not reconciler or object == nil then return end
    local okg, guid = pcall(function() return object.getGUID() end)
    if not okg or type(guid) ~= "string" then return end
    local data = nil
    local okp, pos = pcall(function() return object.getPosition() end)
    if okp and pos ~= nil then data = { x = tonumber(pos.x), z = tonumber(pos.z) } end
    local outcome, detail = reconciler:handle({ kind = kind, guid = guid, player = player_color, data = data })
    if outcome == "accepted" then
        board:sync() -- snap the piece onto its cell
        tick()
    elseif outcome == "adjudicate" then
        if not agents:status().paused then
            agents:pause()
            paused_for_dispute = true
        end
        print("[MeepleMesh] A move by " .. tostring(player_color)
            .. " was not allowed by the rules and waits for your decision in the MeepleMesh panel.")
    elseif outcome == "rejected" and type(printToColor) == "function" then
        -- Reasons are the adapter's fixed rule texts (no private data in this game).
        printToColor("[MeepleMesh] That move was put back: " .. tostring(detail)
            .. ". Drop a piece on an empty cell when it is your turn.", player_color)
    end
    render()
end

-- TTS event handlers (global by design; declared in .luacheckrc).
-- script_state is "" on a fresh game (audit SP-4). onLoad also runs on
-- rewind, which drops any in-memory key and in-flight connection test.
function onLoad(script_state)
    -- print() goes to the host's chat only (audit UI-8); log() may be public
    -- (UI-9), so it is not used for anything sensitive.
    print("[MeepleMesh] " .. version.describe() .. " loaded")
    if panel then panel:dispose() end -- rewind: drop the old panel and its key
    if flow then flow:dispose() end   -- and stop the old flow's polling
    retire_game()                     -- and the old game: its late replies are ignored
    if updates then updates:dispose() end -- and the old update check
    newer_save, warned_drop, warned_error = nil, nil, nil
    last_good = ""
    local sections = {}
    if JSON then
        local decoded, why = persist.decode(script_state, { decode = JSON.decode })
        if decoded then
            sections = decoded
            if type(script_state) == "string" and script_state ~= "" then
                last_good = script_state -- a failed first save keeps this text
            end
        elseif why == "newer save version" then
            newer_save = script_state
            print("[MeepleMesh] This save was made by a newer MeepleMesh version. Its settings were not "
                .. "loaded and will be kept unchanged when the game saves. Update MeepleMesh to use them.")
        elseif why == "corrupt save" then
            print("[MeepleMesh] The saved MeepleMesh settings could not be read; starting with defaults.")
        end
        -- "unrecognized save": a foreign script_state; start with defaults silently.
    end
    build_game(sections)
    panel = host_panel.new({
        ui = ui_adapter,
        version = version,
        test_connection = test_connection,
        allow_key_entry = ALLOW_IN_TTS_KEY_ENTRY,
        saved = sections.host_config,
        players = seated_players(),
        current_host = current_host,
        seat_list = game.seat_list(), -- X and O seats (TTS colours) from the adapter
    })
    flow = connect_flow.new({ saved = sections.connector })
    panel:add_section(flow:section())
    panel:add_section(adjudication_section.new({
        get_queue = function() return adjudicator end,
    }))
    panel:add_section(ttt_section.new({
        status = game_status,
        new_game = new_game,
        toggle_ai = toggle_ai,
        retry = retry_ai,
    }))
    updates = updates_mod.new({ state = sections.updates })
    panel:add_section(updates_section.new({ checker = updates }))
    panel:render()
    -- Automatic update check (skipped on dev builds and when opted out). The
    -- one-line notice goes to the host only: print() reaches the host's chat
    -- alone (audit UI-8). Nothing is downloaded or installed.
    local checker = updates
    if checker:on_load() then
        checker:subscribe(function(c)
            local line = c:take_announcement()
            if line then print(line) end
        end)
    end
    -- Connector mode: find the Connector again (it may have moved to another port).
    flow:refresh_on_load(panel)
    board:sync() -- map GUIDs from memos, spawn what is missing, project the state
    sync_providers()
    tick()
    render()
end

-- Global onSave runs on every save and rewind checkpoint (~10 s, SP-3): keep
-- it small. Only the non-secret settings whitelist is saved (D12, D13); the
-- envelope (sdk/state/persist.lua, issue #8) scans every string for the
-- in-memory key before it is written and never overwrites a newer save.
function onSave()
    if not panel or not JSON then return "" end
    if newer_save then return newer_save end
    local sections = { host_config = panel:saved(), connector = flow and flow:saved() or nil }
    if game then
        -- Game snapshots (issue #10): plain, non-secret data. Disputed moves
        -- are memory-only by design (#9): after a load the board is projected
        -- from the saved state again, so old disputes are void.
        sections.game = game.serialize()
        sections.board = registry:serialize()
        sections.agents = agents:serialize()
    end
    if updates then sections.updates = updates:export_state() end -- plain, non-secret (#33)
    local text, why, report = persist.encode(sections,
        { encode = JSON.encode, is_secret = function(s) return panel:leaks_key(s) end, drop_order = { "agents" } })
    if text then report = why end -- success: (text, report); failure: (nil, reason, report)
    local dropped = report and report.dropped
    local names = {}
    for name in pairs(dropped or {}) do names[#names + 1] = name end
    table.sort(names)
    local signature = table.concat(names, ",")
    if signature ~= "" then
        if signature ~= warned_drop then
            print("[MeepleMesh] Some settings were not saved because they look like an API key: "
                .. signature .. ". Keys are never saved; re-enter them after loading.")
            warned_drop = signature
        end
    else
        warned_drop = nil
    end
    if text then
        warned_error = nil -- a good save clears the error-warning state
        last_good = text
        return text
    end
    if why ~= warned_error then
        print("[MeepleMesh] Settings could not be saved (" .. why .. "); keeping the previous save.")
        warned_error = why
    end
    return last_good
end

function onPlayerConnect(_player)
    refresh_players(nil)
    after_ui()
end

function onPlayerDisconnect(player)
    -- The leaving player may still be listed during this event (unverified).
    refresh_players(player and player.color)
    if Wait then Wait.frames(function() refresh_players(nil); after_ui() end, 1) end
end

function onPlayerChangeColor(_color)
    refresh_players(nil)
    after_ui()
end

-- Human moves: a drop of a mapped piece is a proposal (sdk/board/reconcile).
function onObjectDrop(player_color, object)
    handle_object_event("onObjectDrop", player_color, object)
end

-- XML UI event handlers named in mod/global.xml. TTS passes
-- (player, value, id); the controller ignores everyone but the host.
-- luacheck: globals mmUiClick mmUiEndEdit mmUiKeyEndEdit
function mmUiClick(player, _value, id)
    if not panel then return end
    local was_open = panel.panel_open
    if panel:on_click(player, id) then after_ui() end
    -- First time the host opens the panel in this save: start the setup guide.
    if flow and not was_open and panel.panel_open then flow:on_panel_opened(panel) end
end

function mmUiEndEdit(player, value, id)
    if panel and panel:on_end_edit(player, value, id) then after_ui() end
end

-- Key field: onEndEdit only, never onValueChanged (audit UI-4, D12).
function mmUiKeyEndEdit(player, value, id)
    if panel then panel:on_key_end_edit(player, value, id) end
end
