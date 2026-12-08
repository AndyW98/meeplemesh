-- sdk/sandbox/announce.lua: plain-words announcements of AI moves and the
-- output filter for model text (issue #16, audit SA-11).
--
--   local announce = require("sdk.sandbox.announce")
--   local private = announce.private_strings(records, private_areas)
--   local text, redacted = announce.filter(model_text, private)
--   announce.label(record, handles, private_areas, seat)   -> "Soldier (soldier_3)" / "a face-down card"
--   announce.move(plan, words)                              -> "Red moved Soldier (soldier_3) to Region 2."
--
-- Privacy rules (tested in tests/spec/sandbox/announce_spec.lua):
--   * Announcements are built from templates and PUBLIC facts only: an
--     object's name appears only when the object was visible to everyone
--     before the move (sdk/sandbox/observe.is_public). Cards in any hand,
--     the AI's own included, face-down objects, objects in hidden zones or
--     private areas, and container contents are named by type only ("a card
--     from its hand", "a face-down card"). A draw names the deck and the
--     count, never the cards drawn.
--   * Model text (the `ask` question) is untrusted. filter() checks it
--     against every seat-private string on the table (names, descriptions
--     and tags of non-public objects, container entry names; the asking
--     seat's own hidden cards included, SA-11) and replaces each match with
--     "[hidden]". If a private name still appears once spaces and
--     punctuation are removed ("R-e-d Trap"), the whole text is withheld.
--     Chat formatting tags ([b], [ff0000], [url]) are removed, control
--     characters dropped, key shapes redacted (sdk/security/redact) and the
--     text bounded.
--   * Limits: the filter catches the strings MeepleMesh can read. It cannot
--     catch paraphrases, translations or hints ("the card with the crown"),
--     and private strings shorter than MIN_PRIVATE bytes are not matched
--     (too many false positives). Questions go to the host by default.

local observe = require("sdk.sandbox.observe")
local handles_mod = require("sdk.sandbox.handles")
local redact = require("sdk.security.redact")
local observation = require("sdk.security.observation")

local M = {}

M.MIN_PRIVATE = 3        -- bytes; shorter private strings are not matched
M.MAX_TEXT = 300         -- bytes of filtered model text
M.MAX_LABEL = 60         -- bytes of one object name in an announcement
M.MAX_LISTED = 5         -- objects named per announcement; the rest are counted
M.REDACTED = "[hidden]"
M.WITHHELD = "(withheld: the text mentioned hidden information)"

local cut = observation.cut_utf8

local function clean(s, max)
    if type(s) ~= "string" then return nil end
    s = string.gsub(s, "[%z\1-\31\127]", " ")
    s = string.gsub(s, "%s+", " ")
    s = string.gsub(s, "^ ", "")
    s = string.gsub(s, " $", "")
    if s == "" then return nil end
    if max and #s > max then s = cut(s, max - 3) .. "..." end
    return s
end

local function squash(s)
    return (string.gsub(string.lower(s), "[^%w\128-\255]", ""))
end

--- Every seat-private string on the table: names, descriptions, tags and
-- button words (label, tooltip, click function) of objects that are not
-- public, and every container entry name. Returns a
-- list of unique strings (at least MIN_PRIVATE bytes), longest first.
function M.private_strings(records, private_areas)
    local set, out = {}, {}
    local function add(s)
        s = clean(s)
        if s and #s >= M.MIN_PRIVATE and not set[s] then
            set[s] = true
            out[#out + 1] = s
        end
    end
    for _, r in ipairs(records or {}) do
        if type(r) == "table" then
            if not observe.is_public(r, private_areas) then
                add(r.name)
                add(r.description)
                for _, tag in ipairs(type(r.tags) == "table" and r.tags or {}) do add(tag) end
                for _, b in ipairs(type(r.buttons) == "table" and r.buttons or {}) do
                    if type(b) == "table" then
                        add(b.label)
                        add(b.tooltip)
                        add(b.click_function)
                    end
                end
            end
            if type(r.contents) == "table" and type(r.contents.names) == "table" then
                for _, n in ipairs(r.contents.names) do add(n) end
            end
        end
    end
    table.sort(out, function(a, b)
        if #a ~= #b then return #a > #b end
        return a < b
    end)
    return out
end

-- Replace every case-insensitive plain occurrence of `needle` in `s`.
-- string.lower keeps byte positions, so positions in the lower-cased copy
-- are positions in the original.
local function replace_plain(s, needle)
    local low_needle = string.lower(needle)
    local out, pos, hit = {}, 1, false
    local low = string.lower(s)
    while true do
        local i, j = string.find(low, low_needle, pos, true)
        if not i then break end
        out[#out + 1] = string.sub(s, pos, i - 1)
        out[#out + 1] = M.REDACTED
        pos = j + 1
        hit = true
    end
    if not hit then return s, false end
    out[#out + 1] = string.sub(s, pos)
    return table.concat(out), true
end

--- Filter untrusted model text before it can reach chat (SA-11). private:
-- the list from private_strings(). Returns (text, redacted) where text is
-- nil when nothing usable is left, and redacted is true when anything was
-- replaced or the text was withheld.
function M.filter(text, private, secrets)
    if type(text) ~= "string" then return nil, false end
    -- Chat formatting (BBCode colours, [b], [url]) is never passed through.
    local s = string.gsub(text, "%[[^%]]*%]", "")
    s = clean(s, M.MAX_TEXT * 2)
    if not s then return nil, false end
    local redacted = false
    for _, p in ipairs(private or {}) do
        local hit
        s, hit = replace_plain(s, p)
        redacted = redacted or hit
    end
    local squashed = squash(s)
    for _, p in ipairs(private or {}) do
        local sp = squash(p)
        if #sp >= M.MIN_PRIVATE and string.find(squashed, sp, 1, true) then
            return M.WITHHELD, true
        end
    end
    s = redact.text(s, secrets, M.MAX_TEXT)
    return s, redacted
end

--- Words for one object in an announcement, from public facts only.
-- seat: the acting seat (its own hand is "its hand"). Returns a string.
function M.label(r, handles, private_areas, seat)
    if type(r) ~= "table" then return "an object" end
    local noun = handles_mod.noun(r.type)
    if r.hand_owner ~= nil then
        if r.hand_owner == seat then return "a " .. noun .. " from its hand" end
        return "a " .. noun
    end
    if not observe.is_public(r, private_areas) then
        local h = handles and handles:opaque(r.guid)
        local base = (r.face_down and "a face-down " or "a hidden ") .. noun
        if h and r.face_down then return base .. " (" .. h .. ")" end
        return base
    end
    local h = handles and handles:handle(r.guid)
    local name = clean(r.name, M.MAX_LABEL)
    if name and h then return name .. " (" .. h .. ")" end
    return h or name or ("a " .. noun)
end

--- Words naming a button in an announcement (#89, #90): its label, else
-- its tooltip, else "#<index> (<click function>)"; only "#<index>" when the
-- object is not public (its button words may be private). button: the
-- plan's { index, label, tooltip, click_function }.
function M.button(button, public)
    if type(button) ~= "table" then return "?" end
    local index = "#" .. tostring(button.index)
    if not public then return index end
    local label = clean(button.label, 40) or clean(button.tooltip, 40)
    if label then return label end
    local fn = clean(button.click_function, 30)
    if fn then return index .. " (" .. fn .. ")" end
    return index
end

local function list(labels)
    local n = #labels
    if n == 0 then return "nothing" end
    local shown = {}
    for i = 1, math.min(n, M.MAX_LISTED) do shown[i] = labels[i] end
    local s = table.concat(shown, ", ")
    if n > M.MAX_LISTED then s = s .. " and " .. (n - M.MAX_LISTED) .. " more" end
    return s
end
M.list = list

local function plural(n, word)
    if n == 1 then return "1 " .. word end
    return n .. " " .. word .. "s"
end

--- Destination words: "to Region 2", "onto Main Board (main_board_1)",
-- "next to ...", "into its hand".
function M.destination(target, placement, target_label)
    if target == nil then return "" end
    if target.kind == "hand" then return " into its hand" end
    if target.kind == "area" then return " to " .. (clean(target.name, M.MAX_LABEL) or "an area") end
    if placement == "near" then return " next to " .. target_label end
    return " onto " .. target_label
end

--- The announcement for a performed plan. words = { seat, objects = {labels},
-- target = label|nil, source = label|nil, count = n (taken/drawn),
-- button = label|nil, question = filtered text|nil }.
function M.move(plan, words)
    local seat = words.seat or plan.seat or "An AI seat"
    local verb = plan.verb
    local objs = list(words.objects or {})
    local dest = M.destination(plan.target, plan.placement, words.target or "an object")
    if verb == "move" then
        return seat .. " moved " .. objs .. dest .. "."
    elseif verb == "flip" then
        return seat .. " flipped " .. objs .. "."
    elseif verb == "rotate" then
        return seat .. " rotated " .. objs .. " by " .. tostring(plan.degrees) .. " degrees."
    elseif verb == "draw" then
        return seat .. " drew " .. plural(words.count or plan.count or 1, "card") .. " from "
            .. (words.source or "a deck") .. "."
    elseif verb == "play" then
        return seat .. " played " .. objs .. dest .. (plan.face_down and " face down." or ".")
    elseif verb == "take" then
        local where = dest ~= "" and dest or " into its hand"
        return seat .. " took " .. plural(words.count or plan.count or 1, "item") .. " from "
            .. (words.source or "a container") .. where .. "."
    elseif verb == "put" then
        return seat .. " put " .. objs .. " into " .. (words.target or "a container") .. "."
    elseif verb == "press" then
        return seat .. " pressed the \"" .. (clean(words.button, 40) or "?") .. "\" button on "
            .. (words.target or "an object") .. "."
    elseif verb == "press_handoff" then
        return seat .. " asks someone to press the \"" .. (clean(words.button, 40) or "?") .. "\" button on "
            .. (words.target or "an object") .. " for " .. seat .. "."
    elseif verb == "pass" then
        return seat .. " passes."
    elseif verb == "end_turn" then
        return seat .. " ends its turn."
    elseif verb == "ask" then
        local who = plan.to == "players" and "the table" or "the host"
        return seat .. " asks " .. who .. ": " .. (words.question or M.WITHHELD)
    end
    return seat .. " acted."
end

return M
