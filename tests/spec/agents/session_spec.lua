-- Per-seat agent sessions (issue #5). Pure Lua.
local session = require("sdk.agents.session")

describe("sdk/agents/session", function()
    local schema = { type = "object" }
    local provider = { request = function() end }

    it("applies defaults and validates config", function()
        local s = assert(session.new("Red", { schema = schema, provider = provider, color = "Red" }))
        assert.equal(session.DEFAULTS.timeout_s, s.timeout_s)
        assert.equal(2, s.max_invalid_retries)
        assert.same({ seat = "Red", color = "Red", timeout_s = 60, max_invalid_retries = 2, max_failure_retries = 1,
            memory_size = 5, has_provider = true }, s:settings())

        local bad = {
            { "", { schema = schema } },
            { "a b", { schema = schema } },
            { string.rep("a", 33), { schema = schema } },
            { "Red", {} },
            { "Red", { schema = schema, provider = {} } },
            { "Red", { schema = schema, system_prompt = 1 } },
            { "Red", { schema = schema, color = 1 } },
            { "Red", { schema = schema, timeout_s = 0 } },
            { "Red", { schema = schema, timeout_s = 4000 } },
            { "Red", { schema = schema, max_invalid_retries = -1 } },
            { "Red", { schema = schema, max_failure_retries = 1.5 } },
            { "Red", { schema = schema, provider_retries = 11 } },
            { "Red", { schema = schema, memory_size = 51 } },
        }
        for i, case in ipairs(bad) do
            local s2, err = session.new(case[1], case[2])
            assert.is_nil(s2, "case " .. i)
            assert.is_string(err)
        end
        assert.is_nil((session.new(nil)))
        local ok = assert(session.new("Red", { schema = schema, timeout_s = 5, max_invalid_retries = 0,
            provider_retries = 0, memory_size = 0 }))
        assert.equal(5, ok.timeout_s)
        assert.is_false(ok:settings().has_provider)
    end)

    it("keeps a bounded memory of its own actions", function()
        local s = assert(session.new("Red", { schema = schema, memory_size = 2 }))
        s:remember("a")
        s:remember("b")
        s:remember("c")
        assert.same({ "b", "c" }, s:memory())
        s:forget()
        assert.same({}, s:memory())
        local none = assert(session.new("Red", { schema = schema, memory_size = 0 }))
        none:remember("a")
        assert.same({}, none:memory())
    end)

    it("swaps providers", function()
        local s = assert(session.new("Red", { schema = schema }))
        s:set_provider(provider)
        assert.equal(provider, s.provider)
        assert.has_error(function() s:set_provider({}) end)
    end)
end)
