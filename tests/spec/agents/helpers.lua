-- Shared fixtures for agent-queue specs (mocked: TTS stubs with a fake Wait
-- clock, the mock transport, a fake adapter; no network, no TTS).
local tts = require("tts")
local ph = require("tests.spec.providers.helpers")
local fake_adapter = require("tests.fixtures.fake_adapter")

local M = {}

M.SCHEMA = {
    type = "object",
    properties = {
        action = { type = "string", enum = { "play", "pass" } },
        target = { type = "integer", minimum = 1, maximum = 9 },
    },
    required = { "action" },
    additionalProperties = false,
}

--- Tool-call reply carrying `action` (a table), as the mock transport expects.
function M.action_reply(action, extra)
    local reply = ph.tool_reply(JSON.encode(action))
    for k, v in pairs(extra or {}) do reply[k] = v end
    return reply
end

--- Build a full test world. options: seats, seat_config (merged into every
-- add_seat), timer (custom), no_seats (skip add_seat).
function M.world(options)
    options = options or {}
    local w = {}
    w.env = tts.install()
    w.providers = require("sdk.providers")
    w.mock = require("sdk.providers.mock_transport").new()
    w.providers.set_transport(w.mock)
    w.providers.set_clock(function() return w.env.wait.now end)
    w.revision = require("sdk.state.revision").new()
    w.seats = options.seats or { "Red", "Blue" }
    w.adapter = fake_adapter.new({ seats = w.seats, revision = w.revision })
    w.events = {}
    w.log = require("sdk.agents.log").new({ clock = function() return w.env.wait.now end,
        sink = options.sink })
    w.queue = require("sdk.agents.queue").new({
        adapter = w.adapter,
        revision = w.revision,
        log = w.log,
        timer = options.timer,
        clock = function() return w.env.wait.now end,
        on_event = function(e) w.events[#w.events + 1] = e end,
    })
    w.provider = assert(w.providers.new(ph.config({ max_retries = 0, timeout_s = 600 })))
    if not options.no_seats then
        for _, seat in ipairs(w.seats) do
            local config = { provider = w.provider, schema = M.SCHEMA, color = seat, timeout_s = 30 }
            for k, v in pairs(options.seat_config or {}) do config[k] = v end
            assert(w.queue:add_seat(seat, config))
        end
    end

    function w.events_of(kind)
        local out = {}
        for _, e in ipairs(w.events) do
            if e.type == kind then out[#out + 1] = e end
        end
        return out
    end

    function w.request_body(i)
        return JSON.decode(w.mock.requests[i].body)
    end

    --- Concatenated text of every message of request i.
    function w.prompt(i)
        local parts = {}
        for _, m in ipairs(w.request_body(i).messages) do parts[#parts + 1] = m.content end
        return table.concat(parts, "\n")
    end

    return w
end

function M.teardown(w)
    if w and w.providers then
        w.providers.set_transport(nil)
        w.providers.set_clock(nil)
    end
    tts.uninstall()
end

--- MOCK: provider whose callbacks the test fires by hand, and which IGNORES
-- cancel() (like a WebRequest whose dispose() does not stop the callback,
-- audit WR-11). Used to prove the queue itself discards late replies.
function M.manual_provider()
    local p = { calls = {} }
    function p.request(_, messages, opts, callback)
        local call = { messages = messages, opts = opts, callback = callback, cancelled = false }
        p.calls[#p.calls + 1] = call
        return { cancel = function() call.cancelled = true return true end }
    end
    function p.reply(i, action)
        p.calls[i].callback({ ok = true, action = action, source = "tool_call" })
    end
    function p.fail(i, class, details)
        p.calls[i].callback({ ok = false, error = { class = class, message = class, details = details } })
    end
    return p
end

return M
