-- MOCK: command-line runner for the headless generic-mode harness (issues #16, #17, #66).
--
--   lua5.2 tests/harness/run_generic.lua [--seed N] [--rounds N] [--mistakes PCT] [--object-every N] [--save-load-at R]
--       [--talk-every N]   (#93/#18/#19: a round where both AI seats talk privately, a player speaks to Red)
--
-- Run from the repository root (make harness does). Plays rounds of two AI
-- seats on the SYNTHETIC fake table (tests/fixtures/fake_table.lua, never a
-- real census) through mod/controller.lua with mocked TTS globals and a
-- scripted, seeded model (tests/harness/generic.lua), twice with the same
-- seed, and fails (exit 1) unless every round hands the turn back, every
-- objected move is restored by the host's revert, nothing hidden leaks into
-- chat, prompts or the save, and both runs give the same chat transcript and
-- final table.

package.path = "./?.lua;./tests/stubs/?.lua;" .. package.path

local harness = require("tests.harness.generic")

local options = { seed = 1, rounds = 6, mistakes = 15, object_every = 3, save_load_at = 4 }
local names = { ["--seed"] = "seed", ["--rounds"] = "rounds", ["--mistakes"] = "mistakes",
    ["--object-every"] = "object_every", ["--save-load-at"] = "save_load_at", ["--talk-every"] = "talk_every" }
local i = 1
while i <= #arg do
    local name, value = names[arg[i]], tonumber(arg[i + 1])
    if not name or not value then
        io.stderr:write("usage: run_generic.lua [--seed N] [--rounds N] [--mistakes PCT] [--object-every N] "
            .. "[--save-load-at R] [--talk-every N]\n")
        os.exit(2)
    end
    options[name] = value
    i = i + 2
end

local valid, why = pcall(harness.check_schedule, options)
if not valid then
    io.stderr:write(tostring(why) .. "\n")
    os.exit(2)
end

local first = harness.play(options)
local second = harness.play(options)

local function same(a, b)
    if #a ~= #b then return false end
    for k = 1, #a do if a[k] ~= b[k] then return false end end
    return true
end

local function same_map(a, b)
    for k, v in pairs(a) do if b[k] ~= v then return false end end
    for k in pairs(b) do if a[k] == nil then return false end end
    return true
end

local failures = 0
local tally = { actions = 0, objected = 0 }
for r, round in ipairs(first.rounds) do
    local again = second.rounds[r]
    local ok = round.ok and again and again.ok and again.actions == round.actions
    if not ok then failures = failures + 1 end
    tally.actions = tally.actions + round.actions
    if round.objected then tally.objected = tally.objected + 1 end
    local notes = {}
    if round.objected then notes[#notes + 1] = round.reverted and "objected+reverted" or "objected" end
    if round.reloaded then notes[#notes + 1] = "asked+save/load" end
    if round.talked then notes[#notes + 1] = "talked privately" end
    io.write(string.format("generic harness (mocked TTS, fake table, scripted model): round %d: %d AI moves%s%s\n",
        r, round.actions, #notes > 0 and (" (" .. table.concat(notes, ", ") .. ")") or "",
        ok and "" or ("  <-- FAILED: " .. table.concat(round.problems, "; "))))
end
local deterministic = same(first.transcript, second.transcript) and same_map(first.final, second.final)
local leaks = first.leaks + second.leaks
io.write(string.format("generic harness (mocked TTS, fake table, scripted model): seed %d, %d rounds: %d AI moves, "
    .. "%d objections reverted, %d model requests, %d scripted mistakes, %d save/load cycles; leaks: %d; "
    .. "deterministic: %s\n", options.seed, #first.rounds, tally.actions, tally.objected, first.requests,
    first.mistakes, first.reloads, leaks, deterministic and "yes" or "NO"))
if failures > 0 or leaks > 0 or not deterministic or #first.rounds ~= options.rounds then os.exit(1) end
