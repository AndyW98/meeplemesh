-- adapters/tictactoe/panel_section.lua: host-panel section for the game (issue #10).
--
--   local section = require("adapters.tictactoe.panel_section").new({
--       status = function() return { game = "...", ai = "...", ai_level = "info"|"warning"|"error",
--                                        ai_running = bool, can_retry = bool } end,
--       new_game = function() ... end,
--       toggle_ai = function() ... end,
--       retry = function() ... end,
--   })
--   panel:add_section(section)
--
-- Shows the game status and three host controls: New game, Start/Pause AI
-- and Retry AI move (only while the AI runs and a decision waits for the host). The
-- host panel controller (sdk/ui/host_panel.lua) routes clicks only from the
-- host and re-renders after a section handled one, so nothing here touches
-- TTS. Element ids start with "mm_ttt_" and live in mod/global.xml.
--
-- Lua 5.2 / MoonSharp only. No TTS globals.

local M = {}

M.PREFIX = "mm_ttt_"
M.IDS = {
    root = "mm_ttt_root",
    title = "mm_ttt_title",
    status = "mm_ttt_status",
    ai_status = "mm_ttt_ai_status",
    new_game = "mm_ttt_new",
    ai = "mm_ttt_ai",
    retry = "mm_ttt_retry",
}

local MAX_TEXT = 160

-- Same colours as the host panel (sdk/ui/host_panel.lua M.COLORS). The AI
-- line is yellow when the host has to act and red when a move failed (#57).
M.COLORS = { error = "#FF6B6B", warning = "#FFC857", ok = "#8BE28B", info = "#CCCCCC" }

local function set(d, id, attr, value)
    d[id] = d[id] or {}
    d[id][attr] = value
end

local function text(value)
    value = tostring(value or "")
    if #value > MAX_TEXT then value = value:sub(1, MAX_TEXT) end
    return value
end

function M.new(opts)
    assert(type(opts) == "table" and type(opts.status) == "function", "panel_section needs status()")
    for _, name in ipairs({ "new_game", "toggle_ai", "retry" }) do
        assert(type(opts[name]) == "function", "panel_section needs " .. name .. "()")
    end
    local section = {}

    function section.owns(id)
        return type(id) == "string" and id:sub(1, #M.PREFIX) == M.PREFIX
    end

    -- Only the host reaches this (the controller checks); errors are contained.
    function section.on_click(_, _, id)
        if id == M.IDS.new_game then pcall(opts.new_game)
        elseif id == M.IDS.ai then pcall(opts.toggle_ai)
        elseif id == M.IDS.retry then pcall(opts.retry)
        end
    end

    function section.render(_, d)
        local ok, s = pcall(opts.status)
        if not ok or type(s) ~= "table" then
            set(d, M.IDS.root, "active", "false")
            return
        end
        set(d, M.IDS.root, "active", "true")
        set(d, M.IDS.title, "value", "Tic-tac-toe")
        set(d, M.IDS.status, "value", text(s.game))
        set(d, M.IDS.ai_status, "value", text(s.ai))
        set(d, M.IDS.ai_status, "color", M.COLORS[s.ai_level] or M.COLORS.info)
        set(d, M.IDS.ai, "text", s.ai_running and "Pause AI" or "Start AI")
        set(d, M.IDS.retry, "active", s.can_retry and "true" or "false")
    end

    return section
end

return M
