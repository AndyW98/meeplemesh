-- MOCK: command-line runner for the headless tic-tac-toe harness (issue #10).
--
--   lua5.2 tests/harness/run_tictactoe.lua [--seed N] [--games N] [--mistakes PCT] [--save-load-at MOVES]
--
-- Run from the repository root (make harness does). Plays complete AI vs AI
-- games through mod/global.lua with mocked TTS globals and a scripted,
-- seeded model (tests/harness/tictactoe.lua), twice with the same seed, and
-- fails (exit 1) unless every game reaches a result, the table matches the
-- state after every game and both runs give the same results.

package.path = "./?.lua;./tests/stubs/?.lua;" .. package.path

local harness = require("tests.harness.tictactoe")

local options = { seed = 1, games = 10, mistakes = 15, save_load_at = 4 }
local i = 1
while i <= #arg do
    local name, value = arg[i], tonumber(arg[i + 1])
    if not value then
        io.stderr:write("usage: run_tictactoe.lua [--seed N] [--games N] [--mistakes PCT] [--save-load-at MOVES]\n")
        os.exit(2)
    end
    if name == "--seed" then options.seed = value
    elseif name == "--games" then options.games = value
    elseif name == "--mistakes" then options.mistakes = value
    elseif name == "--save-load-at" then options.save_load_at = value
    else
        io.stderr:write("unknown option " .. name .. "\n")
        os.exit(2)
    end
    i = i + 2
end

local first = harness.play(options)
local second = harness.play(options)

local failures = 0
local tally = { X = 0, O = 0, draw = 0 }
for g, game in ipairs(first.games) do
    local again = second.games[g]
    local ok = (game.status == "won" or game.status == "draw") and game.table_matches
        and again and again.status == game.status and again.winner == game.winner and again.moves == game.moves
    if game.status == "draw" then tally.draw = tally.draw + 1 elseif game.winner then tally[game.winner] = tally[game.winner] + 1 end
    if not ok then failures = failures + 1 end
    io.write(string.format("harness (mocked TTS, scripted model): game %d: %s%s in %d moves%s\n", g, game.status,
        game.winner and (" " .. game.winner) or "", game.moves, ok and "" or "  <-- FAILED"))
end
io.write(string.format("harness (mocked TTS, scripted model): seed %d, %d games: X %d, O %d, draws %d; "
    .. "%d model requests, %d scripted mistakes, %d save/load cycles; deterministic: %s\n",
    options.seed, #first.games, tally.X, tally.O, tally.draw, first.requests, first.mistakes, first.reloads,
    failures == 0 and "yes" or "NO"))
if failures > 0 or #first.games ~= options.games then os.exit(1) end
