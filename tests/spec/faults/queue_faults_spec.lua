-- Fault injection at the agent queue with the real tic-tac-toe adapter
-- (issue #12). Mocked: TTS stubs with a fake Wait clock, the fault model in
-- tests/harness/faults.lua as the provider transport; no mod/global.lua, so
-- the queue's own guards are tested without the Global wiring around them.

local tts = require("tts")
local faults = require("tests.harness.faults")

describe("fault injection: agent queue with the tic-tac-toe adapter (mocked)", function()
    local env, providers, game, q, model, events

    local function events_of(kind)
        local out = {}
        for _, e in ipairs(events) do if e.type == kind then out[#out + 1] = e end end
        return out
    end

    local function setup(options)
        options = options or {}
        env = tts.install()
        for name in pairs(package.loaded) do
            if name:find("^sdk%.") or name:find("^adapters%.") then package.loaded[name] = nil end
        end
        providers = require("sdk.providers")
        model = faults.model({ seed = 4, script = options.script })
        providers.set_transport(model)
        local ttt = require("adapters.tictactoe.adapter")
        game = assert(ttt.new({ state_options = { clock = function() return env.wait.now end } }))
        events = {}
        q = require("sdk.agents.queue").new({
            adapter = game,
            revision = game.queue_revision(),
            clock = function() return env.wait.now end,
            rules_for = options.rules_for,
            on_event = function(e) events[#events + 1] = e end,
        })
        local provider = assert(providers.new({ base_url = "http://127.0.0.1:1234/v1", model = "m" }))
        for _, seat in ipairs(game.seat_list()) do
            assert(q:add_seat(seat, { provider = provider, schema = ttt.ACTION_SCHEMA,
                system_prompt = game.system_prompt(seat) }))
        end
    end

    -- X (White) plays cell 5 as a human would, outside the queue.
    local function x_plays(cell)
        local rev = game.queue_revision().get()
        assert(game.apply({ id = "h" .. rev, actor = "White", params = { cell = cell },
            expected_revision = rev, idempotency_key = "White:h" .. rev .. ":r" .. rev }))
    end

    local function enqueue_pending()
        local ids = {}
        for _, d in ipairs(game.pendingDecisions()) do
            ids[#ids + 1] = assert(q:enqueue({ seat = d.seat, kind = d.kind, instruction = d.instruction }))
        end
        return ids
    end

    after_each(function()
        providers.set_transport(nil)
        tts.uninstall()
    end)

    it("a reply that arrives after the position changed is stale: nothing applied, no retry", function()
        setup({ script = { "hold" } })
        x_plays(5)
        local id = enqueue_pending()[1]
        assert.equal(1, model.requests)
        -- The move is made another way while the model thinks (the queue is not told).
        local rev = game.queue_revision().get()
        assert(game.apply({ id = "host", actor = "Red", params = { cell = 1 }, expected_revision = rev,
            idempotency_key = "Red:host:r" .. rev }))
        local snapshot = game.serialize()
        assert.equal(1, model.release())
        assert.same(snapshot, game.serialize())
        assert.equal(1, #events_of("stale"))
        assert.is_nil(q:decision_state(id))
        assert.equal(1, model.requests) -- not retried: the decision is simply over
    end)

    it("a seat that waited for the host is asked again once that decision is cancelled", function()
        setup({ script = { "malformed", "malformed", "malformed" } })
        x_plays(5)
        local id = enqueue_pending()[1]
        assert.equal("awaiting_human", q:seat_status("Red"))
        -- The host made O's move another way: the orchestrator cancels the decision.
        local rev = game.queue_revision().get()
        assert(game.apply({ id = "host", actor = "Red", params = { cell = 1 }, expected_revision = rev,
            idempotency_key = "Red:host:r" .. rev }))
        assert.is_true(q:cancel(id))
        assert.equal("idle", q:seat_status("Red"))
        x_plays(9)
        enqueue_pending()
        assert.equal(4, model.requests) -- O's next turn goes to the model
        assert.equal(1, #events_of("applied"))
    end)

    it("a seat paused by the host stays paused when one of its decisions is cancelled", function()
        setup({ script = { "malformed", "malformed", "malformed" } })
        x_plays(5)
        local id = enqueue_pending()[1]
        q:pause_seat("Red")
        assert.is_true(q:cancel(id))
        assert.equal("paused", q:seat_status("Red"))
    end)

    it("set_timeout changes a seat's decision timer and rejects nonsense", function()
        setup({ script = { "silent", "good" } })
        assert.is_false((q:set_timeout("Red", 0)))
        assert.is_false((q:set_timeout("Red", 4000)))
        assert.is_false((q:set_timeout("Red", 0 / 0)))
        assert.is_true(q:set_timeout("Red", 5))
        x_plays(5)
        enqueue_pending()
        env.wait:advance(5)
        assert.equal(1, #events_of("timeout"))
        assert.equal(1, #events_of("applied"))
    end)

    it("a failing rulebook lookup gives no excerpts and the game goes on", function()
        local rules_mod = require("sdk.connector.rules")
        local down = { send = function(_, cb) cb({ error = "connection refused", status = 0 }); return { cancel = function() end } end }
        local lookup
        setup({ rules_for = function(seat, decision) return lookup(seat, decision) end })
        lookup = rules_mod.new({ transport = down }):rules_for_hook(function() return "placing a mark" end)
        x_plays(5)
        enqueue_pending()
        assert.equal(1, #events_of("applied"))
        assert.falsy(model.prompts[1]:find("<<<RULES", 1, true))
    end)

    it("a rules hook that raises is ignored and the game goes on", function()
        setup({ rules_for = function() error("rulebook exploded") end })
        x_plays(5)
        enqueue_pending()
        assert.equal(1, #events_of("applied"))
        assert.equal(0, #events_of("awaiting_human"))
    end)
end)
