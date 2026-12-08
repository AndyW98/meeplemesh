-- sdk/sandbox/reader (issue #14). Mocked: the fake table fixture and TTS
-- userdata stubs; nothing here runs in TTS.
local reader = require("sdk.sandbox.reader")
local fake_table = require("tests.fixtures.fake_table")
local tts = require("tts")

local function by_guid(records)
    local out = {}
    for _, r in ipairs(records) do out[r.guid] = r end
    return out
end

describe("sdk/sandbox/reader", function()
    it("turns every object into a plain record", function()
        local t = fake_table.new()
        local records, info = reader.read(t.api)
        assert.equal(#t.objects, #records)
        assert.same({ read = #t.objects, dropped = 0, skipped = 0 }, info)
        local r = by_guid(records)
        assert.same({ "Unit", "Infantry" }, r.w00001.tags)
        assert.equal("Figurine", r.w00001.type)
        assert.same({ "Region 1" }, r.w00001.zones)
        assert.same({ r = 0.95, g = 0.4, b = 0.1 }, r.w00001.tint)
        assert.same({ x = 1.23, y = 2.5, z = -7.89 }, r.w00001.position)
        assert.is_true(r.c00002.face_down)
        assert.equal(3, r.d00001.contents.count)
        assert.same(t.secrets.deck, r.d00001.contents.names) -- host data: the reader sees everything
        assert.equal("Red", r.h00001.hand_owner)
        assert.equal("Blue", r.h00004.hand_owner)
        assert.same({ "Blue Vault" }, r.v00001.hidden_zones)
        assert.same({}, r.v00001.zones)
        assert.same({ { index = 0, label = "+1" }, { index = 1, label = "-1" } }, r.t00001.buttons)
        assert.equal("Blue", r.x00001.held_by_color)
        assert.is_nil(r.u00001.name)
        assert.is_nil(r.u00002.name) -- whitespace-only names are no names
        assert.is_false(r.b00001.locked)
    end)

    it("tolerates missing and raising getters, and userdata objects", function()
        local raising = setmetatable({ getGUID = function() return "r00001" end }, {
            __index = function(_, k) if k ~= "getGUID" then error("no member " .. k) end end })
        local api = {
            objects = function()
                return {
                    raising,
                    { getGUID = function() return "m00001" end },          -- nothing else
                    tts.userdata({ getGUID = function() return "u99999" end, getName = function() return "UD" end,
                        getTags = function() error("boom") end }),
                    { getGUID = function() return nil end },               -- no GUID: skipped
                    { getGUID = function() return "bad guid!" end },       -- bad GUID: skipped
                    "not an object",
                }
            end,
            hand_colors = function() error("no hands") end,
            hand_objects = function() return {} end,
        }
        local records, info = reader.read(api)
        assert.equal(3, #records)
        assert.equal(3, info.skipped)
        local r = by_guid(records)
        assert.is_nil(r.r00001.name)
        assert.same({}, r.m00001.tags)
        assert.equal("UD", r.u99999.name)
        assert.same({}, r.u99999.tags)
    end)

    it("skips hand zones and names unnamed hidden zones", function()
        local function z(kind, name) return { type = kind, getName = function() return name end } end
        local obj = { getGUID = function() return "q00001" end,
            getZones = function() return { z("Hand", "Red hand"), z("Hidden", ""), z("Scripting", "Yard") } end }
        local r = reader.record(obj)
        assert.same({ "Yard" }, r.zones)
        assert.same({ "hidden zone" }, r.hidden_zones)
    end)

    it("survives a failing api", function()
        assert.same({}, (reader.read({ objects = function() error("x") end, hand_colors = function() return {} end,
            hand_objects = function() return {} end })))
        assert.same({}, (reader.read(nil)))
    end)

    it("bounds the number of records and field sizes", function()
        local t = fake_table.new()
        local saved = reader.LIMITS.max_objects
        reader.LIMITS.max_objects = 5
        local records, info = reader.read(t.api)
        reader.LIMITS.max_objects = saved
        assert.equal(5, #records)
        assert.equal(#t.objects - 5, info.dropped)
        t.add({ guid = "l00001", type = "Card", name = string.rep("n", 1000), tags = {
            "1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11", "12" } })
        local r = by_guid((reader.read(t.api))).l00001
        assert.equal(reader.LIMITS.max_text, #r.name)
        assert.equal(reader.LIMITS.max_tags, #r.tags)
    end)

    it("keeps blank-label buttons with their index, tooltip and click function, bounded (#90)", function()
        local t = fake_table.new()
        t.add({ guid = "f00001", type = "Board", name = "Board", buttons = {
            { tooltip = "Choose Alpha", click_function = "pickAlpha" },
            { label = "  ", click_function = string.rep("f", 500) },
            { label = "Go" },
        } })
        local r = by_guid((reader.read(t.api))).f00001
        assert.same({ index = 0, tooltip = "Choose Alpha", click_function = "pickAlpha" }, r.buttons[1])
        assert.equal(1, r.buttons[2].index)
        assert.is_nil(r.buttons[2].label) -- blank, but the button is kept
        assert.equal(reader.LIMITS.max_text, #r.buttons[2].click_function)
        assert.same({ index = 2, label = "Go" }, r.buttons[3])
        -- function_owner (an object reference) is never copied into the record
        local obj = { getGUID = function() return "o00001" end, getButtons = function()
            return { { label = "A", index = 4, function_owner = {}, click_function = "f" }, { label = "B" } } end }
        local rec = reader.record(obj)
        assert.same({ { index = 4, label = "A", click_function = "f" }, { index = 1, label = "B" } }, rec.buttons)
    end)

    it("builds a live api from TTS globals without raising", function()
        local env = tts.install()
        local api = reader.live_api()
        assert.is_table(api.hand_colors())
        assert.is_table(api.hand_objects("Red"))
        assert.is_table(api.objects())
        tts.uninstall()
        assert.is_table(env)
    end)
end)
