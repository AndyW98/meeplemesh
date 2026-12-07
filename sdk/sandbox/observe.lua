-- sdk/sandbox/observe.lua: one seat's view of an existing table (issue #15).
--
--   local observe = require("sdk.sandbox.observe")
--   local view = observe.build(records, handles, {
--       seat = "Red",                 -- required: the seat (player colour)
--       active_seat = "Blue",         -- optional: whose turn it is (host-set); else "unknown"
--       private_areas = { { zone = "Red Reserve", owner = "Red", show_count = true } }, -- optional (#61)
--       labels = { [guid] = "extra label" },  -- optional caller labels (#61), or a function(guid)
--   })
--
-- Game-agnostic visibility rules (deliberate filtering: a TTS script can read
-- every hand and hidden zone, audit UI-10):
--   * public objects: listed with full metadata (sdk/sandbox/describe);
--   * the seat's own hand: listed in full, even cards flagged face down;
--   * another seat's hand: a COUNT only, per colour;
--   * objects in a hidden zone: left out entirely (no names, no count),
--     unless a private area marks that zone as owned by this seat;
--   * caller-supplied private areas: in full for the owner; others get a
--     count (show_count, default true) or nothing;
--   * face-down objects outside the own hand: "face-down card" with a
--     name-free handle; no name, description, tags, tint or label (a
--     face-down deck or bag keeps its own name; its contents stay a count);
--   * deck and bag contents: a count only, never the entries' names.
-- The result is plain data for sdk/security/observation.capture (which deep
-- copies and seals it); it is the observe(seat) of the generic adapter
-- (sdk/sandbox/adapter.lua). Nothing private to another seat is copied into
-- it, so the prompt, the agent log and the save cannot carry it either.
--
-- View shape:
--   { seat, active_seat, your_hand = { "handle: text", ... },
--     other_hands = { { seat = "Blue", count = 3 }, ... },
--     areas = { { location, objects = {...}, more = "..." } | { location, summary } },
--     private_areas = { { area = "Blue Reserve", count = 2 } },
--     notes = { "...", ... } }

local describe = require("sdk.sandbox.describe")
local handles_mod = require("sdk.sandbox.handles")

local M = {}

-- Containers whose face-down state hides only their contents (a face-down
-- deck's own name is the deck's, not a card's); their contents are always a
-- count only. A face-down card or tile hides its identity entirely.
local CONTAINERS = { Deck = true, Bag = true, Infinite = true }

local function hides_identity(r)
    return r.face_down == true and not CONTAINERS[r.type or ""]
end

-- The private area (from the caller's list) a record is in, or nil.
local function private_area_of(r, areas)
    if not areas or type(r.zones) ~= "table" then return nil end
    for _, a in ipairs(areas) do
        for _, z in ipairs(r.zones) do
            if z == a.zone then return a end
        end
        for _, z in ipairs(r.hidden_zones or {}) do
            if z == a.zone then return a end
        end
    end
    return nil
end

--- Classify a record for `seat`: "full" (all metadata), "opaque" (type and
-- counts only), "other_hand" (count only), "private_area" (count or
-- nothing) or "hidden" (left out). Second result: the private area entry.
function M.visibility(r, seat, private_areas)
    if r.hand_owner ~= nil then
        if r.hand_owner == seat then return "full" end
        return "other_hand"
    end
    local area = private_area_of(r, private_areas)
    if area then
        if area.owner ~= seat then return "private_area", area end
        return "full", area -- the owner sees its own private area, face-down objects included
    end
    if type(r.hidden_zones) == "table" and #r.hidden_zones > 0 then return "hidden" end
    if hides_identity(r) then return "opaque" end
    return "full"
end

--- True when a record is visible to everyone (no hand, no hidden zone, no
-- private area, not face down). Used to decide whether a handle may carry
-- the object's name (sdk/sandbox/handles).
function M.is_public(r, private_areas)
    if r.hand_owner ~= nil or hides_identity(r) then return false end
    if type(r.hidden_zones) == "table" and #r.hidden_zones > 0 then return false end
    if private_area_of(r, private_areas) then return false end
    return true
end

-- Only the fields describe() may render, for an opaque view.
local function opaque_record(r)
    local o = { opaque = true, type = r.type, face_down = r.face_down, quantity = r.quantity }
    if type(r.contents) == "table" and type(r.contents.count) == "number" then
        o.contents = { count = r.contents.count }
    end
    return o
end

-- A full view never carries container entry names (deck and bag contents
-- are a count only).
local function full_record(r)
    local f = {}
    for k, v in pairs(r) do f[k] = v end
    if type(r.contents) == "table" then f.contents = { count = r.contents.count } end
    return f
end

local function label_for(labels, guid)
    if type(labels) == "function" then
        local ok, l = pcall(labels, guid)
        return ok and type(l) == "string" and l or nil
    elseif type(labels) == "table" then
        local l = labels[guid]
        return type(l) == "string" and l or nil
    end
    return nil
end

--- Build `options.seat`'s view (see the header). records: from
-- sdk/sandbox/reader.read; handles: a sdk/sandbox/handles table (new GUIDs
-- are bound here, name-based only for public objects).
-- Returns (view) or (nil, reason).
function M.build(records, handles, options)
    options = options or {}
    local seat = options.seat
    if type(seat) ~= "string" or seat == "" then return nil, "seat required" end
    if type(handles) ~= "table" or type(handles.sync) ~= "function" then return nil, "handles required" end
    local private_areas = options.private_areas
    if private_areas ~= nil and type(private_areas) ~= "table" then return nil, "private_areas must be a list" end
    records = records or {}

    handles:sync(records, function(r) return M.is_public(r, private_areas) end)

    local hand, other_hands, area_counts = {}, {}, {}
    local groups, group_of = {}, {}
    local unnamed, seen = 0, 0
    for _, r in ipairs(records) do
        local vis, area = M.visibility(r, seat, private_areas)
        if vis == "other_hand" then
            other_hands[r.hand_owner] = (other_hands[r.hand_owner] or 0)
                + ((type(r.quantity) == "number" and r.quantity > 1) and r.quantity or 1)
        elseif vis == "private_area" then
            if area.show_count ~= false then
                area_counts[area.zone] = (area_counts[area.zone] or 0) + 1
            end
        elseif vis == "full" or vis == "opaque" then
            seen = seen + 1
            local view_r, handle
            if vis == "full" then
                view_r = full_record(r)
                handle = handles:handle(r.guid)
                if handles_mod.slug(r.name) == nil then unnamed = unnamed + 1 end
            else
                view_r = opaque_record(r)
                handle = handles:opaque(r.guid)
            end
            if handle then
                local text = describe.object(view_r, {
                    label = vis == "full" and label_for(options.labels, r.guid) or nil,
                })
                local item = { handle = handle, text = text, noun = handles_mod.noun(r.type) }
                if r.hand_owner == seat then
                    hand[#hand + 1] = item
                else
                    local loc = describe.location(view_r, seat)
                    local g = group_of[loc]
                    if not g then
                        g = { location = loc, items = {} }
                        group_of[loc] = g
                        groups[#groups + 1] = g
                    end
                    g.items[#g.items + 1] = item
                end
            end
        end
        -- "hidden": left out entirely, not even counted.
    end

    table.sort(groups, function(a, b)
        if a.location == "on the table" then return false end
        if b.location == "on the table" then return true end
        return a.location < b.location
    end)
    local hand_areas = describe.areas({ { location = "your hand", items = hand } })
    local areas, truncated = describe.areas(groups)

    local view = {
        seat = seat,
        active_seat = (type(options.active_seat) == "string" and options.active_seat ~= "")
            and options.active_seat or "unknown",
        your_hand = hand_areas[1].objects or {},
        other_hands = {},
        areas = areas,
        private_areas = {},
        notes = {},
    }
    if hand_areas[1].more or hand_areas[1].summary then
        view.your_hand_more = hand_areas[1].more or hand_areas[1].summary
    end
    local colors = {}
    for c in pairs(other_hands) do colors[#colors + 1] = c end
    table.sort(colors)
    for _, c in ipairs(colors) do view.other_hands[#view.other_hands + 1] = { seat = c, count = other_hands[c] } end
    local zones = {}
    for z in pairs(area_counts) do zones[#zones + 1] = z end
    table.sort(zones)
    for _, z in ipairs(zones) do view.private_areas[#view.private_areas + 1] = { area = z, count = area_counts[z] } end

    if unnamed > 0 then
        view.notes[#view.notes + 1] = unnamed .. " of " .. seen .. " objects you can see have no usable name "
            .. "(handles start with unknown_); ask the host if you need to know what they are."
    end
    if truncated then
        view.notes[#view.notes + 1] = "Large areas are summarised as counts per type."
    end
    if view.active_seat == "unknown" then
        view.notes[#view.notes + 1] = "Whose turn it is is unknown; the host sets the active seat."
    end
    return view
end

return M
