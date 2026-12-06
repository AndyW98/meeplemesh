-- Seeded random faults (issue #12): complete AI vs AI games through the real
-- mod/global.lua while 40% of model requests fail in a random way
-- (tests/harness/faults.lua CHAOS_KINDS). Mocked: TTS globals, no network.
local harness = require("tests.harness.tictactoe")
local faults = require("tests.harness.faults")

local function run(seed)
    local model = faults.model({ seed = seed, chaos = 40 })
    local report = harness.play({ seed = seed, games = 4, model = model, save_load_at = 3, max_steps = 800 })
    return report, model
end

describe("fault injection: seeded chaos (mocked)", function()
    it("every game still ends with a result and the table matches the state", function()
        local report, model = run(21)
        local kinds = {}
        for _, k in ipairs(model.log) do kinds[k] = true end
        assert.is_true(model.mistakes_made > 10)
        assert.is_true(kinds["http 401"] or kinds["http 403"] or false)
        for i, g in ipairs(report.games) do
            assert.truthy(g.status == "won" or g.status == "draw", "game " .. i .. ": " .. g.status)
            assert.is_true(g.table_matches, "game " .. i)
        end
    end)

    it("is deterministic for a seed", function()
        local a, ma = run(8)
        local b, mb = run(8)
        assert.same(ma.log, mb.log)
        for i, g in ipairs(a.games) do
            assert.same({ g.status, g.winner, g.moves }, { b.games[i].status, b.games[i].winner, b.games[i].moves })
        end
    end)
end)
