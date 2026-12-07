-- sdk/sandbox/adapter: the generic-mode adapter end to end through the agent
-- queue (issues #14, #15, #64). Mocked: TTS stubs, the mock transport, the
-- fake table fixture. Negative controls: another seat's hand card names and
-- face-down names never reach a prompt, the agent log, chat, the state event
-- log or the save.
local h = require("tests.spec.agents.helpers")
local fake_table = require("tests.fixtures.fake_table")

describe("sdk/sandbox/adapter", function()
    local w, t, adapter, state

    -- The generic action schema (#16).
    local SCHEMA = require("sdk.sandbox.actions").SCHEMA

    before_each(function()
        w = h.world({ no_seats = true })
        t = fake_table.new()
        adapter = assert(require("sdk.sandbox.adapter").new({ api = t.api, private_areas = t.private_areas }))
        state = assert(require("sdk.state.state").new())
        local agent_log = require("sdk.agents.log")
        w.log = agent_log.new({ clock = function() return w.env.wait.now end,
            sink = agent_log.color_sink(function(seat) return seat end) })
        w.queue = require("sdk.agents.queue").new({
            adapter = adapter,
            revision = state:counter(),
            log = w.log,
            clock = function() return w.env.wait.now end,
            on_event = function(e) w.events[#w.events + 1] = e end,
        })
        for _, seat in ipairs({ "Red", "Blue" }) do
            assert(w.queue:add_seat(seat, { provider = w.provider, schema = SCHEMA, color = seat, timeout_s = 30 }))
        end
    end)
    after_each(function() h.teardown(w) end)

    it("has observe, apply and a structural validate; no legalActions (no rules engine)", function()
        assert.is_function(adapter.observe)
        assert.is_function(adapter.apply)
        assert.is_nil(adapter.legalActions)
        -- #16: validate is structural only (schema, visible handles, targets,
        -- counts, allowed buttons), never a game rule; see sdk/sandbox/actions.lua.
        assert.is_function(adapter.validate)
        assert.equal("generic", adapter.mode)
        assert.is_nil((require("sdk.sandbox.adapter").new({ api = {} })))
    end)

    it("without an exec api, a physical action goes to a human and nothing changes", function()
        -- Before #16 apply was a stub; now it needs the injected exec api
        -- (tests/spec/sandbox/generic_actions_spec.lua covers the moves).
        local handle = adapter.observe("Red") and adapter.handles:handle("w00001")
        assert.same({ false, "no table access configured" },
            { adapter.apply({ actor = "Red", params = { verb = "flip", objects = { handle } } }) })
        w.mock:queue(h.action_reply({ verb = "flip", objects = { handle } }))
        local id = w.queue:enqueue({ seat = "Red", kind = "turn" })
        assert.equal("awaiting_human", w.queue:decision_state(id))
        assert.equal("apply_failed", w.events_of("awaiting_human")[1].reason)
        assert.equal(0, state:revision())
    end)

    it("reports the host-set active seat", function()
        adapter.set_active_seat("Blue")
        assert.equal("Blue", adapter.observe("Red").active_seat)
        adapter.set_active_seat(nil)
        assert.equal("unknown", adapter.observe("Red").active_seat)
        local a2 = require("sdk.sandbox.adapter").new({ api = t.api, active_seat = function() return "Red" end })
        assert.equal("Red", a2.observe("Blue").active_seat)
    end)

    it("keeps other seats' secrets out of prompts, logs, chat, events and the save", function()
        w.mock:queue(h.action_reply({ verb = "pass" }), h.action_reply({ verb = "flip", objects = { "card_8" } }))
        w.queue:enqueue({ seat = "Red", kind = "turn" })
        w.queue:enqueue({ seat = "Blue", kind = "turn" })
        assert.equal(2, w.mock:count())

        local function contains(s, needle) return string.find(s, needle, 1, true) ~= nil end
        local forbidden = {
            Red = { t.secrets.blue_hand, t.secrets.blue_area },
            Blue = { t.secrets.red_hand, t.secrets.red_area },
        }
        local everyone = { t.secrets.face_down, t.secrets.deck, t.secrets.bag, t.secrets.hidden_zone }
        for i in ipairs(w.mock.requests) do
            local body = w.mock.requests[i].body
            local seat = string.match(w.prompt(i), "Seat: (%w+)")
            -- Sanity: the seat's own hand did reach its own prompt.
            assert.is_true(contains(body, t.secrets[string.lower(seat) .. "_hand"][1]), "own hand missing")
            for _, list in ipairs(forbidden[seat]) do
                for _, s in ipairs(list) do assert.is_false(contains(body, s), seat .. " prompt leaked " .. s) end
            end
            for _, list in ipairs(everyone) do
                for _, s in ipairs(list) do assert.is_false(contains(body, s), seat .. " prompt leaked " .. s) end
            end
        end

        -- Everything persisted or printed: no private name of any seat at all.
        local JSON = _G.JSON
        local sinks = {
            JSON.encode(w.queue:serialize()),
            JSON.encode(adapter.serialize()),
            JSON.encode(state:serialize()),
            JSON.encode(w.log:all()),
            JSON.encode(w.events),
            JSON.encode(w.env.broadcast),
            JSON.encode(w.env.printed),
            JSON.encode(w.env.logged),
        }
        for i, text in ipairs(sinks) do
            for _, s in ipairs(t.all_secrets()) do
                assert.is_false(contains(text, s), "sink " .. i .. " leaked " .. s)
            end
            assert.is_false(contains(text, t.token), "sink " .. i .. " leaked the secret token")
        end
    end)

    it("restores handles from the save", function()
        local before = adapter.observe("Red")
        local data = adapter.serialize()
        local a2 = require("sdk.sandbox.adapter").new({ api = t.api, private_areas = t.private_areas })
        assert.is_true(a2.restore(data))
        assert.same(before, a2.observe("Red"))
        assert.is_nil((a2.restore({ version = 9 })))
        assert.is_true(adapter.on_state_change("w00001", "w77777"))
    end)
end)
