-- sdk/sandbox/reader.lua: read live table objects into plain records (issue #14).
--
--   local reader = require("sdk.sandbox.reader")
--   local records, info = reader.read(api)     -- api: injected, see below
--   local api = reader.live_api()              -- the real TTS globals
--
-- Game-agnostic: nothing here knows any game. Every getter is wrapped in a
-- pcall (sdk/tts_api.call), so a missing or failing getter on one object
-- leaves that field nil instead of breaking the read. Records are HOST data:
-- they hold every name, including private ones (hand cards, face-down cards,
-- deck contents). They must never reach a prompt, log or save directly; only
-- sdk/sandbox/observe.lua filters them into a seat's view.
--
-- Injected api (tests pass a fake table, tests/fixtures/fake_table.lua):
--   api.objects()            -> list of table objects (all of them)
--   api.hand_colors()        -> list of player colours that may have a hand
--   api.hand_objects(color)  -> list of objects in that colour's hand
-- Objects are TTS Object values (userdata in TTS, tables in tests) read with
-- the documented dot-call style: obj.getGUID(), obj.getName(), ...
--
-- Record (plain data; every field optional except guid):
--   { guid, type, name, description, tags = {..}, face_down, quantity,
--     contents = { count, names = {..} } (containers only), tint = { r, g, b },
--     position = { x, y, z }, rotation = { x, y, z }, held_by_color,
--     zones = { names }, hidden_zones = { names }, hand_owner,
--     buttons = { { index, label, tooltip, click_function } }, locked }
-- position/rotation are for later physical actions (#16), never for prompts.
-- Buttons (#90): every button is kept, blank labels included (label nil),
-- with its 0-based index, tooltip and click-function name (each at most
-- max_text bytes), so buttons without a label can still be told apart.
-- function_owner is never copied: records stay plain data.
--
-- TTS API names used here that are NOT in docs/developer/tts-api-audit.md
-- are marked UNVERIFIED and need the owner's desktop probe:
--   getObjects() as the global "all objects" call (getAllObjects is the older
--   name), Object.type, Object.getName, getDescription, getTags,
--   is_face_down, getQuantity, getColorTint, getRotation, held_by_color,
--   getZones, getButtons, getLock, Player[colour].getHandObjects return
--   shape, the zone type string containing "Hidden" for hidden zones, and the
--   list of hand colours. Documented in the audit: getGUID / guid (OBJ-1,
--   OBJ-2), container getObjects() entries with name (OBJ-8), getPosition
--   (OBJ-12), Player.getHandObjects (UI-10).

local tts_api = require("sdk.tts_api")

local M = {}

M.LIMITS = {
    max_objects = 2000,   -- records per read; the rest are counted in info.dropped
    max_text = 200,       -- bytes of one name / description / label / zone name
    max_tags = 10,
    max_contents = 100,   -- container entry names kept per container
    max_zones = 8,
    max_buttons = 10,
}

-- Standard TTS player colours (UNVERIFIED as the complete hand list).
M.COLORS = { "White", "Brown", "Red", "Orange", "Yellow", "Green", "Teal", "Blue", "Purple", "Pink" }

local function text(value)
    if type(value) ~= "string" then return nil end
    value = string.gsub(value, "[%z\1-\31\127]", " ")
    if #value > M.LIMITS.max_text then value = string.sub(value, 1, M.LIMITS.max_text) end
    if string.find(value, "%S") == nil then return nil end
    return value
end

local function round(n)
    if type(n) ~= "number" or n ~= n or n == math.huge or n == -math.huge then return nil end
    return math.floor(n * 100 + 0.5) / 100
end

-- Vector or Color (table/userdata with x,y,z or r,g,b, or a 1..3 list).
local function triple(v, keys)
    if not tts_api.is_api(v) then return nil end
    local out = {}
    for i, k in ipairs(keys) do
        local n = round(tts_api.field(v, k))
        if n == nil then n = round(tts_api.field(v, i)) end
        if n == nil then return nil end
        out[k] = n
    end
    return out
end

local function list_of(value, max, each)
    local out = {}
    if not tts_api.is_api(value) then return out end
    local ok = pcall(function()
        for _, item in ipairs(value) do
            if #out >= max then break end
            local v = each(item)
            if v ~= nil then out[#out + 1] = v end
        end
    end)
    if not ok then return out end
    return out
end

local function call(obj, method, ...) return tts_api.call(obj, method, ...) end

local function guid_of(obj)
    local g = call(obj, "getGUID")
    if type(g) ~= "string" then g = tts_api.field(obj, "guid") end
    if type(g) ~= "string" or not string.find(g, "^%w+$") or #g > 32 then return nil end
    return g
end

-- Object.type (UNVERIFIED; older mods expose `tag`).
local function type_of(obj)
    local t = tts_api.field(obj, "type")
    if type(t) ~= "string" then t = tts_api.field(obj, "tag") end
    return text(t)
end

local CONTAINERS = { Deck = true, Bag = true, Infinite = true }

local function contents_of(obj, kind)
    if not CONTAINERS[kind] then return nil end
    local entries = call(obj, "getObjects")
    if not tts_api.is_api(entries) then return nil end
    local count = 0
    pcall(function() count = #entries end)
    local names = list_of(entries, M.LIMITS.max_contents, function(e)
        return text(tts_api.field(e, "name")) or text(tts_api.field(e, "nickname")) or ""
    end)
    local quantity = call(obj, "getQuantity")
    if type(quantity) == "number" and quantity > count then count = quantity end
    return { count = count, names = names }
end

local function zones_of(obj)
    local zones, hidden = {}, {}
    local list = call(obj, "getZones")
    if not tts_api.is_api(list) then return zones, hidden end
    pcall(function()
        for _, z in ipairs(list) do
            if #zones >= M.LIMITS.max_zones then break end
            local ztype = type_of(z) or ""
            local name = text(call(z, "getName"))
            local lower = string.lower(ztype)
            -- Hand zones are skipped: ownership comes from hand_objects().
            if string.find(lower, "hidden", 1, true) then
                hidden[#hidden + 1] = name or "hidden zone"
            elseif name and not string.find(lower, "hand", 1, true) then
                zones[#zones + 1] = name
            end
        end
    end)
    return zones, hidden
end

-- Every button (blank labels too), in getButtons order. index: the entry's
-- own `index` when it is a whole number, else its 0-based position.
local function buttons_of(obj)
    local pos = -1
    return list_of(call(obj, "getButtons"), M.LIMITS.max_buttons, function(b)
        pos = pos + 1
        local index = tts_api.field(b, "index")
        if type(index) ~= "number" or index % 1 ~= 0 or index < 0 then index = pos end
        return {
            index = index,
            label = text(tts_api.field(b, "label")),
            tooltip = text(tts_api.field(b, "tooltip")),
            click_function = text(tts_api.field(b, "click_function")),
        }
    end)
end

--- Read one object into a record (plain data), or nil if it has no GUID.
-- hand_owner: the colour whose hand holds it (from hand_objects), or nil.
function M.record(obj, hand_owner)
    local guid = guid_of(obj)
    if not guid then return nil end
    local kind = type_of(obj)
    local r = { guid = guid, type = kind, hand_owner = hand_owner }
    r.name = text(call(obj, "getName"))
    r.description = text(call(obj, "getDescription"))
    r.tags = list_of(call(obj, "getTags"), M.LIMITS.max_tags, text)
    local fd = tts_api.field(obj, "is_face_down")
    if type(fd) == "boolean" then r.face_down = fd end
    local q = call(obj, "getQuantity")
    if type(q) == "number" and q >= 0 then r.quantity = q end
    r.contents = contents_of(obj, kind)
    r.tint = triple(call(obj, "getColorTint"), { "r", "g", "b" })
    r.position = triple(call(obj, "getPosition"), { "x", "y", "z" })
    r.rotation = triple(call(obj, "getRotation"), { "x", "y", "z" })
    local held = tts_api.field(obj, "held_by_color")
    if type(held) == "string" and held ~= "" then r.held_by_color = text(held) end
    r.zones, r.hidden_zones = zones_of(obj)
    r.buttons = buttons_of(obj)
    local locked = call(obj, "getLock")
    if type(locked) == "boolean" then r.locked = locked end
    return r
end

--- Read every object through `api`. Returns (records, info) where info =
-- { read = n, dropped = n (over max_objects), skipped = n (no GUID) }.
-- Never raises on a bad object or a failing api call.
function M.read(api)
    local records, info = {}, { read = 0, dropped = 0, skipped = 0 }
    if type(api) ~= "table" then return records, info end
    local owners = {}
    local ok_c, colors = pcall(api.hand_colors)
    if ok_c and type(colors) == "table" then
        for _, color in ipairs(colors) do
            local ok_h, objs = pcall(api.hand_objects, color)
            if ok_h and tts_api.is_api(objs) and type(color) == "string" then
                pcall(function()
                    for _, o in ipairs(objs) do
                        local g = guid_of(o)
                        if g then owners[g] = color end
                    end
                end)
            end
        end
    end
    local ok_o, objects = pcall(api.objects)
    if not ok_o or not tts_api.is_api(objects) then return records, info end
    pcall(function()
        for _, obj in ipairs(objects) do
            if #records >= M.LIMITS.max_objects then
                info.dropped = info.dropped + 1
            else
                local g = guid_of(obj)
                local r = g and M.record(obj, owners[g])
                if r then records[#records + 1] = r else info.skipped = info.skipped + 1 end
            end
        end
    end)
    info.read = #records
    return records, info
end

--- The real TTS api for M.read (call only inside TTS). UNVERIFIED as a whole
-- until the owner's desktop probe: see the header.
function M.live_api()
    return {
        objects = function()
            local get = rawget(_G, "getObjects") or rawget(_G, "getAllObjects")
            return get and get() or {}
        end,
        hand_colors = function() return M.COLORS end,
        hand_objects = function(color)
            local player = tts_api.field(rawget(_G, "Player"), color)
            return tts_api.call(player, "getHandObjects") or {}
        end,
    }
end

return M
