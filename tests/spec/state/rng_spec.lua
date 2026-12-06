-- Seeded deterministic RNG (issue #6). Pure Lua; no TTS stubs needed.
local rng_mod = require("sdk.state.rng")

-- Reference MINSTD values computed from the documented algorithm
-- (x = 16807 * x mod (2^31 - 1)); they pin the stream so an accidental
-- algorithm change fails here instead of silently changing recorded seeds.
local FUNCTION_42 = { 705894, 1126542223, 1579310009, 565444343, 807934826, 421520601 }
local FUNCTION_DIE_SEED = { 2, 6, 1, 4, 2, 1, 4, 1 } -- rng:int(1, 6) with seed 20261206

describe("sdk/state/rng", function()
    it("is deterministic: the same seed gives the same stream", function()
        local a, b = assert(rng_mod.new(12345)), assert(rng_mod.new(12345))
        for _ = 1, 200 do assert.equal(a:int(1, 1000), b:int(1, 1000)) end
    end)

    it("matches the reference algorithm (regression values)", function()
        local r = assert(rng_mod.new(42))
        for _, expected in ipairs(FUNCTION_42) do
            assert.equal(expected, r:step())
        end
    end)

    it("normalizes seed 0 into the valid state range", function()
        local r = assert(rng_mod.new(0))
        assert.equal(16807, r:step())
    end)

    it("reduces oversized seeds deterministically", function()
        local a = assert(rng_mod.new(2147483646 + 42))
        local b = assert(rng_mod.new(42))
        assert.equal(b:step(), a:step())
    end)

    it("rejects bad seeds", function()
        assert.is_nil((rng_mod.new(-1)))
        assert.is_nil((rng_mod.new(1.5)))
        assert.is_nil((rng_mod.new("7")))
    end)

    it("draws in range, hits every face, and is reproducible", function()
        local r = assert(rng_mod.new(20261206))
        local rolls = {}
        for i = 1, 8 do rolls[i] = r:int(1, 6) end
        assert.same(FUNCTION_DIE_SEED, rolls)

        local seen = {}
        for _ = 1, 2000 do
            local v = r:int(1, 6)
            assert.True(v >= 1 and v <= 6)
            seen[v] = true
        end
        for face = 1, 6 do assert.is_true(seen[face], "face " .. face .. " never drawn") end
    end)

    it("supports degenerate and negative ranges", function()
        local r = assert(rng_mod.new(7))
        for _ = 1, 50 do assert.equal(5, r:int(5, 5)) end
        for _ = 1, 50 do
            local v = r:int(-3, 3)
            assert.True(v >= -3 and v <= 3)
        end
    end)

    it("rejects bad ranges", function()
        local r = assert(rng_mod.new(7))
        assert.has_error(function() r:int(5, 4) end)
        assert.has_error(function() r:int(1, 2.5) end)
        assert.has_error(function() r:int("1", 6) end)
        assert.has_error(function() r:int(1, 2147483647 + 1) end)
    end)

    it("shuffles without losing or inventing elements, deterministically", function()
        local a = assert(rng_mod.new(99))
        local b = assert(rng_mod.new(99))
        local deck_a, deck_b = { "a", "b", "c", "d", "e" }, { "a", "b", "c", "d", "e" }
        a:shuffle(deck_a)
        b:shuffle(deck_b)
        assert.same(deck_a, deck_b)
        local sorted = {}
        for _, v in ipairs(deck_a) do sorted[#sorted + 1] = v end
        table.sort(sorted)
        assert.same({ "a", "b", "c", "d", "e" }, sorted)
    end)

    it("round-trips through serialize/restore and continues the sequence", function()
        local r = assert(rng_mod.new(4242))
        for _ = 1, 10 do r:int(1, 100) end
        local snapshot = r:serialize()
        local copy = assert(rng_mod.restore(snapshot))
        for _ = 1, 100 do assert.equal(r:int(1, 999), copy:int(1, 999)) end
    end)

    it("rejects malformed rng data", function()
        assert.is_nil((rng_mod.restore(nil)))
        assert.is_nil((rng_mod.restore({})))
        assert.is_nil((rng_mod.restore({ rng = 0 })))
        assert.is_nil((rng_mod.restore({ rng = 2147483647 })))
        assert.is_nil((rng_mod.restore({ rng = 1.5 })))
    end)
end)
