-- Agent queue with a generic-mode adapter (issue #64): observe + apply only,
-- no legalActions and no validate. Mocked: TTS stubs, the mock transport, the
-- fake adapter with its optional features removed, a manual fake provider.
local h = require("tests.spec.agents.helpers")

local function generic(w)
    w.adapter.legalActions = nil
    w.adapter.validate = nil
    return w
end

describe("sdk/agents/queue in generic mode (no legalActions, no validate)", function()
    local w

    after_each(function() h.teardown(w) end)

    it("needs only observe and apply", function()
        w = h.world()
        local queue_mod = require("sdk.agents.queue")
        local rev = require("sdk.state.revision").new()
        assert.is_table(queue_mod.new({ adapter = { observe = function() return {} end,
            apply = function() return true end }, revision = rev, timer = false }))
        assert.has_error(function()
            queue_mod.new({ adapter = { observe = function() end }, revision = rev, timer = false })
        end)
        assert.has_error(function()
            queue_mod.new({ adapter = { apply = function() end }, revision = rev, timer = false })
        end)
        assert.has_error(function()
            queue_mod.new({ adapter = { observe = function() end, apply = function() end, validate = "yes" },
                revision = rev, timer = false })
        end)
        assert.has_error(function()
            queue_mod.new({ adapter = { observe = function() end, apply = function() end, legalActions = 1 },
                revision = rev, timer = false })
        end)
    end)

    it("applies and records a schema-valid action without validate, even an 'illegal' one", function()
        w = generic(h.world())
        -- Blue moves out of turn: the fake game would refuse it, but nothing
        -- pre-checks moves in generic mode; humans dispute it at the table.
        w.mock:queue(h.action_reply({ action = "play", target = 1 }))
        local id = assert(w.queue:enqueue({ seat = "Blue", kind = "turn" }))
        assert.equal(1, #w.adapter.applied)
        assert.same({ id = id, actor = "Blue", kind = "turn", expected_revision = 0,
            idempotency_key = "Blue:" .. id .. ":r0", params = { action = "play", target = 1 } },
            w.adapter.applied[1])
        assert.equal(1, w.revision:get())
        assert.equal(1, #w.events_of("applied"))
        assert.equal(0, w.adapter.calls.validate)
        assert.equal(0, #w.adapter.calls.legalActions)
    end)

    it("tells the model that actions are not pre-checked and lists no legal actions", function()
        w = generic(h.world())
        w.mock:queue(h.action_reply({ action = "pass" }))
        w.queue:enqueue({ seat = "Red" })
        local prompt = w.prompt(1)
        assert.matches("not pre%-checked", prompt)
        assert.is_nil(string.find(prompt, "Legal actions (JSON)", 1, true))
        assert.is_truthy(string.find(prompt, w.adapter.secret("Red"), 1, true))
        assert.is_nil(string.find(prompt, w.adapter.secret("Blue"), 1, true))
    end)

    it("still rejects schema-invalid output with feedback, then hands off", function()
        w = generic(h.world({ no_seats = true }))
        local p = h.manual_provider() -- skips the provider's own schema check
        assert(w.queue:add_seat("Red", { provider = p, schema = h.SCHEMA, color = "Red",
            timeout_s = 30, max_invalid_retries = 1 }))
        local id = w.queue:enqueue({ seat = "Red" })
        p.reply(1, { action = "dance" })
        assert.equal(0, #w.adapter.applied)
        assert.equal(1, #w.events_of("invalid"))
        assert.equal(2, #p.calls)
        local last = p.calls[2].messages[#p.calls[2].messages].content
        assert.matches("does not match the action schema", last)
        assert.matches("Choose again%.$", last)
        p.reply(2, { action = "play", target = 99 })
        assert.equal(0, #w.adapter.applied)
        assert.equal("awaiting_human", w.queue:decision_state(id))
        assert.equal(0, w.revision:get())
    end)

    it("keeps late replies, revision and idempotency guards", function()
        w = generic(h.world({ no_seats = true }))
        local p = h.manual_provider()
        assert(w.queue:add_seat("Red", { provider = p, schema = h.SCHEMA, color = "Red", timeout_s = 30 }))
        w.queue:enqueue({ seat = "Red" })
        w.adapter.external_change() -- revision moves while the model thinks
        p.reply(1, { action = "pass" })
        assert.equal(0, #w.adapter.applied)
        assert.equal(1, #w.events_of("stale"))
        p.reply(1, { action = "pass" }) -- duplicate/late reply: discarded
        assert.equal(0, #w.adapter.applied)
        assert.is_true(#w.events_of("discarded") >= 1)
    end)

    it("checks human submissions against the schema only", function()
        w = generic(h.world({ no_seats = true }))
        local p = h.manual_provider()
        assert(w.queue:add_seat("Red", { provider = p, schema = h.SCHEMA, color = "Red",
            timeout_s = 30, max_invalid_retries = 0 }))
        local id = w.queue:enqueue({ seat = "Red" })
        p.reply(1, { action = "dance" })
        assert.equal("awaiting_human", w.queue:decision_state(id))
        local ok, why = w.queue:submit_human(id, { action = "fly" })
        assert.is_false(ok)
        assert.equal("invalid", why)
        assert.is_true(w.queue:submit_human(id, { action = "play", target = 2 }))
        assert.equal(1, #w.adapter.applied)
        assert.equal("human", w.events_of("applied")[1].source)
    end)

    it("hands off when the schema check itself raises", function()
        w = generic(h.world({ no_seats = true }))
        local p = h.manual_provider()
        -- MOCK: a schema table whose `type` read raises inside schema.validate.
        local bad = setmetatable({}, { __index = function() error("boom") end })
        assert(w.queue:add_seat("Red", { provider = p, schema = bad, color = "Red", timeout_s = 30 }))
        local id = w.queue:enqueue({ seat = "Red" })
        p.reply(1, { action = "pass" })
        assert.equal("awaiting_human", w.queue:decision_state(id))
        assert.equal(0, #w.adapter.applied)
    end)
end)
