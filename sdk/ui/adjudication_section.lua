-- sdk/ui/adjudication_section.lua: host-panel section for disputed moves (#9).
--
-- Lists the moves the game adapter rejected that wait for the host's
-- decision (the sdk/board/adjudicate.lua queue). The section is host-only
-- because sdk/ui/host_panel.lua's controller routes clicks only from the
-- host, and the controller re-renders after a section handled a click, so
-- nothing here touches TTS: the XML it drives lives in mod/global.xml and
-- its element ids all start with "mm_adj_". At most M.ROWS items are shown
-- (oldest first) plus a "+N more waiting" counter for the rest.
--
-- Lua 5.2 / MoonSharp only. No TTS globals.

local M = {}

M.PREFIX = "mm_adj_"
M.ROWS = 3

M.IDS = {
    root = "mm_adj_root",
    title = "mm_adj_title",
    more = "mm_adj_more",
    status = "mm_adj_status",
}

local MAX_REASON = 120
local MAX_ROW_TEXT = 140
local APPLY_ERROR = "Could not apply the decision."

--- Element ids of one disputed-move row (i = 1..M.ROWS).
function M.row_ids(i)
    local base = M.PREFIX
    return {
        row = base .. "row_" .. i,
        text = base .. "text_" .. i,
        accept = base .. "accept_" .. i,
        revert = base .. "revert_" .. i,
    }
end

local function set(d, id, attr, value)
    d[id] = d[id] or {}
    d[id][attr] = value
end

local function truncate(text, max_len)
    if #text > max_len then return text:sub(1, max_len) end
    return text
end

-- The row (1..M.ROWS) and the button ("accept" or "revert") an id names,
-- or nil for any other id.
local function click_target(id)
    if type(id) ~= "string" then return nil end
    for i = 1, M.ROWS do
        local ids = M.row_ids(i)
        if id == ids.accept then return i, "accept" end
        if id == ids.revert then return i, "revert" end
    end
    return nil
end

--- Create the section. `opts.get_queue` (required) is a function returning
-- the sdk/board/adjudicate queue, or nil while no game adapter runs (the
-- section then stays hidden).
function M.new(opts)
    assert(type(opts) == "table" and type(opts.get_queue) == "function",
        "adjudication_section needs get_queue")
    local get_queue = opts.get_queue
    local section = {}
    -- Remembered failure message, cleared by a successful decision (accept or revert).
    local status = ""

    function section.owns(id)
        return type(id) == "string" and id:sub(1, #M.PREFIX) == M.PREFIX
    end

    -- The controller calls this only for the host and re-renders afterwards,
    -- so neither check is repeated here.
    function section.on_click(_, _, id)
        local row, action = click_target(id)
        if not row then return end
        local queue = get_queue()
        if not queue then return end
        local ok, pending = pcall(queue.pending, queue)
        if not ok then
            status = APPLY_ERROR
            return
        end
        local item = pending and pending[row]
        if not item then return end -- a row beyond the pending list
        if action == "accept" then
            -- queue:accept returns true, or (nil, reason); a raising queue is an error.
            local called, applied, why = pcall(queue.accept, queue, item.id)
            if not called then
                status = APPLY_ERROR
            elseif applied ~= true then
                status = "Could not accept: " .. truncate(tostring(why), MAX_REASON)
            else
                status = ""
            end
        else
            local called, reverted = pcall(queue.revert, queue, item.id)
            if not called then
                status = APPLY_ERROR
            elseif reverted == true then
                status = ""
            end
        end
    end

    function section.render(_, d)
        local queue = get_queue()
        local count = queue and queue:count() or 0
        if queue == nil or count == 0 then
            set(d, M.IDS.root, "active", "false")
            return
        end
        local pending = queue:pending()
        set(d, M.IDS.root, "active", "true")
        set(d, M.IDS.title, "value", "Disputed moves (" .. count .. ")")
        for i = 1, M.ROWS do
            local ids = M.row_ids(i)
            local item = pending[i]
            set(d, ids.row, "active", item and "true" or "false")
            if item then
                set(d, ids.text, "value", truncate(item.seat .. " " .. item.kind .. " "
                    .. item.entity .. ": " .. item.reason .. " (" .. item.action_type .. ")",
                    MAX_ROW_TEXT))
            end
        end
        if count > M.ROWS then
            set(d, M.IDS.more, "active", "true")
            set(d, M.IDS.more, "value", "+" .. (count - M.ROWS) .. " more waiting")
        else
            set(d, M.IDS.more, "active", "false")
        end
        if status ~= "" then
            set(d, M.IDS.status, "active", "true")
            set(d, M.IDS.status, "value", status)
        else
            set(d, M.IDS.status, "active", "false")
        end
    end

    return section
end

return M
