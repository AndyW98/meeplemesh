-- sdk/state/rng.lua: seeded, deterministic random number generator (issue #6).
--
--   local rng_mod = require("sdk.state.rng")
--   local rng = assert(rng_mod.new(20261206))
--   rng:int(1, 6)          -- uniform integer, inclusive (a die)
--   rng:shuffle(deck)      -- Fisher-Yates, in place
--   rng:serialize()        -- { rng = <counter> } for snapshots
--   rng_mod.restore(data)  -- continue the exact same sequence after a restore
--
-- Why not math.random: TTS runs MoonSharp, whose math functions wrap .NET
-- implementations; the produced stream is not the reference Lua 5.2 stream
-- and seeding is not guaranteed to port (audit LUA-1, LUA-8). Chance must be
-- reproducible from a recorded seed (docs/TESTING.md: "deterministic seeded
-- chance"), so this module is a plain MINSTD linear congruential generator
-- (x = 16807 * x mod (2^31 - 1)) in pure integer arithmetic. All products
-- stay below 2^53, so the stream is bit-identical on Lua 5.2 and MoonSharp
-- (both use IEEE-754 doubles) for any seed in range.
--
-- Bounded draws use rejection sampling, so every value in [lo, hi] is
-- equally likely (no modulo bias). The generator state is a single integer,
-- so it serializes trivially and restores exactly.

local M = {}

local MODULUS = 2147483647 -- 2^31 - 1, Mersenne prime
local MULTIPLIER = 16807   -- 16807 * (2^31 - 2) < 2^53: exact in doubles

local Rng = {}
Rng.__index = Rng

local function normalize(seed)
    if seed == nil then seed = 0 end
    if type(seed) ~= "number" or seed ~= math.floor(seed) or seed < 0 or seed ~= seed then
        return nil, "seed must be a non-negative integer"
    end
    seed = seed % (MODULUS - 1)
    if seed == 0 then seed = 1 end -- MINSTD never leaves 0; keep the state in [1, MODULUS-1]
    return seed
end

--- New generator. Returns (rng) or (nil, reason).
function M.new(seed)
    local state, err = normalize(seed)
    if not state then return nil, err end
    return setmetatable({ state = state }, Rng)
end

local function is_int(value)
    return type(value) == "number" and value == math.floor(value)
end

--- One raw step; returns the new state (never 0).
function Rng:step()
    self.state = (MULTIPLIER * self.state) % MODULUS
    return self.state
end

--- Uniform integer in [lo, hi] (inclusive). Raises on a bad range
-- (a programming error, not model input).
function Rng:int(lo, hi)
    if not is_int(lo) or not is_int(hi) then error("rng:int needs integer bounds", 2) end
    local range = hi - lo + 1
    if range < 1 then error("rng:int: empty range", 2) end
    if range > MODULUS - 1 then error("rng:int: range too large", 2) end
    -- Reject the tail so every accepted value maps to a uniform residue.
    local cutoff = (MODULUS - 1) - ((MODULUS - 1) % range)
    repeat
        local v = self:step()
        if v <= cutoff then return lo + (v - 1) % range end
    until false
end

--- Fisher-Yates shuffle, in place. Returns the same list.
function Rng:shuffle(list)
    if type(list) ~= "table" then error("rng:shuffle needs a table", 2) end
    for i = #list, 2, -1 do
        local j = self:int(1, i)
        list[i], list[j] = list[j], list[i]
    end
    return list
end

function Rng:serialize()
    return { rng = self.state }
end

--- Rebuild a generator that continues the exact same sequence.
-- Returns (rng) or (nil, reason).
function M.restore(data)
    if type(data) ~= "table" or not is_int(data.rng) or data.rng < 1 or data.rng > MODULUS - 1 then
        return nil, "invalid rng data"
    end
    return setmetatable({ state = data.rng }, Rng)
end

return M
