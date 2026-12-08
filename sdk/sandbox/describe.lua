-- sdk/sandbox/describe.lua: words for table objects, bounded (issue #14).
--
--   local describe = require("sdk.sandbox.describe")
--   describe.object(view_record, { label = "optional extra label" })  -> "Soldier; figure; orange tint"
--   describe.location(view_record, seat)                               -> "in Region 5" / "in your hand" / ...
--   describe.areas(groups)                                             -> bounded listing (see below)
--
-- Game-agnostic: everything comes from object metadata, in this order:
-- name, description, tags, type, face-down state, stack count, container
-- contents (count; names only with show_contents), colour tint, then an
-- OPTIONAL caller label (the future per-mod mapping, #61; describe works with
-- none), then the object's buttons with their 0-based index (#90; tooltip and
-- click-function name for buttons without a label). Never coordinates,
-- never GUIDs.
--
-- Privacy: describe renders what it is given. sdk/sandbox/observe.lua decides
-- what a seat may see and passes either a visible record or an opaque one
-- ({ opaque = true, type, face_down, quantity }) that has no name,
-- description, tags, tint or label to render.
--
-- Bounds (M.LIMITS, tested): one object's text, objects listed per area,
-- areas listed in full, and total bytes of listed text. Past a bound, objects
-- are summarised as counts per type ("and 12 more: 9 card, 3 token").

local handles_mod = require("sdk.sandbox.handles")
local observation = require("sdk.security.observation")

local M = {}

M.LIMITS = {
    max_object_text = 160,   -- bytes of one object's description
    max_field_text = 80,     -- bytes of one description / label field inside it
    max_tags = 5,
    max_contents_names = 10, -- with show_contents only
    max_per_area = 25,       -- objects listed per area; the rest are counted
    max_areas = 40,          -- areas listed (in full or summarised); the rest are counted
    max_total = 8000,        -- bytes of listed object text per observation
    max_buttons = 10,        -- buttons listed per object (#90)
    max_button_field = 48,   -- bytes of one button's label, tooltip or function name
    max_button_text = 120,   -- bytes of one button's words, "#n" included
    max_buttons_text = 700,  -- bytes of one object's button list (after max_object_text)
}

-- Standard TTS player colours as tints (approximate RGB, 0..1). White is the
-- default (untinted) look, so it is never mentioned.
M.TINTS = {
    { "white", 1, 1, 1 }, { "brown", 0.44, 0.23, 0.09 }, { "red", 0.86, 0.1, 0.09 },
    { "orange", 0.96, 0.39, 0.11 }, { "yellow", 0.91, 0.9, 0.17 }, { "green", 0.19, 0.7, 0.17 },
    { "teal", 0.13, 0.69, 0.61 }, { "blue", 0.12, 0.53, 1 }, { "purple", 0.63, 0.13, 0.94 },
    { "pink", 0.96, 0.44, 0.81 }, { "grey", 0.5, 0.5, 0.5 }, { "black", 0.1, 0.1, 0.1 },
}

local cut = observation.cut_utf8

local function clip(s, max)
    if type(s) ~= "string" then return nil end
    s = string.gsub(s, "[%z\1-\31\127]", " ")
    s = string.gsub(s, "%s+", " ")
    s = string.gsub(s, "^ ", "")
    s = string.gsub(s, " $", "")
    if s == "" then return nil end
    if #s > max then s = cut(s, max - 3) .. "..." end
    return s
end

--- Nearest colour word for a tint { r, g, b }, or nil for white / unknown.
function M.tint_word(tint)
    if type(tint) ~= "table" or type(tint.r) ~= "number" or type(tint.g) ~= "number"
        or type(tint.b) ~= "number" then
        return nil
    end
    local best, best_d
    for _, c in ipairs(M.TINTS) do
        local d = (tint.r - c[2]) ^ 2 + (tint.g - c[3]) ^ 2 + (tint.b - c[4]) ^ 2
        if best_d == nil or d < best_d then best, best_d = c[1], d end
    end
    if best == "white" then return nil end
    return best
end

local function plural(n, word)
    if n == 1 then return "1 " .. word end
    return n .. " " .. word .. "s"
end

local function contents_text(r, show)
    local c = r.contents
    if type(c) ~= "table" or type(c.count) ~= "number" then return nil end
    local noun = handles_mod.noun(r.type)
    local s
    if noun == "deck" then
        s = "deck of " .. plural(c.count, "card")
    else
        s = "holds " .. plural(c.count, "item")
    end
    if show and type(c.names) == "table" and #c.names > 0 then
        local names = {}
        for i = 1, math.min(#c.names, M.LIMITS.max_contents_names) do
            names[#names + 1] = clip(c.names[i], 40) or "unnamed"
        end
        s = s .. ": " .. table.concat(names, ", ")
        if #c.names > #names then s = s .. ", ..." end
    end
    return s
end

--- One object's description. r: a visible record (fields from
-- sdk/sandbox/reader) or an opaque one ({ opaque = true, type, face_down,
-- quantity, contents = { count } }). options: label (extra caller label,
-- optional), show_contents (container entry names; default false).
-- Returns a string of at most LIMITS.max_object_text bytes, plus the button
-- list (at most "; buttons: " and LIMITS.max_buttons_text bytes).
function M.object(r, options)
    options = options or {}
    local noun = handles_mod.noun(r.type)
    local parts = {}
    if r.opaque then
        local s = (r.face_down and "face-down " or "hidden ") .. noun
        if r.contents and type(r.contents.count) == "number" then
            s = s .. " (" .. plural(r.contents.count, noun == "deck" and "card" or "item") .. ")"
        elseif type(r.quantity) == "number" and r.quantity > 1 then
            s = s .. " (stack of " .. r.quantity .. ")"
        end
        return s
    end
    local name = clip(r.name, M.LIMITS.max_field_text)
    parts[#parts + 1] = name or ("unnamed " .. noun)
    local desc = clip(r.description, M.LIMITS.max_field_text)
    if desc then parts[#parts + 1] = "\"" .. desc .. "\"" end
    if type(r.tags) == "table" and #r.tags > 0 then
        local tags = {}
        for i = 1, math.min(#r.tags, M.LIMITS.max_tags) do tags[#tags + 1] = clip(r.tags[i], 24) end
        parts[#parts + 1] = "tags: " .. table.concat(tags, ", ")
    end
    if name then parts[#parts + 1] = noun end -- "unnamed <noun>" already says it
    if r.face_down then parts[#parts + 1] = "face down" end
    local contents = contents_text(r, options.show_contents)
    if contents then
        parts[#parts + 1] = contents
    elseif type(r.quantity) == "number" and r.quantity > 1 then
        parts[#parts + 1] = "stack of " .. r.quantity
    end
    local tint = M.tint_word(r.tint)
    if tint then parts[#parts + 1] = tint .. " tint" end
    local label = clip(options.label, M.LIMITS.max_field_text)
    if label then parts[#parts + 1] = "label: " .. label end
    local s = table.concat(parts, "; ")
    if #s > M.LIMITS.max_object_text then s = cut(s, M.LIMITS.max_object_text - 3) .. "..." end
    local buttons = M.buttons(r.buttons)
    if buttons then s = s .. "; buttons: " .. buttons end
    return s
end

--- Words for one button record { index, label, tooltip, click_function }
-- (a plain label string is accepted too), without its index: the label;
-- the tooltip when it adds something; and, when the label is empty, the
-- tooltip and the click-function name so blank buttons can be told apart
-- (#90). Returns a string (never empty).
function M.button_words(b)
    if type(b) == "string" then b = { label = b } end
    if type(b) ~= "table" then return "button" end
    local label = clip(b.label, M.LIMITS.max_button_field)
    local tooltip = clip(b.tooltip, M.LIMITS.max_button_field)
    if label then
        if tooltip and tooltip ~= label then return label .. " (tooltip: " .. tooltip .. ")" end
        return label
    end
    local extra = {}
    if tooltip then extra[#extra + 1] = "tooltip: " .. tooltip end
    local fn = clip(b.click_function, M.LIMITS.max_button_field)
    if fn then extra[#extra + 1] = "function: " .. fn end
    if #extra == 0 then return "(no label)" end
    return "(no label; " .. table.concat(extra, "; ") .. ")"
end

--- The button list of one object: "#0 +1, #1 -1, #2 (no label; tooltip:
-- Choose Alpha; function: pickAlpha)", bounded by LIMITS (max_buttons,
-- max_button_field, max_button_text, max_buttons_text). Returns nil when there are none.
function M.buttons(list)
    if type(list) ~= "table" or #list == 0 then return nil end
    local L = M.LIMITS
    local out = {}
    for i = 1, math.min(#list, L.max_buttons) do
        local b = list[i]
        local index = type(b) == "table" and type(b.index) == "number" and b.index or (i - 1)
        local w = "#" .. index .. " " .. M.button_words(b)
        if #w > L.max_button_text then w = cut(w, L.max_button_text - 3) .. "..." end
        out[#out + 1] = w
    end
    local s = table.concat(out, ", ")
    if #list > L.max_buttons then s = s .. ", and " .. (#list - L.max_buttons) .. " more" end
    if #s > L.max_buttons_text then s = cut(s, L.max_buttons_text - 3) .. "..." end
    return s
end

--- Location in words for `seat`'s view: "in your hand", "held by Blue",
-- "in Region 5" (zone names), or "on the table". Never coordinates.
function M.location(r, seat)
    if r.hand_owner ~= nil then
        if r.hand_owner == seat then return "in your hand" end
        return "in " .. r.hand_owner .. "'s hand"
    end
    if type(r.held_by_color) == "string" then
        if r.held_by_color == seat then return "held by you" end
        return "held by " .. r.held_by_color
    end
    if type(r.zones) == "table" and #r.zones > 0 then
        local names = {}
        for i = 1, math.min(#r.zones, 3) do names[#names + 1] = clip(r.zones[i], 40) end
        table.sort(names)
        return "in " .. table.concat(names, " / ")
    end
    return "on the table"
end

-- "9 card, 3 token" from a { noun -> n } count table, sorted by noun.
local function counts_text(counts)
    local nouns = {}
    for noun in pairs(counts) do nouns[#nouns + 1] = noun end
    table.sort(nouns)
    local parts = {}
    for _, noun in ipairs(nouns) do parts[#parts + 1] = counts[noun] .. " " .. noun end
    return table.concat(parts, ", ")
end
M.counts_text = counts_text

--- Bounded listing. groups: list of { location = string, items = list of
-- { handle = string, text = string, noun = string } } in display order.
-- Returns (areas, truncated) where areas is a list of
--   { location, objects = { "handle: text", ... }, more = "and N more: ..." }
-- or, once the total budget is spent, { location, summary = "N objects: ..." }.
-- Past max_areas the remaining areas are folded into one final
-- { location = "elsewhere", summary = ... } entry. truncated is true when
-- anything was summarised instead of listed.
function M.areas(groups)
    local L = M.LIMITS
    local out, total, truncated = {}, 0, false
    local rest_counts, rest_n, rest_areas = {}, 0, 0
    for gi, g in ipairs(groups or {}) do
        local items = g.items or {}
        if gi > L.max_areas then
            truncated = true
            rest_areas = rest_areas + 1
            for _, it in ipairs(items) do
                rest_counts[it.noun] = (rest_counts[it.noun] or 0) + 1
                rest_n = rest_n + 1
            end
        else
            local area = { location = g.location }
            local listed, counts, more = {}, {}, 0
            for _, it in ipairs(items) do
                local line = it.handle .. ": " .. it.text
                if #listed < L.max_per_area and total + #line <= L.max_total then
                    listed[#listed + 1] = line
                    total = total + #line
                else
                    counts[it.noun] = (counts[it.noun] or 0) + 1
                    more = more + 1
                end
            end
            if #listed == 0 and more > 0 then
                area.summary = plural(more, "object") .. ": " .. counts_text(counts)
                truncated = true
            else
                area.objects = listed
                if more > 0 then
                    area.more = "and " .. more .. " more: " .. counts_text(counts)
                    truncated = true
                end
            end
            out[#out + 1] = area
        end
    end
    if rest_areas > 0 then
        out[#out + 1] = { location = "elsewhere (" .. plural(rest_areas, "more area") .. ")",
            summary = plural(rest_n, "object") .. (rest_n > 0 and (": " .. counts_text(rest_counts)) or "") }
    end
    return out, truncated
end

return M
