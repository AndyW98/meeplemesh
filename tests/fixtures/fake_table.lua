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
--   t.add(spec)            -- add an object; t.remove(guid)
--
-- Every private name embeds a per-instance token, so a leak test can search
-- for an exact string that occurs nowhere else.

local M = { MOCK = true }

local instances = 0

local function zone(name, kind)
    return { type = kind or "Scripting", getName = function() return name end, getGUID = function() return "z" .. name:gsub("%W", "") end }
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
    function o.getRotation() return { x = 0, y = 180, z = spec.face_down and 180 or 0 } end
    function o.getLock() return spec.locked == true end
    function o.getZones()
        local out = {}
        for _, z in ipairs(spec.zones or {}) do out[#out + 1] = zones[z] end
        return out
    end
    function o.getButtons()
        if not spec.buttons then return nil end
        local out = {}
        for i, label in ipairs(spec.buttons) do out[i] = { label = label, index = i - 1 } end
        return out
    end
    if spec.contents then
        function o.getObjects()
            local out = {}
            for i, name in ipairs(spec.contents) do out[i] = { name = name, guid = spec.guid .. "c" .. i, index = i - 1 } end
            return out
        end
    end
    return o
end

function M.new()
    instances = instances + 1
    local token = string.format("K%04dQ", instances)
    local function secret(label) return label .. "-" .. token end

    local zones = {
        ["Region 1"] = zone("Region 1"),
        ["Region 2"] = zone("Region 2"),
        ["Blue Vault"] = zone("Blue Vault", "Hidden"),
        ["Red Reserve"] = zone("Red Reserve"),
        ["Blue Reserve"] = zone("Blue Reserve"),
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
    return t
end

return M
