-- Unit tests (mocked JSON: tests/stubs/tts.lua) for sdk/host/save.lua (issue #66):
-- the script_state rules shared by the Global script and the controller object.

local tts = require("tts")
local save_mod = require("sdk.host.save")
local persist = require("sdk.state.persist")

describe("sdk/host/save", function()
    local printed, saver

    before_each(function()
        tts.install()
        printed = {}
        saver = save_mod.new({ print = function(text) printed[#printed + 1] = text end })
    end)

    after_each(function() tts.uninstall() end)

    it("round-trips sections and starts empty on a fresh or foreign state", function()
        assert.same({}, saver:load("", JSON.decode))
        assert.same({}, saver:load(nil, JSON.decode))
        assert.same({}, saver:load('{"something":"else"}', JSON.decode))
        assert.same({}, printed)
        local text = saver:save({ host_config = { mode = "local" } }, JSON.encode)
        local back = saver:load(text, JSON.decode)
        assert.same({ mode = "local" }, back.host_config)
    end)

    it("never saves a section holding the key, warns once and never prints the key", function()
        local key = "zz-not-a-real-key-123456"
        local is_secret = function(s) return s:find(key, 1, true) ~= nil end
        local text = saver:save({ host_config = { note = key }, connector = { port = 1 } }, JSON.encode, is_secret)
        assert.is_nil(text:find(key, 1, true))
        saver:save({ host_config = { note = key } }, JSON.encode, is_secret) -- same problem: no new warning
        assert.equal(1, #printed)
        assert.same({ port = 1 }, saver:load(text, JSON.decode).connector)
        assert.matches("host_config", printed[1])
        assert.is_nil(printed[1]:find(key, 1, true))
    end)

    it("keeps a newer save untouched", function()
        local newer = JSON.encode({ format = persist.FORMAT, version = persist.VERSION + 1, sections = {} })
        assert.same({}, saver:load(newer, JSON.decode))
        assert.equal(newer, saver:newer())
        assert.equal(newer, saver:save({ host_config = {} }, JSON.encode))
        assert.equal(1, #printed)
    end)

    it("keeps the loaded text when the first save fails, and warns once", function()
        local good = saver:save({ host_config = { a = 1 } }, JSON.encode)
        saver:load(good, JSON.decode)
        local failing = function() error("boom") end
        assert.equal(good, saver:save({ host_config = { a = 2 } }, failing))
        assert.equal(good, saver:save({ host_config = { a = 2 } }, failing))
        assert.equal(1, #printed)
        assert.matches("could not be saved", printed[1])
    end)

    it("reports a corrupt save and reads nothing without a decoder", function()
        assert.same({}, saver:load('{"format":"meeplemesh","version":1,"sections":', JSON.decode))
        assert.matches("could not be read", printed[1])
        assert.same({}, saver:load("anything", nil))
    end)
end)
