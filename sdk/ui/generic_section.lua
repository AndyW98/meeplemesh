-- sdk/ui/generic_section.lua: host-panel section "Generic game" (issues #16, #66).
--
--   local section = require("sdk.ui.generic_section").new({ game = controls })
--   panel:add_section(section)
--
-- The controls of generic mode (sdk/host/generic_mode.lua) for the host:
-- a separate host-only window (mod/global.xml mm_gen_root; Hide folds it):
-- whose turn it is (Next seat / No one), Start AI / Pause AI, Retry AI move,
-- Continue (after the per-turn action limit), the AI seats' open questions
-- (answer field + Skip), the recent AI moves (Object / Revert), the mod
-- buttons the AI may press (Find buttons, Allow / Allowed, More) and the
-- last apply error. Game-agnostic: it shows only what generic_mode reports.
--
-- `controls` (all functions; errors are contained):
--   status() -> { turn, ai, ai_level, ai_running, can_retry, can_continue, error }
--   questions() -> list of { seat, question, to }
--   moves() -> list of { id, seat, text, state }, newest first
--   buttons() -> { rows = list of { text, allowed }, page, pages, found }
--   next_seat(), clear_turn(), toggle_ai(), retry(), continue_turn(),
--   answer(seat, text, player), skip(seat), object(move_id, player),
--   revert(move_id), scan_buttons(), toggle_button(row), next_button_page()
--   Actions may return (nil, message): the message is shown in the section.
--
-- Host-only: sdk/ui/host_panel.lua routes clicks and edits only from the
-- host and re-renders afterwards; nothing here touches TTS. Element ids
-- start with "mm_gen_" and live in mod/global.xml (inactive until rendered,
-- so the Global install never shows this section).
--
-- Lua 5.2 / MoonSharp only. No TTS globals.

local M = {}

M.PREFIX = "mm_gen_"
M.QUESTION_ROWS = 2
M.MOVE_ROWS = 3
M.BUTTON_ROWS = 4
-- Window heights. FULL_HEIGHT must equal the height of mm_gen_root in
-- mod/global.xml (checked by a spec). FOLDED_HEIGHT holds just the title bar
-- (28 row + 12 padding + margin). Whether TTS honours a runtime change of a
-- Panel's height this way is UNVERIFIED (owner: in-game check, issue #88).
M.FULL_HEIGHT = 620
M.FOLDED_HEIGHT = 50

M.IDS = {
    root = "mm_gen_root",
    title = "mm_gen_title",
    minimize = "mm_gen_min",
    body = "mm_gen_body",
    turn = "mm_gen_turn",
    next_seat = "mm_gen_next",
    clear_turn = "mm_gen_noturn",
    ai = "mm_gen_ai",
    retry = "mm_gen_retry",
    continue = "mm_gen_continue",
    ai_status = "mm_gen_ai_status",
    error = "mm_gen_error",
    notice = "mm_gen_notice",
    questions_title = "mm_gen_q_title",
    moves_title = "mm_gen_mv_title",
    buttons_title = "mm_gen_btn_title",
    scan = "mm_gen_btn_scan",
    more = "mm_gen_btn_more",
    buttons_info = "mm_gen_btn_info",
}

M.COLORS = { error = "#FF6B6B", warning = "#FFC857", ok = "#8BE28B", info = "#CCCCCC" }

local MAX_TEXT = 160

function M.question_ids(i)
    return { row = "mm_gen_q_row_" .. i, text = "mm_gen_q_text_" .. i, answer = "mm_gen_q_answer_" .. i,
        skip = "mm_gen_q_skip_" .. i }
end

function M.move_ids(i)
    return { row = "mm_gen_mv_row_" .. i, text = "mm_gen_mv_text_" .. i, object = "mm_gen_mv_object_" .. i,
        revert = "mm_gen_mv_revert_" .. i }
end

function M.button_ids(i)
    return { row = "mm_gen_btn_row_" .. i, text = "mm_gen_btn_text_" .. i, allow = "mm_gen_btn_allow_" .. i,
        mode = "mm_gen_btn_mode_" .. i }
end

--- Every element id of the section (for the XML check).
function M.all_ids()
    local out = {}
    for _, id in pairs(M.IDS) do out[#out + 1] = id end
    for i = 1, M.QUESTION_ROWS do for _, id in pairs(M.question_ids(i)) do out[#out + 1] = id end end
    for i = 1, M.MOVE_ROWS do for _, id in pairs(M.move_ids(i)) do out[#out + 1] = id end end
    for i = 1, M.BUTTON_ROWS do for _, id in pairs(M.button_ids(i)) do out[#out + 1] = id end end
    table.sort(out)
    return out
end

local function set(d, id, attr, value)
    d[id] = d[id] or {}
    d[id][attr] = value
end

local function text(value, max_len)
    value = tostring(value or "")
    max_len = max_len or MAX_TEXT
    if #value > max_len then value = value:sub(1, max_len) end
    return value
end

local function bool(v) return v and "true" or "false" end

-- Which row control an id names: kind ("q_skip", "q_answer", "mv_object",
-- "mv_revert", "btn_allow") and the row, or nil.
local function row_target(id)
    for i = 1, M.QUESTION_ROWS do
        local ids = M.question_ids(i)
        if id == ids.skip then return "q_skip", i end
        if id == ids.answer then return "q_answer", i end
    end
    for i = 1, M.MOVE_ROWS do
        local ids = M.move_ids(i)
        if id == ids.object then return "mv_object", i end
        if id == ids.revert then return "mv_revert", i end
    end
    for i = 1, M.BUTTON_ROWS do
        if id == M.button_ids(i).allow then return "btn_allow", i end
        if id == M.button_ids(i).mode then return "btn_mode", i end
    end
    return nil
end

local function player_colour(player)
    local ok, c = pcall(function() return player.color end)
    if ok and type(c) == "string" and c ~= "" then return c end
    return "Host"
end

function M.new(opts)
    assert(type(opts) == "table" and type(opts.game) == "table", "generic_section needs game controls")
    local game = opts.game
    for _, name in ipairs({ "status", "questions", "moves", "buttons", "next_seat", "clear_turn", "toggle_ai",
        "retry", "continue_turn", "answer", "skip", "object", "revert", "scan_buttons", "toggle_button",
        "next_button_page" }) do
        assert(type(game[name]) == "function", "generic_section needs " .. name .. "()")
    end
    local section = {}
    local notice = "" -- result of the last host action that failed
    local folded = false

    local function call(name, ...)
        local ok, res, why = pcall(game[name], ...)
        if not ok then
            notice = "That did not work (internal error)."
        elseif res == nil and why ~= nil then
            notice = text(why)
        else
            notice = ""
        end
    end

    local function list(name)
        local ok, l = pcall(game[name])
        return ok and type(l) == "table" and l or {}
    end

    function section.owns(id)
        return type(id) == "string" and id:sub(1, #M.PREFIX) == M.PREFIX
    end

    function section.on_click(_, player, id)
        local IDS = M.IDS
        if id == IDS.minimize then folded = not folded
        elseif id == IDS.next_seat then call("next_seat")
        elseif id == IDS.clear_turn then call("clear_turn")
        elseif id == IDS.ai then call("toggle_ai")
        elseif id == IDS.retry then call("retry")
        elseif id == IDS.continue then call("continue_turn")
        elseif id == IDS.scan then call("scan_buttons")
        elseif id == IDS.more then call("next_button_page")
        else
            local kind, row = row_target(id)
            if kind == "q_skip" then
                local q = list("questions")[row]
                if q then call("skip", q.seat) end
            elseif kind == "mv_object" then
                local m = list("moves")[row]
                if m then call("object", m.id, player_colour(player)) end
            elseif kind == "mv_revert" then
                local m = list("moves")[row]
                if m then call("revert", m.id) end
            elseif kind == "btn_allow" then
                call("toggle_button", row)
            elseif kind == "btn_mode" and type(game.toggle_button_direct) == "function" then
                call("toggle_button_direct", row) -- #89: optional control
            end
        end
    end

    -- The answer field: onEndEdit. The field is emptied afterwards.
    function section.on_end_edit(ctrl, player, value, id)
        local kind, row = row_target(id)
        if kind ~= "q_answer" then return end
        local ids = M.question_ids(row)
        -- Force the next render to send the empty text again.
        if ctrl and type(ctrl.applied) == "table" then ctrl.applied[ids.answer .. "\0text"] = nil end
        local q = list("questions")[row]
        local answer = tostring(value or "")
        if q and answer:find("%S") then call("answer", q.seat, answer, player_colour(player)) end
    end

    function section.render(_, d)
        local IDS = M.IDS
        local ok, s = pcall(game.status)
        if not ok or type(s) ~= "table" then
            set(d, IDS.root, "active", "false")
            return
        end
        set(d, IDS.root, "active", "true")
        set(d, IDS.title, "value", "Generic game")
        set(d, IDS.body, "active", bool(not folded))
        set(d, IDS.root, "height", tostring(folded and M.FOLDED_HEIGHT or M.FULL_HEIGHT))
        set(d, IDS.minimize, "text", folded and "Show" or "Hide")
        set(d, IDS.turn, "value", text(s.turn))
        set(d, IDS.ai_status, "value", text(s.ai))
        set(d, IDS.ai_status, "color", M.COLORS[s.ai_level] or M.COLORS.info)
        set(d, IDS.ai, "text", s.ai_running and "Pause AI" or "Start AI")
        set(d, IDS.retry, "active", bool(s.can_retry))
        set(d, IDS.continue, "active", bool(s.can_continue))
        set(d, IDS.error, "active", bool(s.error))
        set(d, IDS.error, "value", s.error and text("Last AI action failed: " .. s.error) or "")
        set(d, IDS.error, "color", M.COLORS.error)
        set(d, IDS.notice, "active", bool(notice ~= ""))
        set(d, IDS.notice, "value", notice)
        set(d, IDS.notice, "color", M.COLORS.warning)

        local qs = list("questions")
        set(d, IDS.questions_title, "active", bool(#qs > 0))
        set(d, IDS.questions_title, "value", "AI questions (" .. #qs .. ")")
        for i = 1, M.QUESTION_ROWS do
            local ids, q = M.question_ids(i), qs[i]
            set(d, ids.row, "active", bool(q))
            set(d, ids.answer, "text", "")
            if q then
                local to = q.to == "players" and " (to the table)" or ""
                set(d, ids.text, "value", text(tostring(q.seat) .. to .. ": " .. tostring(q.question)))
            end
        end

        local moves = list("moves")
        set(d, IDS.moves_title, "active", bool(#moves > 0))
        set(d, IDS.moves_title, "value", "Recent AI moves")
        for i = 1, M.MOVE_ROWS do
            local ids, m = M.move_ids(i), moves[i]
            set(d, ids.row, "active", bool(m))
            if m then
                local state = m.state ~= "done" and (" [" .. tostring(m.state) .. "]") or ""
                set(d, ids.text, "value", text(tostring(m.text) .. state))
                set(d, ids.object, "interactable", bool(m.state == "done"))
                set(d, ids.revert, "interactable", bool(m.state == "done" or m.state == "disputed"))
            end
        end

        local b = list("buttons")
        local rows = type(b.rows) == "table" and b.rows or {}
        set(d, IDS.buttons_title, "value", "Mod buttons the AI may press")
        local info
        if b.found == nil then
            info = "Press Find buttons to list the buttons on the table."
        elseif (b.found or 0) == 0 then
            info = "No buttons found on public objects."
        else
            info = tostring(b.found) .. " buttons found, page " .. tostring(b.page or 1) .. " of "
                .. tostring(b.pages or 1) .. "."
        end
        set(d, IDS.buttons_info, "value", info)
        set(d, IDS.more, "active", bool((b.pages or 1) > 1))
        for i = 1, M.BUTTON_ROWS do
            local ids, r = M.button_ids(i), rows[i]
            set(d, ids.row, "active", bool(r))
            if r then
                set(d, ids.text, "value", text(r.text, 80))
                set(d, ids.allow, "text", r.allowed and "Allowed" or "Allow")
                -- #89: an allowed button is handed to a person unless the host
                -- lets the AI press it directly (only safe when the button does
                -- not depend on who clicks it).
                set(d, ids.mode, "active", bool(r.allowed and type(game.toggle_button_direct) == "function"))
                set(d, ids.mode, "text", r.direct and "AI presses" or "Ask a person")
            end
        end
    end

    return section
end

return M
