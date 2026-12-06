-- Seat-scoped observation capture and prompt building (issue #5). Mocked: TTS JSON stub.
local tts = require("tts")

describe("sdk/security/observation", function()
    local observation

    before_each(function()
        tts.install()
        observation = require("sdk.security.observation")
    end)
    after_each(function() tts.uninstall() end)

    local function adapter(obs, legal)
        return {
            observe = function() return obs end,
            legalActions = function() return legal end,
        }
    end

    it("captures a deep copy sealed for the seat", function()
        local obs = { a = { b = 1 }, list = { "x", true } }
        local view = assert(observation.capture(adapter(obs, { { action = "pass" } }), "Red"))
        assert.same(obs, view.observation)
        obs.a.b = 2
        assert.equal(1, view.observation.a.b)
        assert.is_true(observation.is_sealed(view, "Red"))
        assert.is_false(observation.is_sealed(view, "Blue"))
        assert.is_false(observation.is_sealed({ seat = "Red", observation = {}, legal_actions = {} }))
        view.seat = "Blue" -- tampering breaks the seal
        assert.is_false(observation.is_sealed(view))
    end)

    it("treats nil observations as empty", function()
        local view = assert(observation.capture(adapter(nil, nil), "Red"))
        assert.same({}, view.observation)
        assert.same({}, view.legal_actions)
    end)

    it("rejects non-plain data, cycles, bad adapters and seats", function()
        local cyclic = {}
        cyclic.self = cyclic
        local bad = { function() end, { f = function() end }, cyclic, { [{}] = 1 }, { n = 0 / 0 }, { n = math.huge } }
        for i, obs in ipairs(bad) do
            local view, err = observation.capture(adapter(obs, {}), "Red")
            assert.is_nil(view, "case " .. i)
            assert.is_string(err)
        end
        assert.is_nil((observation.capture(adapter({}, function() end), "Red")))
        assert.is_nil((observation.capture({}, "Red")))
        assert.is_nil((observation.capture(adapter({}, {}), "")))
        local raising = { observe = function() error("x") end, legalActions = function() return {} end }
        assert.is_nil((observation.capture(raising, "Red")))
        raising = { observe = function() return {} end, legalActions = function() error("x") end }
        assert.is_nil((observation.capture(raising, "Red")))
    end)

    it("limits depth and size", function()
        local deep = {}
        local t = deep
        for _ = 1, 40 do
            t.n = {}
            t = t.n
        end
        assert.is_nil((observation.capture(adapter(deep, {}), "Red")))
        local big = {}
        for i = 1, 6000 do big[i] = i end
        assert.is_nil((observation.capture(adapter(big, {}), "Red")))
    end)

    it("builds messages only from a sealed view and bounded strings", function()
        local view = assert(observation.capture(adapter({ hp = 3 }, { { action = "pass" } }), "Red"))
        local msgs = observation.build_messages(view, { kind = "turn", instruction = "Go.\0",
            feedback = { "f1", "f2", "f3", "f4" }, memory = { "turn: pass" } })
        assert.equal("system", msgs[1].role)
        assert.equal(observation.DEFAULT_SYSTEM_PROMPT, msgs[1].content)
        assert.matches("Seat: Red", msgs[2].content)
        assert.matches("Decision: turn", msgs[2].content)
        assert.matches('Observation %(JSON%): {"hp":3}', msgs[2].content)
        assert.matches("Your recent actions:\n%- turn: pass", msgs[2].content)
        assert.is_nil(string.find(msgs[2].content, "\0", 1, true))
        assert.equal(5, #msgs) -- system, user, 3 latest feedback
        assert.matches("rejected: f2", msgs[3].content)

        local long = observation.build_messages(view, { system_prompt = string.rep("s", 3000) })
        assert.equal(2003, #long[1].content)

        assert.has_error(function() observation.build_messages({ seat = "Red" }, {}) end)
        assert.has_error(function() observation.build_messages(view, { state = {} }) end)
        assert.has_error(function() observation.build_messages(view, { instruction = {} }) end)
        assert.has_error(function() observation.build_messages(view, { feedback = "x" }) end)
    end)
end)
