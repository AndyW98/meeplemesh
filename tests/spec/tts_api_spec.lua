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
end)
