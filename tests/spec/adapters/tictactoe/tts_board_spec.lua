-- Unit tests for adapters/tictactoe/tts_board.lua (mocked: TTS objects from
-- tests/harness/tts_world.lua, Wait from tests/stubs/tts.lua).

local tts = require("tts")
local tts_world = require("tests.harness.tts_world")
local ttt = require("adapters.tictactoe.adapter")
local layout = require("adapters.tictactoe.board")
local tts_board = require("adapters.tictactoe.tts_board")
local registry_mod = require("sdk.board.registry")
local suppress_mod = require("sdk.board.suppress")

describe("adapters/tictactoe/tts_board (mocked)", function()
    local env, world, game, reg, guard, board

    local function api()
        return { spawn = function(p) return spawnObject(p) end, get = getObjectFromGUID, all = getAllObjects }
    end

    before_each(function()
        env = tts.install()
        world = tts_world.install(env)
        game = assert(ttt.new())
        reg = assert(registry_mod.new())
        guard = assert(suppress_mod.new({ clock = function() return env.wait.now end }))
        board = tts_board.new({ game = game, registry = reg, guard = guard, api = api() })
    end)

    after_each(function()
        world:uninstall()
        tts.uninstall()
    end)

    it("does nothing outside TTS (no api)", function()
        local offline = tts_board.new({ game = game, registry = reg, guard = guard })
        assert.is_nil(offline:sync())
    end)

    it("spawns once, binds pieces when the spawn callback gives the GUID, and does not double-spawn", function()
        board:sync()
        board:sync() -- callbacks still outstanding: no second spawn
        assert.equal(18, world.spawned)
        assert.equal(0, reg:count())
        env.wait:advance(0)
        assert.equal(9, reg:count())
        local x1 = world:by_memo("mm_ttt:x1")
        assert.equal("x1", reg:entity_for(x1.guid))
        assert.equal("X", x1.name)
        board:sync()
        assert.equal(18, world.spawned)
    end)

    it("moves pieces to the state inside the suppression guard", function()
        board:sync()
        env.wait:advance(0)
        local seat = game.seat_of("X")
        assert.is_true((game.apply({ actor = seat, params = { cell = 7 }, expected_revision = game.revision() })))
        local x1 = world:by_memo("mm_ttt:x1")
        board:sync()
        assert.equal(layout.cell_position(7).x, x1.position.x)
        assert.is_true(guard:is_suppressed(x1.guid))
        env.wait:advance(10)
        assert.is_false(guard:is_suppressed(x1.guid))
    end)

    it("reverts a piece to its state position, and respawns it when it is gone", function()
        board:sync()
        env.wait:advance(0)
        local x2 = world:by_memo("mm_ttt:x2")
        world:drop("Red", x2.guid, 0, 0) -- no handler installed: just moves it
        assert.is_true(board:revert(x2.guid, "x2", "test"))
        assert.same(layout.home_position("x2").x, x2.position.x)
        x2.destruct()
        assert.is_false(board:revert(x2.guid, "x2", "test"))
        assert.equal(19, world.spawned)
        assert.is_false(board:revert("nope", "cell1", "not a piece"))
    end)

    describe("upright check (#104)", function()
        local function with_timer()
            return tts_board.new({ game = game, registry = reg, guard = guard, api = {
                spawn = function(p) return spawnObject(p) end, get = getObjectFromGUID, all = getAllObjects,
                after = function(fn, seconds) Wait.time(fn, seconds) end,
            } })
        end

        it("tells a tipped piece from one turned on the spot", function()
            assert.is_false(tts_board.is_tipped({ x = 0, y = 0, z = 0 }))
            assert.is_false(tts_board.is_tipped({ x = 359, y = 135, z = 2 }))
            assert.is_true(tts_board.is_tipped({ x = 90, y = 0, z = 0 }))
            assert.is_true(tts_board.is_tipped({ x = 0, y = 0, z = 271 }))
            assert.is_false(tts_board.is_tipped(nil))
        end)

        it("stands a pawn up in its home slot after spawning and after a reset", function()
            board = with_timer()
            board:sync()
            env.wait:advance(0) -- spawn callbacks: pieces bound
            local o3 = world:by_memo("mm_ttt:o3")
            o3.rotation = { x = 88, y = 0, z = 0 } -- MOCK: fell over while settling
            o3.position = { x = o3.position.x + 0.4, y = 1.0, z = o3.position.z }
            env.wait:advance(tts_board.SETTLE_SECONDS)
            assert.same({ x = 0, y = 0, z = 0 }, o3.rotation)
            assert.same(layout.home_position("o3"), o3.position)
            assert.is_true(guard:is_suppressed(o3.guid))
            -- New game moves pieces home: the check runs again
            local seat = game.seat_of("O")
            game.apply({ actor = game.seat_of("X"), params = { cell = 1 }, expected_revision = game.revision() })
            game.apply({ actor = seat, params = { cell = 5 }, expected_revision = game.revision() })
            board:sync()
            local o1 = world:by_memo("mm_ttt:o1")
            o1.rotation = { x = 0, y = 0, z = 95 }
            env.wait:advance(tts_board.SETTLE_SECONDS)
            assert.same({ x = 0, y = 0, z = 0 }, o1.rotation)
            assert.same(layout.target_position("o1", game.piece_cell("o1")), o1.position)
        end)

        it("gives up after a few tries on a piece that keeps falling, and does nothing without a timer", function()
            board = with_timer()
            board:sync()
            env.wait:advance(0)
            local o2 = world:by_memo("mm_ttt:o2")
            local moves = o2.moves
            for _ = 1, 6 do
                o2.rotation = { x = 90, y = 0, z = 0 }
                env.wait:advance(tts_board.SETTLE_SECONDS)
            end
            assert.equal(1 + tts_board.SETTLE_TRIES, o2.moves - moves)
            local o4 = world:by_memo("mm_ttt:o4")
            o2.rotation = { x = 0, y = 0, z = 0 }
            o4.rotation, o4.held_by_color = { x = 90, y = 0, z = 0 }, "Blue"
            assert.equal(0, board:settle()) -- never taken out of a player's hand
            local plain = tts_board.new({ game = game, registry = reg, guard = guard, api = api() })
            assert.is_false(plain:schedule_settle())
        end)
    end)

    it("rebinds pieces by memo after GUIDs change, and stops after dispose", function()
        board:sync()
        env.wait:advance(0)
        world:reassign_guids()
        board:sync()
        local o2 = world:by_memo("mm_ttt:o2")
        assert.equal("o2", reg:entity_for(o2.guid))
        assert.equal(9, reg:count())
        board:dispose()
        o2.destruct()
        assert.is_nil(board:sync())
        assert.equal(18, world.spawned)
    end)
end)
