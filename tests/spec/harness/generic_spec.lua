-- MOCK: regression tests for the headless generic-mode harness itself
-- (tests/harness/generic.lua): scenario scheduling (#106) and host recovery of
-- every blocked seat at high fault rates (#107). Mocked TTS, fake table,
-- scripted model; nothing here is a real game or a real model.

local harness = require("tests.harness.generic")

local function failed_rounds(report)
    local out = {}
    for _, round in ipairs(report.rounds) do
        if not round.ok then out[#out + 1] = round.n .. ": " .. table.concat(round.problems, "; ") end
    end
    return out
end

describe("generic harness schedule (#106)", function()
    it("rejects a save/load round that is also an objection round, with a clear message", function()
        local ok, why = pcall(harness.check_schedule,
            { seed = 2, rounds = 10, mistakes = 0, object_every = 2, save_load_at = 4 })
        assert.is_false(ok)
        assert.matches("round 4 is both an objection round", why, 1, true)
        assert.has_error(function()
            harness.play({ seed = 2, rounds = 10, mistakes = 0, object_every = 2, save_load_at = 4 })
        end)
    end)

    it("accepts schedules that do not collide, or whose reload is outside the rounds played", function()
        assert.has_no.errors(function()
            harness.check_schedule({ rounds = 10, object_every = 2, save_load_at = 5 })
            harness.check_schedule({ rounds = 3, object_every = 2, save_load_at = 4 })
            harness.check_schedule({ rounds = 6, save_load_at = 4 })
            harness.check_schedule({ rounds = 6, object_every = 3 })
        end)
    end)

    it("keeps the objection and reload checks separately (seed 2, reload moved to round 5)", function()
        local report = harness.play({ seed = 2, rounds = 6, mistakes = 0, object_every = 2, save_load_at = 5 })
        assert.same({}, failed_rounds(report))
        assert.is_true(report.rounds[4].objected and report.rounds[4].reverted)
        assert.is_true(report.rounds[5].reloaded and report.rounds[5].asked)
    end)
end)

describe("generic harness host recovery (#107)", function()
    it("hands the turn back to White when a second seat is blocked after Next seat (seed 1, 70% errors)", function()
        local report = harness.play({ seed = 1, rounds = 7, mistakes = 70, object_every = 2, save_load_at = 5 })
        assert.same({}, failed_rounds(report))
        local recovered = 0
        for _, round in ipairs(report.rounds) do recovered = recovered + (round.recoveries or 0) end
        assert.is_true(recovered >= 2, "expected several host recoveries, got " .. recovered)
        assert.equal(0, report.leaks)
    end)
end)
