-- Unit tests for sdk/tts_api.lua (MOCK: userdata stubs, not TTS).

local tts_api = require("sdk.tts_api")
local userdata = require("tts").userdata

describe("sdk.tts_api", function()
    it("accepts userdata API values, as TTS provides them", function()
        local web = userdata({ custom = function() end })
        assert.equal("userdata", type(web))
        assert.is_true(tts_api.is_api(web))
        assert.equal("function", type(tts_api.field(web, "custom")))
    end)

    it("accepts plain tables", function()
        assert.is_true(tts_api.is_api({}))
        assert.is_true(tts_api.field({ host = true }, "host"))
    end)

    it("rejects other values and missing fields", function()
        for _, v in ipairs({ "x", 1, true, function() end }) do
            assert.is_false(tts_api.is_api(v))
            assert.is_nil(tts_api.field(v, "host"))
        end
        assert.is_false(tts_api.is_api(nil))
        assert.is_nil(tts_api.field(nil, "host"))
        assert.is_nil(tts_api.field(userdata({}), "host"))
    end)

    it("returns nil when reading a member raises", function()
        local strict = userdata(setmetatable({}, { __index = function() error("no such member") end }))
        assert.is_nil(tts_api.field(strict, "host"))
    end)

    it("calls methods with dot syntax and never raises", function()
        local obj = userdata({ getName = function() return "Deck" end,
            add = function(a, b) return a + b end, boom = function() error("x") end, notfn = 5 })
        assert.equal("Deck", tts_api.call(obj, "getName"))
        assert.equal(5, tts_api.call(obj, "add", 2, 3))
        assert.is_nil(tts_api.call(obj, "boom"))
        assert.is_nil(tts_api.call(obj, "missing"))
        assert.is_nil(tts_api.call(obj, "notfn"))
        assert.is_nil(tts_api.call(nil, "getName"))
        assert.is_nil(tts_api.call("x", "getName"))
    end)
end)
