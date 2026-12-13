-- mod/global.lua: entry point of the MeepleMesh Global script.
--
-- For games built for MeepleMesh (the reference tic-tac-toe game). To add
-- MeepleMesh to an EXISTING mod without touching its Global script or UI, use
-- the controller object instead (mod/controller.lua, issue #66).
--
-- The build bundles this file and every module it requires into
-- build/mod/global.lua, which is what TTS loads (audit D1). Keep this file
-- thin: the host core (panel, connection, seats, queue loop, persistence) is
-- sdk/host/runtime.lua, shared with the controller. This file defines the
-- tic-tac-toe game mode (adapters/tictactoe, issue #10: rules, board and
-- panel section) with the board reconciler and adjudicator (sdk/board), and
-- wires the TTS events to the runtime.

local runtime_mod = require("sdk.host.runtime")
local ui_target = require("sdk.ui.target")
local adjudication_section = require("sdk.ui.adjudication_section")
local registry_mod = require("sdk.board.registry")
local suppress_mod = require("sdk.board.suppress")
local reconcile_mod = require("sdk.board.reconcile")
local adjudicate_mod = require("sdk.board.adjudicate")
local agent_messages = require("sdk.agents.messages")
local host_panel_mod = require("sdk.ui.host_panel")
-- The game adapter (issue #10): the reference tic-tac-toe game.
local ttt = require("adapters.tictactoe.adapter")
local ttt_board = require("adapters.tictactoe.tts_board")
local ttt_section = require("adapters.tictactoe.panel_section")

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
        -- #104: stand up pieces that tipped over after a spawn or move
        after = Wait and function(fn, seconds) Wait.time(fn, seconds) end or nil,
    }
end

-- The tic-tac-toe game mode for sdk/host/runtime.lua. build() runs on every
-- onLoad (which also runs on rewind) and returns a fresh game: the adapter
-- with its sdk/state state, the GUID registry, the suppression guard for our
-- own moves, the TTS board driver, the reconciler for human moves and the
-- host adjudication queue for moves the adapter refused.
local tictactoe_mode = {}

function tictactoe_mode.build(sections, api)
    local clock = api.clock
    local state_options = { clock = clock }
    local restored = nil
    if sections.game ~= nil then
        local why
        restored, why = ttt.restore(sections.game, { state_options = state_options })
        if not restored then
            api.print("[MeepleMesh] The saved game could not be loaded (" .. tostring(why) .. "); starting a new game.")
        end
    end
    local game = restored or assert(ttt.new({ state_options = state_options }))
    local registry = sections.board ~= nil and registry_mod.restore(sections.board) or nil
    registry = registry or assert(registry_mod.new())
    local guard = assert(suppress_mod.new({ clock = clock }))
    local board = ttt_board.new({ game = game, registry = registry, guard = guard, api = tts_board_api() })
    local function on_revert(guid, entity, reason) board:revert(guid, entity, reason) end
    local adjudicator = assert(adjudicate_mod.new({ state = game.state(), adapter = game.board_adapter,
        on_revert = on_revert }))
    local reconciler = assert(reconcile_mod.new({ registry = registry, guard = guard, state = game.state(),
        adapter = game.board_adapter, on_revert = on_revert, adjudicator = adjudicator }))
    local paused_for_dispute = false

    local g = {
        adapter = game,
        revision = game.queue_revision(), -- the adapter's transaction owns the revision bump
        seat_list = game.seat_list,
        pending = game.pendingDecisions,
    }

    function g.seat_config(seat)
        return { schema = ttt.ACTION_SCHEMA, system_prompt = game.system_prompt(seat), color = seat }
    end

    function g.serialize(out)
        -- Game snapshots (issue #10): plain, non-secret data. Disputed moves
        -- are memory-only by design (#9): after a load the board is projected
        -- from the saved state again, so old disputes are void.
        out.game = game.serialize()
        out.board = registry:serialize()
    end

    -- Status for the game's panel section.
    local function game_status()
        local agents = api.agents()
        if not agents then return nil end
        local s = agents:status()
        local any_ai = false
        for _, seat in ipairs(game.seat_list()) do
            if api.seat_kind(seat) == "ai" then any_ai = true end
        end
        -- #57: the line always names the one control that makes the next AI
        -- move happen. While the AI is paused (always after a load, D15) Retry
        -- would send nothing, so it is hidden and Start AI asks again instead.
        local ready, reasons = true, nil
        local panel = api.panel()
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
            if panel and panel.paused_ready_text then ai, level = panel:paused_ready_text() end
        elseif #s.awaiting > 0 then
            local first = agents:first_awaiting()
            ai, level = agent_messages.awaiting(first and first.seat, first and first.reason), "error"
        elseif s.current then
            local endpoint = panel and host_panel_mod.endpoint_label(panel.config and panel.config.base_url)
            ai = agent_messages.thinking(s.current.seat, s.current.waited_s, endpoint)
        else
            ai = "AI running."
        end
        return { game = game.status_text(), ai = ai, ai_level = level, ai_running = not s.paused,
            can_retry = not s.paused and #s.awaiting > 0 }
    end

    local function new_game()
        api.without_tick(function() -- no re-queueing for the old position while it is reset
            game.new_game()
            api.forget_decisions()
            adjudicator:revert_all("new game")
            paused_for_dispute = false
        end)
        board:sync()
        api.tick()
    end

    local function toggle_ai()
        local agents = api.agents()
        if agents and agents:status().paused then paused_for_dispute = false end
        api.toggle_ai()
    end

    function g.sections()
        return {
            adjudication_section.new({ get_queue = function() return adjudicator end }),
            ttt_section.new({ status = game_status, new_game = new_game, toggle_ai = toggle_ai,
                retry = api.retry_ai }),
        }
    end

    function g.on_applied() board:sync() end -- animate the AI's move (inside the guard)

    function g.on_loaded() board:sync() end -- map GUIDs from memos, spawn what is missing, project the state

    -- Disputes settled in the panel: let the AI go on.
    function g.on_ui_settle()
        if paused_for_dispute and adjudicator:count() == 0 then
            paused_for_dispute = false
            api.agents():resume()
        end
    end

    function g.on_ui_synced() board:sync() end

    -- A human moved a mapped object: reconcile it as a proposal (sdk/board).
    function g.on_object_event(kind, player_color, object)
        if object == nil then return end
        local okg, guid = pcall(function() return object.getGUID() end)
        if not okg or type(guid) ~= "string" then return end
        local data = nil
        local okp, pos = pcall(function() return object.getPosition() end)
        if okp and pos ~= nil then data = { x = tonumber(pos.x), z = tonumber(pos.z) } end
        local outcome, detail = reconciler:handle({ kind = kind, guid = guid, player = player_color, data = data })
        local agents = api.agents()
        if outcome == "accepted" then
            board:sync() -- snap the piece onto its cell
            api.tick()
        elseif outcome == "adjudicate" then
            if not agents:status().paused then
                agents:pause()
                paused_for_dispute = true
            end
            api.print("[MeepleMesh] A move by " .. tostring(player_color)
                .. " was not allowed by the rules and waits for your decision in the MeepleMesh panel.")
        elseif outcome == "rejected" and type(printToColor) == "function" then
            -- Reasons are the adapter's fixed rule texts (no private data in this game).
            printToColor("[MeepleMesh] That move was put back: " .. tostring(detail)
                .. ". Drop a piece on an empty cell when it is your turn.", player_color)
        end
        api.render()
    end

    function g.dispose() board:dispose() end

    return g
end

-- The Global script owns the Global UI (mod/global.xml, pasted by the host):
-- the panel only updates its elements (audit UI-6), it never rebuilds them.
local runtime = runtime_mod.new({
    ui = ui_target.global_owned(),
    mode = tictactoe_mode,
    test_connection = test_connection,
    allow_key_entry = ALLOW_IN_TTS_KEY_ENTRY,
})

-- TTS event handlers (global by design; declared in .luacheckrc).
-- script_state is "" on a fresh game (audit SP-4).
function onLoad(script_state)
    runtime:on_load(script_state)
end

-- Global onSave runs on every save and rewind checkpoint (~10 s, SP-3).
function onSave()
    return runtime:on_save()
end

function onPlayerConnect(_player)
    runtime:on_player_connect()
end

function onPlayerDisconnect(player)
    runtime:on_player_disconnect(player)
end

function onPlayerChangeColor(_color)
    runtime:on_player_change_color()
end

-- Human moves: a drop of a mapped piece is a proposal (sdk/board/reconcile).
function onObjectDrop(player_color, object)
    runtime:on_object_event("onObjectDrop", player_color, object)
end

-- XML UI event handlers named in mod/global.xml. TTS passes
-- (player, value, id); the runtime ignores everyone but the host.
-- luacheck: globals mmUiClick mmUiEndEdit mmUiKeyEndEdit
function mmUiClick(player, value, id)
    runtime:ui_click(player, value, id)
end

function mmUiEndEdit(player, value, id)
    runtime:ui_end_edit(player, value, id)
end

-- Key field: onEndEdit only, never onValueChanged (audit UI-4, D12).
function mmUiKeyEndEdit(player, value, id)
    runtime:ui_key_end_edit(player, value, id)
end
