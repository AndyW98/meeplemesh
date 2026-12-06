-- MOCK: fake game adapter for agent-queue and isolation tests. Not a real game.
--
-- Implements the conceptual adapter contract from docs/ARCHITECTURE.md that
-- the queue uses: observe(seat), legalActions(seat), validate(seat, action,
-- revision), apply(action). Each seat holds private fields (a secret word and
-- a hand) that only observe(seat) for that same seat reveals. The secrets are
-- built at runtime from a per-instance token so they are unique strings that
-- a leak test can search for.
--
--   local fake = require("tests.fixtures.fake_adapter")
--   local adapter = fake.new({ seats = { "Red", "Blue" }, revision = rev })
--   adapter.secret("Red")       -- the string that must never reach Blue
--   adapter.applied             -- list of applied action envelopes
--
-- Game: players take turns in seat order; legal actions are
-- { action = "play", target = n } for each free slot 1..slots, plus "pass".

local M = { MOCK = true }

local instances = 0

function M.new(options)
    options = options or {}
    instances = instances + 1
    local seats = options.seats or { "Red", "Blue" }
    local slots = options.slots or 5
    local rev = options.revision
    local token = string.format("T%04dZ", instances)

    local state = { turn = 1, board = {}, seats = {} }
    for i, seat in ipairs(seats) do
        state.seats[seat] = {
            secret = "SECRET-" .. seat .. "-" .. token,
            hand = { "card-" .. seat .. "-" .. token .. "-a", "card-" .. seat .. "-" .. token .. "-b" },
            index = i,
        }
    end

    local adapter = { applied = {}, calls = { observe = {}, legalActions = {}, validate = 0, apply = 0 } }

    function adapter.secret(seat) return state.seats[seat].secret end
    function adapter.private_strings(seat)
        local p = state.seats[seat]
        return { p.secret, p.hand[1], p.hand[2] }
    end
    function adapter.to_move() return seats[state.turn] end
    function adapter.board() return state.board end
    -- Test hook (not part of the contract): change the state out of band.
    function adapter.external_change()
        state.board[#state.board + 1] = "x"
        if rev then rev:bump() end
    end

    local function free_slots()
        local taken, out = {}, {}
        for _, a in ipairs(adapter.applied) do
            if a.params.action == "play" then taken[a.params.target] = true end
        end
        for i = 1, slots do if not taken[i] then out[#out + 1] = i end end
        return out
    end

    function adapter.observe(seat)
        adapter.calls.observe[#adapter.calls.observe + 1] = seat
        local me = state.seats[seat]
        local others = {}
        for _, s in ipairs(seats) do
            if s ~= seat then others[#others + 1] = { seat = s, hand_size = #state.seats[s].hand } end
        end
        return {
            public = { to_move = seats[state.turn], free = free_slots(), opponents = others },
            you = { seat = seat, secret = me.secret, hand = { me.hand[1], me.hand[2] } },
        }
    end

    function adapter.legalActions(seat)
        adapter.calls.legalActions[#adapter.calls.legalActions + 1] = seat
        if seats[state.turn] ~= seat then return {} end
        local out = { { action = "pass" } }
        for _, n in ipairs(free_slots()) do out[#out + 1] = { action = "play", target = n } end
        return out
    end

    function adapter.validate(seat, action, revision)
        adapter.calls.validate = adapter.calls.validate + 1
        if rev and revision ~= rev:get() then return false, "stale revision" end
        if action.actor ~= seat or seats[state.turn] ~= seat then return false, "not your turn" end
        local p = action.params
        if p.action == "pass" then return true end
        if p.action ~= "play" then return false, "unknown action" end
        for _, n in ipairs(free_slots()) do
            if n == p.target then return true end
        end
        -- Feedback may mention the seat's OWN private data; it must reach only this seat.
        return false, "slot " .. tostring(p.target) .. " is taken (you hold " .. state.seats[seat].hand[1] .. ")"
    end

    function adapter.apply(action)
        adapter.calls.apply = adapter.calls.apply + 1
        adapter.applied[#adapter.applied + 1] = action
        state.turn = state.turn % #seats + 1
        return true
    end

    return adapter
end

return M
