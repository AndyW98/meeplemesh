-- Unit tests for sdk/ui/seats.lua (pure Lua; no TTS stubs needed).

local seats = require("sdk.ui.seats")
local host_config = require("sdk.ui.host_config")

describe("sdk.ui.seats", function()
    it("defaults to the ten TTS seat colours, without Grey and Black", function()
        local list = seats.normalize_seat_list(nil)
        assert.same(seats.DEFAULT_SEATS, list)
        assert.equal(10, #list)
        list[1] = "changed"
        assert.equal("White", seats.DEFAULT_SEATS[1]) -- a copy is returned
    end)

    it("accepts an adapter seat list and rejects bad ones", function()
        assert.same({ "Red", "Blue" }, seats.normalize_seat_list({ "Red", "Blue" }, seats.DEFAULT_SEATS))
        local cases = {
            { {}, "non-empty" }, { "Red", "non-empty" }, { { "Red", "Red" }, "twice" },
            { { "Red", "" }, "no name" }, { { "Grey" }, "spectator" }, { { "Black" }, "game master" },
        }
        for _, case in ipairs(cases) do
            local list, err = seats.normalize_seat_list(case[1])
            assert.is_nil(list)
            assert.truthy(err:find(case[2], 1, true), err)
        end
        local list, err = seats.normalize_seat_list({ "North" }, seats.DEFAULT_SEATS)
        assert.is_nil(list)
        assert.truthy(err:find("not supported"))
        assert.same({ "North" }, seats.normalize_seat_list({ "North" }))
    end)

    it("computes occupancy from players, ignoring non-seats and an excluded colour", function()
        local players = {
            { color = "Red", name = "Ann" }, { color = "Grey", name = "Spec" }, { color = "Black", name = "GM" },
            { color = "Blue", name = "" }, { color = "Teal", name = "Tom" }, "garbage",
        }
        assert.same({ Red = "Ann", Blue = "Blue" }, seats.occupancy(players, { "Red", "Blue", "Green" }))
        assert.same({ Red = "Ann", Blue = "Blue", Teal = "Tom" },
            seats.occupancy(players, seats.DEFAULT_SEATS))
        assert.same({ Blue = "Blue" }, seats.occupancy(players, { "Red", "Blue" }, "Red"))
        assert.same({}, seats.occupancy(nil, { "Red" }))
    end)

    it("adds missing seats (Human if seated, else Empty) and keeps existing ones", function()
        local config = host_config.defaults()
        config.seats.Red = { kind = "ai", model = "m", budget = "high" }
        local added = seats.ensure(config, { "Red", "Blue", "Green" }, { Blue = "Bob", Red = "Ann" })
        assert.same({ "Blue", "Green" }, added)
        assert.equal("ai", config.seats.Red.kind) -- never rewritten, even with a player there
        assert.equal("human", config.seats.Blue.kind)
        assert.equal("empty", config.seats.Green.kind)
        -- seats dropped from the list keep their assignment for later
        seats.ensure(config, { "Blue" }, {})
        assert.equal("ai", config.seats.Red.kind)
    end)

    it("joining, leaving and switching colour never corrupt assignments", function()
        local config = host_config.defaults()
        local list = { "Red", "Blue", "Green" }
        local players = { { color = "Red", name = "Ann" } }
        seats.ensure(config, list, seats.occupancy(players, list))
        config.seats.Blue.kind = "ai"
        config.seats.Blue.model = "m"
        local before = host_config.to_saved(config)
        -- Ann switches Red -> Green, Bob joins Blue (an AI seat), Bob leaves.
        local steps = {
            { { color = "Green", name = "Ann" } },
            { { color = "Green", name = "Ann" }, { color = "Blue", name = "Bob" } },
            { { color = "Green", name = "Ann" } },
            {},
        }
        for _, step in ipairs(steps) do
            seats.ensure(config, list, seats.occupancy(step, list))
            assert.same(before, host_config.to_saved(config))
        end
        -- While Bob sat at Blue, validation reported the conflict instead.
        local occupied = seats.occupancy(steps[2], list)
        assert.truthy(host_config.validate_seat(config.seats.Blue, occupied.Blue).kind)
        assert.is_false((host_config.can_start(config, list, occupied)))
        -- Once Bob has left, the (unchanged) assignment can start again.
        assert.is_true((host_config.can_start(config, list, seats.occupancy(steps[3], list))))
    end)

    it("describes seats with conflicts and warnings", function()
        local ai = host_config.default_seat("ai")
        local human = host_config.default_seat("human")
        local empty = host_config.default_seat("empty")
        assert.same({ "AI", "ok" }, { seats.describe(ai, nil) })
        local text, level = seats.describe(ai, "Bob")
        assert.equal("error", level)
        assert.truthy(text:find("Bob"))
        assert.same({ "Seated: Ann", "ok" }, { seats.describe(human, "Ann") })
        assert.same({ "Waiting for a player", "warning" }, { seats.describe(human, nil) })
        assert.same({ "", "ok" }, { seats.describe(empty, nil) })
        assert.equal("warning", select(2, seats.describe(empty, "Ann")))
        assert.same({ "", "ok" }, { seats.describe(nil, nil) })
    end)
end)
