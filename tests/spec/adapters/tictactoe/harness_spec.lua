-- Headless AI vs AI games (mocked: TTS globals from tests/stubs and
-- tests/harness/tts_world.lua, a scripted seeded model as the provider
-- transport). Drives the real mod/global.lua wiring end to end.

local harness = require("tests.harness.tictactoe")

local function results(report)
    local out = {}
    for i, g in ipairs(report.games) do out[i] = { g.status, g.winner or "-", g.moves } end
    return out
end

describe("tic-tac-toe headless harness (mocked)", function()
    it("plays complete AI vs AI games to a result, with the table matching the state", function()
        local report = harness.play({ seed = 11, games = 6 })
        assert.equal(6, #report.games)
        for i, g in ipairs(report.games) do
            assert.truthy(g.status == "won" or g.status == "draw", "game " .. i .. " ended " .. g.status)
            assert.is_true(g.table_matches, "game " .. i .. ": table and state differ")
            assert.truthy(g.moves >= 5 and g.moves <= 9)
            if g.status == "draw" then assert.equal(9, g.moves) end
            assert.truthy(g.status_text:find("^Game " .. i .. ": "), g.status_text)
        end
        assert.equal(report.requests, report.answers) -- nothing in flight is lost without a reload
    end)

    it("is deterministic for a seed", function()
        local a = harness.play({ seed = 5, games = 4, mistakes = 20 })
        local b = harness.play({ seed = 5, games = 4, mistakes = 20 })
        assert.same(results(a), results(b))
        assert.equal(a.requests, b.requests)
    end)

    it("survives invalid model answers: retries with feedback, then the host's Retry", function()
        local report = harness.play({ seed = 3, games = 3, mistakes = 60 })
        assert.is_true(report.mistakes > 10)
        for _, g in ipairs(report.games) do
            assert.truthy(g.status == "won" or g.status == "draw")
            assert.is_true(g.table_matches)
        end
    end)

    it("saves and loads mid-game: in-flight requests are dropped and play continues", function()
        local report = harness.play({ seed = 7, games = 4, save_load_at = 3 })
        assert.equal(4, report.reloads)
        assert.is_true(report.requests > report.answers) -- the reply in flight at each load never landed
        for _, g in ipairs(report.games) do
            assert.truthy(g.status == "won" or g.status == "draw")
            assert.is_true(g.table_matches)
        end
    end)
end)
