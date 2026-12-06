-- Per-seat redacted agent log (issue #5, D14). Mocked: TTS print/printToColor stubs.
local tts = require("tts")
local ph = require("tests.spec.providers.helpers")

describe("sdk/agents/log", function()
    local env, agent_log

    before_each(function()
        env = tts.install()
        agent_log = require("sdk.agents.log")
    end)
    after_each(function() tts.uninstall() end)

    it("keeps entries per seat, bounded, with only whitelisted scalar fields", function()
        local t = 0
        local log = agent_log.new({ max_per_seat = 2, clock = function()
            t = t + 1
            return t
        end })
        log:record("Red", "a", { decision_id = "d1", attempt = 1, prompt = "SECRET", class = { "x" } })
        log:record("Blue", "b", { reason = "r" })
        log:record("Red", "c")
        log:record("Red", "d")
        local red = log:entries("Red")
        assert.equal(2, #red)
        assert.same({ "c", "d" }, { red[1].event, red[2].event })
        assert.equal(3, red[1].t)
        assert.equal(1, #log:entries("Blue"))
        assert.same({}, log:entries("Green"))
        assert.equal("b", log:all()[1].event)
        red[1].event = "changed"
        assert.equal("c", log:entries("Red")[1].event)
    end)

    it("drops non-whitelisted fields and redacts strings", function()
        local log = agent_log.new({ secrets = { "hunter22" } })
        local e = log:record("Red", "x", { prompt = "SECRET", reason = "key " .. ph.KEY .. " hunter22",
            class = { "t" } })
        assert.is_nil(e.prompt)
        assert.is_nil(e.class)
        assert.equal("key [REDACTED] [REDACTED]", e.reason)
        assert.equal("[MeepleMesh][Red] x reason=key [REDACTED] [REDACTED]", agent_log.format(e))
    end)

    it("sends lines privately with printToColor, or to the host with print; never log()/printToAll", function()
        local log = agent_log.new({ sink = agent_log.color_sink(function(seat) return seat == "Red" and "Red" or nil end) })
        log:record("Red", "x", { decision_id = "d1" })
        log:record("Blue", "y")
        assert.equal(1, #env.broadcast)
        assert.equal("Red", env.broadcast[1].to)
        assert.equal("[MeepleMesh][Red] x decision_id=d1", env.broadcast[1].message)

        local host = agent_log.new({ sink = agent_log.host_sink() })
        host:record("Blue", "z")
        assert.same({ "[MeepleMesh][Blue] z" }, env.printed)
        assert.equal(0, #env.logged)

        local broken = agent_log.new({ sink = function() error("sink failed") end })
        assert.has_no_error(function() broken:record("Red", "x") end)
    end)
end)
