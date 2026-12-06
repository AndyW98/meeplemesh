-- Observation isolation leak test (issue #5). Mocked: TTS stubs, mock
-- transport, fake adapter holding per-seat secrets. Asserts that no other
-- seat's private data reaches any prompt, recorded request body, log line,
-- chat output, event or save.
local h = require("tests.spec.agents.helpers")
local fake_adapter = require("tests.fixtures.fake_adapter")
local agent_log = require("sdk.agents.log")

local SEATS = { "Red", "Blue", "Green" }

local function contains(haystack, needle)
    return string.find(haystack, needle, 1, true) ~= nil
end

local function dump(value, seen)
    seen = seen or {}
    if type(value) ~= "table" then return tostring(value) end
    if seen[value] then return "" end
    seen[value] = true
    local parts = {}
    for k, v in pairs(value) do parts[#parts + 1] = dump(k, seen) .. "=" .. dump(v, seen) end
    return "{" .. table.concat(parts, ",") .. "}"
end

--- Every leak found in the world, as readable strings (empty = no leak).
local function find_leaks(w)
    local leaks = {}
    local private = {}
    for _, seat in ipairs(SEATS) do private[seat] = w.adapter.private_strings(seat) end

    -- 1. Prompts and recorded request bodies: only the requesting seat's own data.
    for i, request in ipairs(w.mock.requests) do
        local body = request.body
        local seat = string.match(w.prompt(i), "Seat: (%w+)")
        for _, other in ipairs(SEATS) do
            if other ~= seat then
                for _, s in ipairs(private[other]) do
                    if contains(body, s) then leaks[#leaks + 1] = "request " .. i .. " (" .. seat .. ") has " .. s end
                end
            end
        end
    end

    -- 2. Logs, chat output, events (minus the orchestrator-only `action`), saves: no private data at all.
    local lines = {}
    for _, e in ipairs(w.log:all()) do lines[#lines + 1] = agent_log.format(e) end
    for _, l in ipairs(w.env.logged) do lines[#lines + 1] = tostring(l.value) .. tostring(l.label) end
    for _, p in ipairs(w.env.printed) do lines[#lines + 1] = p end
    for _, b in ipairs(w.env.broadcast) do lines[#lines + 1] = tostring(b.message) end
    for _, e in ipairs(w.events) do
        local copy = {}
        for k, v in pairs(e) do if k ~= "action" then copy[k] = v end end
        lines[#lines + 1] = dump(copy)
    end
    lines[#lines + 1] = JSON.encode(w.queue:serialize())
    local text = table.concat(lines, "\n")
    for _, seat in ipairs(SEATS) do
        for _, s in ipairs(private[seat]) do
            if contains(text, s) then leaks[#leaks + 1] = "log/output/event/save has " .. s end
        end
    end
    return leaks
end

describe("observation isolation (leak test)", function()
    local w
    after_each(function() h.teardown(w) end)

    local function play(n) return { action = "play", target = n } end

    local function run_game()
        local q = w.queue
        w.mock:queue(
            h.action_reply(play(7)), h.action_reply(play(1)),   -- Red: invalid (feedback names own hand), then ok
            { hold = true }, h.action_reply(play(2)),           -- Blue: timeout, then ok
            h.action_reply({ action = "fly" }), h.action_reply(play(3)), -- Green: malformed, then ok
            h.action_reply(play(8)), h.action_reply(play(9)), h.action_reply(play(6)) -- Red: exhausted
        )
        q:enqueue({ seat = "Red", kind = "turn" })
        q:enqueue({ seat = "Blue", kind = "turn" })
        w.env.wait:advance(30)
        q:enqueue({ seat = "Green", kind = "turn" })
        local red = q:enqueue({ seat = "Red", kind = "turn", instruction = "Second round." })
        assert.equal("awaiting_human", q:decision_state(red))
        assert.is_true(q:submit_human(red, play(4)))
        -- Save, restore and a stale reply on top.
        w.mock:queue({ hold = true }, h.action_reply(play(5)))
        q:enqueue({ seat = "Blue", kind = "turn" })
        assert(q:restore(q:serialize()))
        q:resume()
        w.mock:deliver(10, h.action_reply(play(5)))
    end

    it("never puts another seat's secret into prompts, requests, logs, chat, events or saves", function()
        w = h.world({ seats = SEATS, sink = agent_log.color_sink(function(seat) return seat end) })
        run_game()
        assert.equal(5, #w.adapter.applied)
        assert.is_true(w.mock:count() >= 11)

        -- Sanity: each request did carry its own seat's secret (observe(seat) is used).
        for i in ipairs(w.mock.requests) do
            local seat = string.match(w.prompt(i), "Seat: (%w+)")
            assert.is_true(contains(w.mock.requests[i].body, w.adapter.secret(seat)), "request " .. i)
        end
        -- observe/legalActions were only asked about the seat being decided.
        for _, seat in ipairs(w.adapter.calls.observe) do assert.is_truthy(w.queue:session(seat)) end

        assert.same({}, find_leaks(w))
        -- D14: never log() or printToAll; private lines only to the seat's own color.
        assert.equal(0, #w.env.logged)
        assert.is_true(#w.env.broadcast > 0)
        for _, b in ipairs(w.env.broadcast) do
            assert.not_equal("all", b.to)
            assert.matches("^%[MeepleMesh%]%[" .. b.to .. "%]", b.message)
        end
    end)

    it("detects a leaking adapter (negative control)", function()
        w = h.world({ seats = SEATS })
        local observe = w.adapter.observe
        w.adapter.observe = function(seat)
            local o = observe(seat)
            o.public.gossip = w.adapter.secret(seat == "Red" and "Blue" or "Red")
            return o
        end
        run_game()
        assert.is_true(#find_leaks(w) > 0)
    end)

    it("uses only observe(seat) and legalActions(seat) from the adapter to build prompts", function()
        w = h.world({ seats = SEATS })
        local touched = {}
        local guarded = setmetatable({}, { __index = function(_, k)
            touched[k] = true
            return w.adapter[k]
        end })
        local observation = require("sdk.security.observation")
        local view = assert(observation.capture(guarded, "Blue"))
        observation.build_messages(view, {})
        assert.same({ observe = true, legalActions = true }, touched)
        assert.is_nil(fake_adapter.secret)
    end)
end)
