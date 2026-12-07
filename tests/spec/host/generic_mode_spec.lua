-- Unit tests (mocked: tests/stubs, a fake table tests/fixtures/fake_table.lua
-- and the scripted provider transport sdk/providers/mock_transport.lua) for
-- sdk/host/generic_mode.lua running in sdk/host/runtime.lua (issue #66).

local tts = require("tts")
local tts_ui = require("tts_ui")
local fake_table = require("tests.fixtures.fake_table")
local helpers = require("tests.spec.providers.helpers")

describe("sdk/host/generic_mode in the runtime (mocked)", function()
    local env, ui, host, rt, mock, fake, providers, generic_mode, set_ui

    before_each(function()
        env = tts.install()
        ui = tts_ui.install()
        host = tts_ui.player("White", "Host", true)
        ui.players = { host }
        for name in pairs(package.loaded) do
            if name:find("^sdk%.") then package.loaded[name] = nil end
        end
        providers = require("sdk.providers")
        mock = require("sdk.providers.mock_transport").new()
        providers.set_transport(mock)
        generic_mode = require("sdk.host.generic_mode")
        fake = fake_table.new()
        set_ui = {}
        local ui_rec = {
            set_attribute = function(id, attr, value)
                set_ui[id] = set_ui[id] or {}
                set_ui[id][attr] = value
            end,
            set_value = function(id, value)
                set_ui[id] = set_ui[id] or {}
                set_ui[id].value = value
            end,
        }
        rt = require("sdk.host.runtime").new({ ui = ui_rec, mode = generic_mode.new({ api = fake.api }) })
    end)

    after_each(function()
        providers.set_transport(nil)
        tts_ui.uninstall()
        tts.uninstall()
    end)

    local function make_ai(seat)
        for _ = 1, 3 do
            if (set_ui["mm_seat_" .. seat .. "_kind"] or {}).text == "AI" then return end
            rt:ui_click(host, "-1", "mm_seat_" .. seat .. "_kind")
        end
        assert.equal("AI", set_ui["mm_seat_" .. seat .. "_kind"].text)
    end

    it("seats the TTS colours and queues nothing until a seat's turn is set", function()
        rt:on_load("")
        local g = rt:current_game()
        assert.equal("generic", g.name)
        assert.equal(10, #g.seat_list())
        rt:ui_end_edit(host, "m", "mm_model")
        make_ai("Red")
        rt:toggle_ai()
        assert.equal(0, #mock.requests)
        assert.same({}, g.pending())
    end)

    it("asks the AI seat's model with that seat's view and hands its action to a human (apply is a stub until #16)",
        function()
            rt:on_load("")
            rt:ui_end_edit(host, "m", "mm_model")
            make_ai("Red")
            local g = rt:current_game()
            local reply = helpers.tool_reply('{"intent":"move the soldier"}')
            reply.delay = 1 -- answered after Start AI returned
            mock:queue(reply)
            g.set_active_seat("Red")
            rt:toggle_ai() -- Start AI
            assert.equal(1, #mock.requests)
            env.wait:advance(1)
            -- the prompt is the seat's view: Red's own hand, never Blue's
            local body = mock.requests[1].body
            assert.is_string(body)
            for _, secret in ipairs(fake.secrets.blue_hand) do assert.is_nil(body:find(secret, 1, true)) end
            local status = rt.agents:status()
            assert.equal(1, #status.awaiting)
            assert.equal("awaiting_human", rt.agents:decision_state(status.awaiting[1]))
            assert.same({ id = status.awaiting[1], seat = "Red", reason = "apply_failed" }, rt.agents:first_awaiting())
            local said = table.concat(env.printed, "\n")
            assert.matches("Red", said)
            -- the seat's turn is still wanted, but no second request goes out
            rt:tick()
            assert.equal(1, #mock.requests)
        end)

    it("saves only the sandbox handles and restores them", function()
        rt:on_load("")
        local g = rt:current_game()
        g.adapter.observe("Red") -- assigns handles
        local text = rt:on_save()
        local data = JSON.decode(text)
        assert.equal(1, data.sections.sandbox.version)
        for _, list in pairs(fake.secrets) do
            for _, secret in ipairs(list) do assert.is_nil(text:find(secret, 1, true), secret) end
        end
        rt:on_load(text)
        assert.same(data.sections.sandbox, rt:current_game().adapter.serialize())
    end)

    it("rebinds a handle when an object changes state", function()
        rt:on_load("")
        local g = rt:current_game()
        local view = g.adapter.observe("Red")
        assert.is_table(view)
        local before = g.adapter.serialize()
        local object = { getGUID = function() return "zz9999" end }
        rt:on_object_event("onObjectStateChange", nil, object, "notmapped")
        assert.same(before, g.adapter.serialize())
        rt:on_object_event("onObjectDrop", "Red", object) -- ignored in generic mode
        assert.same(before, g.adapter.serialize())
        rt:on_object_event("onObjectStateChange", nil, object, "c00002") -- a mapped card changed state
        local after = g.adapter.serialize()
        assert.not_same(before, after)
        assert.is_truthy(JSON.encode(after):find("zz9999", 1, true))
    end)
end)
