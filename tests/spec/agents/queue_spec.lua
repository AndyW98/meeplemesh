-- Agent decision queue (issue #5). Mocked: TTS stubs (fake Wait clock), the
-- mock transport, a fake adapter and a manual fake provider. No TTS, no network.
local h = require("tests.spec.agents.helpers")

describe("sdk/agents/queue", function()
    local w

    after_each(function() h.teardown(w) end)

    local function play(n) return { action = "play", target = n } end

    describe("sessions and FIFO", function()
        before_each(function() w = h.world() end)

        it("processes one authoritative decision at a time, in FIFO order", function()
            w.mock:queue({ hold = true }, { hold = true })
            local d1 = assert(w.queue:enqueue({ seat = "Red", kind = "turn" }))
            local d2 = assert(w.queue:enqueue({ seat = "Blue", kind = "turn" }))
            assert.equal(1, w.mock:count())
            assert.equal("in_flight", w.queue:decision_state(d1))
            assert.equal("pending", w.queue:decision_state(d2))
            assert.equal("thinking", w.queue:seat_status("Red"))

            w.mock:deliver(1, h.action_reply(play(1)))
            assert.is_nil(w.queue:decision_state(d1))
            assert.equal(2, w.mock:count())
            w.mock:deliver(2, h.action_reply(play(2)))
            assert.equal(2, #w.adapter.applied)
            assert.same({ "Red", "Blue" }, { w.adapter.applied[1].actor, w.adapter.applied[2].actor })
            assert.equal(2, w.revision:get())
        end)

        it("serves the priority lane (reaction windows) before the FIFO lane", function()
            w.queue:pause()
            local a = w.queue:enqueue({ seat = "Red" })
            local b = w.queue:enqueue({ seat = "Blue" })
            local c = w.queue:enqueue({ seat = "Blue", kind = "reaction", priority = true })
            assert.equal(0, w.mock:count())
            w.mock:queue({ hold = true }, { hold = true }, { hold = true })
            w.queue:resume()
            assert.equal(c, w.queue:in_flight().decision_id)
            w.queue:cancel(c)
            assert.equal(a, w.queue:in_flight().decision_id)
            w.queue:cancel(a)
            assert.equal(b, w.queue:in_flight().decision_id)
        end)

        it("applies a valid action with seat, id, revision and idempotency key", function()
            w.mock:queue(h.action_reply(play(3)))
            local id = w.queue:enqueue({ seat = "Red", kind = "turn" })
            local a = w.adapter.applied[1]
            assert.same({ id = id, actor = "Red", kind = "turn", expected_revision = 0,
                idempotency_key = "Red:" .. id .. ":r0", params = play(3) }, a)
            local applied = w.events_of("applied")[1]
            assert.equal("model", applied.source)
            assert.equal(1, applied.revision)
            assert.same({ "turn: {\"action\":\"play\",\"target\":3}" }, w.queue:session("Red"):memory())
        end)

        it("tags every in-flight request", function()
            w.mock:queue({ hold = true })
            local id = w.queue:enqueue({ seat = "Red" })
            local tag = w.queue:in_flight()
            assert.equal("Red", tag.seat)
            assert.equal(id, tag.decision_id)
            assert.equal(0, tag.expected_revision)
            assert.equal("Red:" .. id .. ":r0", tag.idempotency_key)
            assert.equal(1, tag.epoch)
            assert.equal(1, tag.attempt)
            assert.is_string(tag.request_id)
            assert.same(tag, w.queue:status().current)
        end)

        it("rejects specs that try to pass state or unknown fields", function()
            local id, err = w.queue:enqueue({ seat = "Red", state = { secret = "x" } })
            assert.is_nil(id)
            assert.matches("unsupported field state", err)
            assert.is_nil((w.queue:enqueue({ seat = "Nobody" })))
            assert.is_nil((w.queue:enqueue({ seat = "Red", instruction = { "x" } })))
            assert.is_nil((w.queue:enqueue({ seat = "Red", instruction = string.rep("x", 2001) })))
            assert.is_nil((w.queue:enqueue({ seat = "Red", timeout_s = 0 })))
            assert.is_nil((w.queue:enqueue({ seat = "Red", priority = "yes" })))
            assert.is_nil((w.queue:enqueue({ seat = "Red", kind = 3 })))
            assert.is_nil((w.queue:enqueue("Red")))
            assert.equal(0, w.mock:count())
        end)

        it("rejects bad seats and duplicate registration", function()
            assert.is_nil((w.queue:add_seat("Red", { schema = h.SCHEMA })))
            assert.is_nil((w.queue:add_seat("bad seat", { schema = h.SCHEMA })))
            assert.is_nil((w.queue:add_seat("Green", {})))
        end)

        it("requires a full adapter and a revision", function()
            local queue_mod = require("sdk.agents.queue")
            assert.has_error(function() queue_mod.new({ revision = w.revision }) end)
            assert.has_error(function() queue_mod.new({ adapter = { observe = function() end }, revision = w.revision }) end)
            assert.has_error(function() queue_mod.new({ adapter = w.adapter }) end)
        end)
    end)

    describe("discarding stale, cancelled, duplicate and restored replies", function()
        local p
        before_each(function()
            w = h.world({ no_seats = true })
            p = h.manual_provider()
            assert(w.queue:add_seat("Red", { provider = p, schema = h.SCHEMA, timeout_s = 30 }))
            assert(w.queue:add_seat("Blue", { provider = p, schema = h.SCHEMA, timeout_s = 30 }))
        end)

        it("drops a reply when the revision changed meanwhile", function()
            local id = w.queue:enqueue({ seat = "Red" })
            w.adapter.external_change()
            p.reply(1, play(1))
            assert.equal(0, #w.adapter.applied)
            assert.equal(id, w.events_of("stale")[1].decision_id)
            assert.is_nil(w.queue:decision_state(id))
        end)

        it("ignores a duplicate delivery", function()
            w.queue:enqueue({ seat = "Red" })
            p.reply(1, play(1))
            p.reply(1, play(1))
            assert.equal(1, #w.adapter.applied)
            assert.equal("late_or_duplicate", w.events_of("discarded")[1].reason)
        end)

        it("ignores the reply to a cancelled decision", function()
            local id = w.queue:enqueue({ seat = "Red" })
            assert.is_true(w.queue:cancel(id))
            assert.is_true(p.calls[1].cancelled)
            p.reply(1, play(1))
            assert.equal(0, #w.adapter.applied)
            assert.equal(1, #w.events_of("cancelled"))
            assert.equal(1, #w.events_of("discarded"))
            assert.is_false(w.queue:cancel(id))
        end)

        it("ignores replies from before an invalidation (load/rewind) and asks again", function()
            local id = w.queue:enqueue({ seat = "Red" })
            w.queue:invalidate("load")
            assert.equal(2, #p.calls)
            assert.equal(2, w.queue:in_flight().epoch)
            p.reply(1, play(1))
            assert.equal(0, #w.adapter.applied)
            assert.equal("invalidated", w.events_of("discarded")[1].reason)
            p.reply(2, play(2))
            assert.equal(1, #w.adapter.applied)
            assert.equal(id, w.adapter.applied[1].id)
        end)

        it("never applies the same idempotency key twice", function()
            local id = w.queue:enqueue({ seat = "Red" })
            local key = "Red:" .. id .. ":r0"
            w.queue.applied[key] = true -- as if restored from a save that already applied it
            p.reply(1, play(1))
            assert.equal(0, #w.adapter.applied)
            assert.equal(1, #w.events_of("duplicate"))
        end)

        it("discards a late reply after a timeout even if cancel did not stop it", function()
            w.queue:enqueue({ seat = "Red" })
            w.env.wait:advance(30)
            assert.equal(1, #w.events_of("timeout"))
            assert.is_true(p.calls[1].cancelled)
            assert.equal(2, #p.calls)
            p.reply(1, play(1)) -- late: transport ignored cancel
            assert.equal(0, #w.adapter.applied)
            p.reply(2, play(1))
            assert.equal(1, #w.adapter.applied)
        end)

        it("treats provider failures as failures and auth errors as human hand-off", function()
            local id = w.queue:enqueue({ seat = "Red" })
            p.fail(1, "server")
            assert.equal(2, #p.calls)
            p.fail(2, "network")
            assert.equal("awaiting_human", w.queue:decision_state(id))
            assert.equal("provider_failed", w.events_of("awaiting_human")[1].reason)

            local id2 = w.queue:enqueue({ seat = "Blue" })
            p.fail(3, "auth")
            assert.equal(3, #p.calls)
            assert.equal("awaiting_human", w.queue:decision_state(id2))
        end)

        it("names a rate limit when the last failure was HTTP 429", function()
            local id = w.queue:enqueue({ seat = "Red" })
            p.fail(1, "rate_limit")
            p.fail(2, "rate_limit")
            assert.equal("awaiting_human", w.queue:decision_state(id))
            assert.equal("rate_limited", w.events_of("awaiting_human")[1].reason)
        end)

        it("hands off to a human when the adapter raises", function()
            w.adapter.observe = function() error("boom") end
            local id = w.queue:enqueue({ seat = "Red" })
            assert.equal("awaiting_human", w.queue:decision_state(id))
            assert.equal("observe_failed", w.events_of("awaiting_human")[1].reason)
            assert.equal(0, #p.calls)
        end)

        it("hands off when validate raises", function()
            w.adapter.validate = function() error("boom") end
            local id = w.queue:enqueue({ seat = "Red" })
            p.reply(1, play(1))
            assert.equal("awaiting_human", w.queue:decision_state(id))
        end)

        it("hands off when the provider raises", function()
            p.request = function() error("bad provider") end
            local id = w.queue:enqueue({ seat = "Red" })
            assert.equal("awaiting_human", w.queue:decision_state(id))
            assert.equal("internal_error", w.events_of("awaiting_human")[1].reason)
        end)
    end)

    describe("timeouts", function()
        before_each(function() w = h.world() end)

        it("times out per decision, retries, then pauses the seat for a human; the queue moves on", function()
            w.mock:queue({ hold = true }, { hold = true }, h.action_reply(play(2)))
            w.queue:session("Blue").max_invalid_retries = 0
            local red = w.queue:enqueue({ seat = "Red", timeout_s = 5 })
            local blue = w.queue:enqueue({ seat = "Blue" })
            w.env.wait:advance(5)
            assert.equal(2, w.mock:count())
            assert.is_true(w.mock.handles[1].cancelled)
            w.env.wait:advance(5)
            assert.equal("awaiting_human", w.queue:decision_state(red))
            assert.equal("timeout_exhausted", w.events_of("awaiting_human")[1].reason)
            assert.equal("awaiting_human", w.queue:seat_status("Red"))
            -- Blue's decision ran, so the queue did not hang (Blue fails validation: not its turn).
            assert.equal(3, w.mock:count())
            assert.same({ red, blue }, w.queue:status().awaiting)

            -- A late reply to Red's first request changes nothing.
            w.mock:deliver(1, h.action_reply(play(1)))
            w.mock:deliver(2, h.action_reply(play(1)))
            for _, a in ipairs(w.adapter.applied) do assert.not_equal(red, a.id) end
        end)

        it("uses the seat timeout when the decision has none", function()
            w.mock:queue({ hold = true })
            w.queue:enqueue({ seat = "Red" })
            w.env.wait:advance(29)
            assert.equal(0, #w.events_of("timeout"))
            w.env.wait:advance(1)
            assert.equal(1, #w.events_of("timeout"))
        end)

        it("discards a slow transport reply that arrives after the decision timeout", function()
            w.mock:queue({ status = 200, json = h.action_reply(play(1)).json, delay = 50, ignore_cancel = true },
                h.action_reply(play(4)))
            w.queue:enqueue({ seat = "Red" })
            w.env.wait:advance(30)
            assert.equal(1, #w.adapter.applied)
            assert.equal(4, w.adapter.applied[1].params.target)
            w.env.wait:advance(30) -- slow reply #1 arrives now
            assert.equal(1, #w.adapter.applied)
        end)

        it("works without a timer (no Wait): decisions still complete", function()
            local queue_mod = require("sdk.agents.queue")
            local q = queue_mod.new({ adapter = w.adapter, revision = w.revision, timer = false })
            assert.is_nil(q.timer)
            assert(q:add_seat("Red", { provider = w.provider, schema = h.SCHEMA }))
            w.mock:queue(h.action_reply(play(1)))
            q:enqueue({ seat = "Red" })
            assert.equal(1, #w.adapter.applied)
        end)
    end)

    describe("invalid actions", function()
        before_each(function() w = h.world() end)

        it("retries with validation feedback, then applies", function()
            w.mock:queue(h.action_reply(play(7)), h.action_reply(play(2)))
            w.queue:enqueue({ seat = "Red" })
            assert.equal(2, w.mock:count())
            local second = w.prompt(2)
            assert.matches("rejected: slot 7 is taken", second, 1, true)
            assert.is_nil(string.find(w.prompt(1), "rejected", 1, true))
            assert.equal(1, #w.adapter.applied)
            assert.equal(3, #w.request_body(2).messages)
        end)

        it("retries malformed output with the provider's schema details", function()
            w.mock:queue(h.action_reply({ action = "fly" }), h.action_reply(play(1)))
            w.queue:enqueue({ seat = "Red" })
            assert.matches("rejected: .*action", w.prompt(2))
            assert.equal(1, #w.adapter.applied)
        end)

        it("is bounded: after the retries the seat waits for a human", function()
            w.mock:queue(h.action_reply(play(7)), h.action_reply(play(8)), h.action_reply(play(9)),
                h.action_reply(play(1)))
            local id = w.queue:enqueue({ seat = "Red" })
            assert.equal(3, w.mock:count()) -- 1 + max_invalid_retries (2)
            assert.equal("awaiting_human", w.queue:decision_state(id))
            assert.equal("invalid_exhausted", w.events_of("awaiting_human")[1].reason)
            assert.equal(0, #w.adapter.applied)

            local ok, why = w.queue:submit_human(id, play(9))
            assert.is_false(ok)
            assert.equal("invalid", why)
            assert.equal("awaiting_human", w.queue:decision_state(id))

            assert.is_true(w.queue:submit_human(id, play(5)))
            assert.equal("human", w.events_of("applied")[1].source)
            assert.equal("idle", w.queue:seat_status("Red"))
            assert.is_false((w.queue:submit_human(id, play(4))))
        end)

        it("keeps only the latest feedback entries", function()
            w.queue:session("Red").max_invalid_retries = 5
            w.mock:queue(h.action_reply(play(6)), h.action_reply(play(7)), h.action_reply(play(8)),
                h.action_reply(play(9)), h.action_reply(play(1)))
            w.queue:enqueue({ seat = "Red" })
            local body = w.request_body(5)
            assert.equal(2 + 3, #body.messages)
        end)

        it("can send a decision waiting for a human back to the model", function()
            w.queue:session("Red").max_invalid_retries = 0
            w.mock:queue(h.action_reply(play(7)), h.action_reply(play(1)))
            local id = w.queue:enqueue({ seat = "Red" })
            assert.equal("awaiting_human", w.queue:decision_state(id))
            assert.is_true(w.queue:retry(id))
            assert.equal(1, #w.adapter.applied)
            assert.is_false(w.queue:retry(id))
        end)

        it("treats a reply without an action as invalid", function()
            w.queue:session("Red").max_invalid_retries = 0
            w.mock:queue(require("tests.spec.providers.helpers").chat_reply("hello"))
            local id = w.queue:enqueue({ seat = "Red" })
            assert.equal("awaiting_human", w.queue:decision_state(id))
        end)
    end)

    describe("controls", function()
        before_each(function() w = h.world() end)

        it("pause cancels the in-flight request; resume asks again", function()
            w.mock:queue({ hold = true }, h.action_reply(play(1)), { hold = true })
            local id = w.queue:enqueue({ seat = "Red" })
            w.queue:pause()
            assert.is_true(w.mock.handles[1].cancelled)
            assert.equal("pending", w.queue:decision_state(id))
            assert.is_true(w.queue:status().paused)
            w.queue:enqueue({ seat = "Blue" })
            assert.equal(1, w.mock:count())
            w.queue:resume()
            assert.equal(3, w.mock:count()) -- Red asked again (and applied), then Blue
            assert.equal(1, #w.adapter.applied)
            w.mock:deliver(1, h.action_reply(play(2)))
            assert.equal(id, w.adapter.applied[1].id)
            assert.equal(1, #w.events_of("paused"))
            assert.equal(1, #w.events_of("resumed"))
        end)

        it("pause and resume are idempotent", function()
            w.queue:resume()
            w.queue:pause()
            w.queue:pause()
            assert.equal(1, #w.events_of("paused"))
        end)

        it("pausing a seat lets other seats proceed", function()
            w.mock:queue({ hold = true }, { hold = true }, { hold = true })
            local red = w.queue:enqueue({ seat = "Red" })
            w.queue:pause_seat("Red")
            assert.equal("paused", w.queue:seat_status("Red"))
            assert.equal("pending", w.queue:decision_state(red))
            local blue = w.queue:enqueue({ seat = "Blue" })
            assert.equal(blue, w.queue:in_flight().decision_id)
            w.queue:cancel(blue)
            assert.is_nil(w.queue:in_flight())
            w.queue:resume_seat("Red")
            assert.equal(red, w.queue:in_flight().decision_id)
        end)

        it("cancels per seat and everything", function()
            w.queue:pause()
            w.queue:enqueue({ seat = "Red" })
            w.queue:enqueue({ seat = "Red" })
            w.queue:enqueue({ seat = "Blue" })
            assert.equal(2, w.queue:cancel_seat("Red"))
            assert.equal(1, w.queue:status().pending)
            assert.equal(1, w.queue:cancel_all())
            assert.equal(0, w.queue:status().pending)
        end)

        it("waits for a provider: unconfigured seats are skipped until set_provider", function()
            local q = w.queue
            q:session("Blue").provider = nil
            assert.equal("unconfigured", q:seat_status("Blue"))
            local id = q:enqueue({ seat = "Blue" })
            assert.equal("pending", q:decision_state(id))
            w.mock:queue({ hold = true })
            q:set_provider("Blue", w.provider)
            assert.equal(id, q:in_flight().decision_id)
        end)

        it("allows a manual override of a pending decision", function()
            w.queue:pause()
            local id = w.queue:enqueue({ seat = "Red" })
            assert.is_true(w.queue:submit_human(id, play(3)))
            assert.equal(1, #w.adapter.applied)
            assert.equal("unknown_decision", select(2, w.queue:submit_human("d99", play(1))))
            assert.equal("invalid", select(2, w.queue:submit_human(w.queue:enqueue({ seat = "Red" }), "x")))
        end)

        it("refuses a human override while the model request is in flight", function()
            w.mock:queue({ hold = true })
            local id = w.queue:enqueue({ seat = "Red" })
            assert.equal("in_flight", select(2, w.queue:submit_human(id, play(1))))
        end)
    end)

    describe("save and restore (D15)", function()
        before_each(function() w = h.world() end)

        it("saves pending decisions, restores them paused and discards old replies", function()
            w.mock:queue({ hold = true })
            local a = w.queue:enqueue({ seat = "Red", kind = "turn", instruction = "Your move." })
            local b = w.queue:enqueue({ seat = "Blue", priority = true })
            local saved = w.queue:serialize()
            assert.equal(2, #saved.decisions)
            assert.equal(a, saved.order[1])
            local text = JSON.encode(saved)
            assert.is_nil(string.find(text, "SECRET", 1, true))

            assert.is_true(w.queue:restore(saved))
            assert.is_true(w.queue:status().paused)
            assert.equal(2, w.queue:status().pending)
            w.mock:deliver(1, h.action_reply(play(1))) -- reply from before the restore
            assert.equal(0, #w.adapter.applied)

            w.mock:queue(h.action_reply(play(2)), h.action_reply(play(3)))
            w.queue:session("Blue").max_invalid_retries = 0
            w.queue:resume()
            assert.equal(1, #w.adapter.applied)
            assert.equal(a, w.adapter.applied[1].id) -- Red's turn: a applies; b (Blue, priority) was tried first
            assert.is_not_nil(b)
            assert.equal(3, w.mock:count())
        end)

        it("restores human-awaiting decisions and applied keys", function()
            local data = { version = 1, next_decision = 7,
                decisions = { { id = "d5", seat = "Red", state = "awaiting_human" }, { id = "d6", seat = "Blue" } },
                applied = { "Red:d4:r0" } }
            assert.is_true(w.queue:restore(data))
            assert.same({ "d5" }, w.queue:status().awaiting)
            assert.equal("pending", w.queue:decision_state("d6"))
            assert.is_true(w.queue.applied["Red:d4:r0"])
            assert.equal("d8", w.queue:enqueue({ seat = "Red" }))
        end)

        it("rejects bad data without changing the queue", function()
            w.queue:pause()
            w.queue:enqueue({ seat = "Red" })
            assert.is_false((w.queue:restore(nil)))
            assert.is_false((w.queue:restore({ version = 2, decisions = {} })))
            assert.is_false((w.queue:restore({ version = 1, decisions = { { id = "x", seat = "Red" } } })))
            assert.is_false((w.queue:restore({ version = 1, decisions = { { id = "d1", seat = "Nobody" } } })))
            assert.equal(1, w.queue:status().pending)
        end)
    end)

    describe("rules_for hook (issue #9: bounded, untrusted rulebook excerpts)", function()
        before_each(function() w = h.world() end)

        it("puts the hook's excerpts into the prompt, framed as untrusted", function()
            local observation = require("sdk.security.observation")
            w.queue.rules_for = function()
                return { { heading = "Setup", text = "Each player starts with 3 cards." } }
            end
            w.mock:queue(h.action_reply(play(1)))
            w.queue:enqueue({ seat = "Red", kind = "turn" })
            local c = w.prompt(1)
            assert.is_not_nil(string.find(c, observation.RULES_PREAMBLE, 1, true))
            assert.equal("## Setup\nEach player starts with 3 cards.",
                string.match(c, "<<<RULES\n(.-)\nRULES>>>"))
            assert.equal(1, #w.adapter.applied)
        end)

        it("gives the hook only the seat and the decision's id, kind and instruction", function()
            w.queue.rules_for = function(...)
                assert.equal(2, select("#", ...)) -- never the state or the observation
                local seat, info = ...
                w.rules_seen = { seat = seat, info = info }
            end
            w.mock:queue({ hold = true })
            local id = assert(w.queue:enqueue({ seat = "Blue", kind = "reaction", instruction = "React!" }))
            assert.equal("Blue", w.rules_seen.seat)
            assert.same({ id = id, kind = "reaction", instruction = "React!" }, w.rules_seen.info)
        end)

        it("sends the request anyway when the hook raises, returns nothing, a string or a malformed list", function()
            local hooks = {
                function() error("boom") end,
                function() return nil end,
                function() return "not a list" end,
                function() return { { heading = "H" } } end, -- item without text
                function() return { { heading = 123, text = "x" } } end, -- non-string heading
                function() return { 42 } end,                -- item that is not a table
            }
            for i, hook in ipairs(hooks) do
                w = h.world()
                w.queue.rules_for = hook
                w.mock:queue(h.action_reply(play(1)))
                local id = assert(w.queue:enqueue({ seat = "Red" }))
                assert.equal(1, w.mock:count(), "case " .. i)
                assert.is_nil(string.find(w.mock.requests[1].body, "RULES", 1, true))
                assert.equal(1, #w.adapter.applied, "case " .. i)
                assert.is_nil(w.queue:decision_state(id))
            end
        end)

        it("rejects a rules_for that is not a function", function()
            local queue_mod = require("sdk.agents.queue")
            assert.has_error(function()
                queue_mod.new({ adapter = w.adapter, revision = w.revision, rules_for = "x" })
            end)
            assert.has_error(function()
                queue_mod.new({ adapter = w.adapter, revision = w.revision, rules_for = {} })
            end)
        end)

        it("puts only the hook's output in the block, never another seat's secret", function()
            w.queue.rules_for = function()
                return { { text = "Public rule text." } }
            end
            w.mock:queue(h.action_reply(play(1)))
            w.queue:enqueue({ seat = "Red", kind = "turn" })
            local block = string.match(w.prompt(1), "<<<RULES\n(.-)\nRULES>>>")
            assert.equal("Public rule text.", block)
            assert.is_nil(string.find(block, w.adapter.secret("Blue"), 1, true))
            assert.is_nil(string.find(block, w.adapter.secret("Red"), 1, true))
            -- Sanity: the request does carry Red's own secret from observe(seat).
            assert.is_not_nil(string.find(w.mock.requests[1].body, w.adapter.secret("Red"), 1, true))
        end)
    end)
end)
