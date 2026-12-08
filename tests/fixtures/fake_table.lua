-- MOCK: a small generic TTS table for sdk/sandbox specs. Not a real game and
-- not real TTS: objects are plain tables whose methods imitate the dot-call
-- style of TTS Object methods (obj.getName(), ...). See sdk/sandbox/reader.lua
-- for which of these API names are UNVERIFIED.
--
--   local fake = require("tests.fixtures.fake_table")
--   local t = fake.new()
--   t.api                  -- injected reader api: objects, hand_colors, hand_objects
--   t.secrets.red_hand     -- strings that must reach only Red (list)
--   t.secrets.blue_hand / face_down / deck / bag / hidden_zone / blue_area
--   t.private_areas        -- caller-supplied private areas for observe
--   t.flip(guid) / t.to_hand(guid, color) / t.to_table(guid) / t.change_guid(old, new)
--   t.add(spec)            -- add an object; t.remove(guid). spec.buttons: label strings or
--                             { label, tooltip, click_function } tables (blank labels, #90)
--   t.exec                 -- injected execution api for sdk/sandbox/execute (#16), see below
--   t.fail_on(op, guid)    -- fault injection: that exec op raises for that GUID (guid nil = any)
--   t.presses              -- list of { guid, index, seat } button presses
--
-- Physical execution (#16): t.exec mirrors the contract in
-- sdk/sandbox/execute.lua (zones, set_transform, to_hand, take, put,
-- take_guid, press). Zones are boxes on the x/z plane; an object moved by
-- t.exec gets its zone list from its new position. Containers keep entry
-- records, so a card put into a deck can be taken out again by GUID.
--
-- Every private name embeds a per-instance token, so a leak test can search
-- for an exact string that occurs nowhere else.

local M = { MOCK = true }

local instances = 0

local function zone(name, kind, position)
    return { type = kind or "Scripting", getName = function() return name end,
        getGUID = function() return "z" .. name:gsub("%W", "") end, _position = position }
end

local function make(spec, zones)
    local o = { type = spec.type, is_face_down = spec.face_down, held_by_color = spec.held }
    o._spec = spec
    function o.getGUID() return spec.guid end
    function o.getName() return spec.name or "" end
    function o.getDescription() return spec.description or "" end
    function o.getTags() return spec.tags or {} end
    function o.getQuantity() return spec.quantity or -1 end
    function o.getColorTint() return spec.tint or { r = 1, g = 1, b = 1 } end
    function o.getPosition() return spec.position or { x = 1.234, y = 2.5, z = -7.891 } end
    function o.getRotation()
        if spec.rotation then return spec.rotation end
        return { x = 0, y = 180, z = spec.face_down and 180 or 0 }
    end
    function o.getLock() return spec.locked == true end
    function o.getZones()
        local out = {}
        for _, z in ipairs(spec.zones or {}) do out[#out + 1] = zones[z] end
        return out
    end
    function o.getButtons()
        if not spec.buttons then return nil end
        local out = {}
        -- An entry is a label string or { label, tooltip, click_function } (#90).
        for i, b in ipairs(spec.buttons) do
            if type(b) == "table" then
                out[i] = { label = b.label or "", tooltip = b.tooltip, click_function = b.click_function,
                    index = i - 1 }
            else
                out[i] = { label = b, index = i - 1 }
            end
        end
        return out
    end
    if spec.contents then
        -- Entries: { name, guid, spec (an object put in earlier, or nil) }.
        spec._entries = spec._entries or {}
        if #spec._entries == 0 then
            for i, name in ipairs(spec.contents) do
                spec._entries[i] = { name = name, guid = spec.guid .. "c" .. i }
            end
        end
        function o.getObjects()
            local out = {}
            for i, e in ipairs(spec._entries) do out[i] = { name = e.name, guid = e.guid, index = i - 1 } end
            return out
        end
        function o.getQuantity() return #spec._entries end
    end
    return o
end

function M.new()
    instances = instances + 1
    local token = string.format("K%04dQ", instances)
    local function secret(label) return label .. "-" .. token end

    local zones = {
        ["Region 1"] = zone("Region 1", nil, { x = 0, y = 1, z = 0 }),
        ["Region 2"] = zone("Region 2", nil, { x = 10, y = 1, z = 0 }),
        ["Blue Vault"] = zone("Blue Vault", "Hidden", { x = -20, y = 1, z = 0 }),
        ["Red Reserve"] = zone("Red Reserve", nil, { x = 20, y = 1, z = 10 }),
        ["Blue Reserve"] = zone("Blue Reserve", nil, { x = 20, y = 1, z = -10 }),
    }

    local secrets = {
        red_hand = { secret("Red Hand Trap"), secret("Red Hand Favor") },
        blue_hand = { secret("Blue Hand Crown"), secret("Blue Hand Tunnel"), secret("Blue Hand Tax") },
        face_down = { secret("Facedown Quest") },
        deck = { secret("Deck Card One"), secret("Deck Card Two"), secret("Deck Card Three") },
        bag = { secret("Bag Unit") },
        hidden_zone = { secret("Vault Relic") },
        blue_area = { secret("Blue Reserve Coin") },
        red_area = { secret("Red Reserve Gem") },
    }

    local specs = {
        { guid = "b00001", type = "Board", name = "Main Board", description = "The main map" },
        { guid = "w00001", type = "Figurine", name = "Soldier", tags = { "Unit", "Infantry" },
            tint = { r = 0.95, g = 0.4, b = 0.1 }, zones = { "Region 1" } },
        { guid = "w00002", type = "Figurine", name = "Soldier", tags = { "Unit", "Infantry" },
            tint = { r = 0.95, g = 0.4, b = 0.1 }, zones = { "Region 1" } },
        { guid = "w00003", type = "Figurine", name = "Scout", tint = { r = 0.12, g = 0.53, b = 1 },
            zones = { "Region 2" } },
        { guid = "u00001", type = "Generic" },                       -- no name at all
        { guid = "u00002", type = "Tile", name = "   " },            -- whitespace only
        { guid = "c00001", type = "Card", name = "Public Card Spy", zones = { "Region 2" } },
        { guid = "c00002", type = "Card", name = secrets.face_down[1], description = secrets.face_down[1] .. " text",
            tags = { secrets.face_down[1] }, face_down = true },
        { guid = "d00001", type = "Deck", name = "Shared Deck", face_down = true, quantity = 3,
            contents = secrets.deck },
        { guid = "g00001", type = "Bag", name = "Unit Bag", quantity = 1, contents = secrets.bag },
        { guid = "h00001", type = "Card", name = secrets.red_hand[1], face_down = true },
        { guid = "h00002", type = "Card", name = secrets.red_hand[2] },
        { guid = "h00003", type = "Card", name = secrets.blue_hand[1] },
        { guid = "h00004", type = "Card", name = secrets.blue_hand[2] },
        { guid = "h00005", type = "Card", name = secrets.blue_hand[3] },
        { guid = "v00001", type = "Generic", name = secrets.hidden_zone[1], zones = { "Blue Vault" } },
        { guid = "s00001", type = "Card", name = secrets.blue_area[1], face_down = true, zones = { "Blue Reserve" } },
        { guid = "s00002", type = "Card", name = secrets.red_area[1], face_down = true, zones = { "Red Reserve" } },
        { guid = "t00001", type = "Generic", name = "Score Track", buttons = { "+1", "-1" } },
        { guid = "x00001", type = "Dice", name = "Battle Die", held = "Blue" },
    }
    local hands = { Red = { "h00001", "h00002" }, Blue = { "h00003", "h00004", "h00005" } }

    local objects, by_guid = {}, {}
    local function add(spec)
        local o = make(spec, zones)
        objects[#objects + 1] = o
        by_guid[spec.guid] = o
        return o
    end
    for _, spec in ipairs(specs) do add(spec) end

    local t = { token = token, secrets = secrets, objects = objects, zones = zones, hands = hands }
    t.private_areas = {
        { zone = "Red Reserve", owner = "Red" },
        { zone = "Blue Reserve", owner = "Blue" },
    }
    t.api = {
        objects = function() return objects end,
        hand_colors = function() return { "Red", "Blue", "Green" } end,
        hand_objects = function(color)
            local out = {}
            for _, g in ipairs(hands[color] or {}) do out[#out + 1] = by_guid[g] end
            return out
        end,
    }

    --- Every private string (all secrets lists flattened).
    function t.all_secrets()
        local out = {}
        for _, list in pairs(secrets) do
            for _, s in ipairs(list) do out[#out + 1] = s end
        end
        return out
    end

    t.add = add
    function t.get(guid) return by_guid[guid] end
    function t.remove(guid)
        for i, o in ipairs(objects) do
            if o._spec.guid == guid then table.remove(objects, i) break end
        end
        by_guid[guid] = nil
    end
    function t.flip(guid)
        local o = by_guid[guid]
        o._spec.face_down = not o._spec.face_down
        o.is_face_down = o._spec.face_down
    end
    local function from_hands(guid)
        for _, list in pairs(hands) do
            for i, g in ipairs(list) do
                if g == guid then table.remove(list, i) return end
            end
        end
    end
    function t.to_hand(guid, color)
        from_hands(guid)
        hands[color] = hands[color] or {}
        table.insert(hands[color], guid)
    end
    function t.to_table(guid, zone_names)
        from_hands(guid)
        by_guid[guid]._spec.zones = zone_names
    end
    --- State change (audit OBJ-7): the object reappears under a new GUID.
    function t.change_guid(old, new)
        local o = by_guid[old]
        o._spec.guid = new
        by_guid[old] = nil
        by_guid[new] = o
        for _, list in pairs(hands) do
            for i, g in ipairs(list) do if g == old then list[i] = new end end
        end
    end

    -- Execution api (#16) -------------------------------------------------
    -- MOCK: imitates the physical results of sdk/sandbox/execute.live_exec;
    -- nothing here is real TTS behaviour.
    local fails = {}
    t.presses = {}
    function t.fail_on(op, guid) fails[#fails + 1] = { op = op, guid = guid } end
    function t.clear_faults() fails = {} end
    local function check_fault(op, guid)
        for _, f in ipairs(fails) do
            if f.op == op and (f.guid == nil or f.guid == guid) then error("MOCK fault: " .. op, 0) end
        end
    end
    local HALF = 2 -- zone half-size on x and z
    local function zones_at(p)
        local out = {}
        for name, z in pairs(zones) do
            local c = z._position
            if math.abs(p.x - c.x) <= HALF and math.abs(p.z - c.z) <= HALF then out[#out + 1] = name end
        end
        table.sort(out)
        return out
    end
    t.zones_at = zones_at
    local function place(spec, pos, rot)
        spec.position = { x = pos.x, y = pos.y, z = pos.z }
        if rot then
            spec.rotation = { x = rot.x, y = rot.y, z = rot.z }
            local zr = rot.z % 360
            spec.face_down = zr > 90 and zr < 270
            by_guid[spec.guid].is_face_down = spec.face_down
        end
        spec.zones = zones_at(pos)
    end
    local function new_guid(base)
        local n, g = 0
        repeat
            n = n + 1
            g = base .. "t" .. n
        until not by_guid[g]
        return g
    end
    t.exec = {
        zones = function()
            local out = {}
            for name, z in pairs(zones) do
                out[#out + 1] = { name = name, hidden = z.type == "Hidden", position = z._position }
            end
            table.sort(out, function(a, b) return a.name < b.name end)
            return out
        end,
        set_transform = function(guid, pos, rot)
            check_fault("set_transform", guid)
            local o = by_guid[guid]
            if not o then return nil, "no object" end
            from_hands(guid)
            place(o._spec, pos, rot)
            return true
        end,
        to_hand = function(guid, color)
            check_fault("to_hand", guid)
            if not by_guid[guid] then return nil, "no object" end
            t.to_hand(guid, color)
            by_guid[guid]._spec.zones = nil
            return true
        end,
        take = function(container_guid, dest)
            check_fault("take", container_guid)
            local c = by_guid[container_guid]
            local entries = c and c._spec._entries
            if not entries or #entries == 0 then return nil, "empty" end
            local e = table.remove(entries, 1)
            local spec = e.spec or { guid = new_guid(container_guid), type = c._spec.type == "Deck" and "Card"
                or "Generic", name = e.name }
            spec.guid = spec.guid or new_guid(container_guid)
            if by_guid[spec.guid] then spec.guid = new_guid(container_guid) end
            add(spec)
            if dest.hand then
                t.to_hand(spec.guid, dest.hand)
            else
                place(spec, dest.position, dest.rotation)
            end
            return spec.guid
        end,
        put = function(container_guid, guid)
            check_fault("put", guid)
            local c = by_guid[container_guid]
            local o = by_guid[guid]
            if not (c and c._spec._entries and o) then return nil, "no container" end
            from_hands(guid)
            t.remove(guid)
            local entries = c._spec._entries
            entries[#entries + 1] = { name = o._spec.name or "", guid = guid, spec = o._spec }
            return true
        end,
        take_guid = function(container_guid, guid, dest)
            check_fault("take_guid", guid)
            local c = by_guid[container_guid]
            local entries = c and c._spec._entries
            if not entries then return nil, "no container" end
            for i, e in ipairs(entries) do
                if e.guid == guid then
                    table.remove(entries, i)
                    local spec = e.spec or { guid = guid, type = "Card", name = e.name }
                    spec.guid = guid
                    add(spec)
                    if dest.hand then t.to_hand(guid, dest.hand) else place(spec, dest.position, dest.rotation) end
                    return guid
                end
            end
            return nil, "not in container"
        end,
        press = function(guid, index, seat)
            check_fault("press", guid)
            t.presses[#t.presses + 1] = { guid = guid, index = index, seat = seat }
            return true
        end,
    }
    return t
end

return M
