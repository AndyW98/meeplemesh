-- Unit tests for adapters/tictactoe/adapter.lua: the adapter contract on top
-- of sdk/state (pure Lua, no TTS involved).

local ttt = require("adapters.tictactoe.adapter")
local layout = require("adapters.tictactoe.board")
local schema = require("sdk.providers.schema")
local observation = require("sdk.security.observation")
local reconcile_mod = require("sdk.board.reconcile")
local registry_mod = require("sdk.board.registry")
local suppress_mod = require("sdk.board.suppress")
local adjudicate_mod = require("sdk.board.adjudicate")

local X, O = "White", "Red"

local function action(seat, cell, game, extra)
    local a = { id = "t" .. cell, actor = seat, params = { cell = cell },
        expected_revision = game.revision(), idempotency_key = seat .. ":" .. cell .. ":r" .. game.revision() }
    for k, v in pairs(extra or {}) do a[k] = v end
    return a
end

-- Play cells in order, alternating X and O; every move must succeed.
local function play(game, cells)
    for i, cell in ipairs(cells) do
        local seat = (i % 2 == 1) and X or O
        local ok, why = game.apply(action(seat, cell, game))
        assert(ok, "move " .. i .. " (cell " .. cell .. ") failed: " .. tostring(why))
    end
end

-- Everything that must not change on a rejected action.
local function fingerprint(game)
    return { revision = game.revision(), board = game.board(), victory = game.victory(),
        events = game.state():log():count() }
end

describe("adapters/tictactoe adapter", function()
    local game

    before_each(function()
        game = assert(ttt.new({ seats = { X = X, O = O } }))
    end)

    describe("setup", function()
        it("starts with an empty board, X to move, through one setup transaction", function()
            assert.equal(1, game.revision())
            assert.same({ "", "", "", "", "", "", "", "", "" }, game.board())
            assert.same({ status = "playing" }, game.victory())
            assert.same({ X, O }, game.seat_list())
            assert.equal("X", game.mark_of(X))
            assert.equal(O, game.seat_of("O"))
            assert.equal("Game 1: X to move (White)", game.status_text())
        end)

        it("refuses bad seat maps", function()
            assert.is_nil((ttt.new({ seats = { X = "White", O = "White" } })))
            assert.is_nil((ttt.new({ seats = { X = "White" } })))
            assert.is_nil((ttt.new({ seats = { X = "bad seat!", O = "Red" } })))
        end)
    end)

    describe("observe and legalActions", function()
        it("shows the public board and only the seat's own mark", function()
            play(game, { 5 })
            local view = game.observe(O)
            assert.equal("O", view.you)
            assert.equal("O", view.to_move)
            assert.same({ ". . .", ". X .", ". . ." }, view.board)
            assert.equal("X", view.cells[5])
            assert.equal("spectator", game.observe("Blue").you)
            assert.is_not_nil(observation.plain_copy(view)) -- plain, prompt-safe data
        end)

        it("lists one place action per empty cell, only on the seat's turn", function()
            assert.equal(9, #game.legalActions(X))
            assert.same({}, game.legalActions(O))
            play(game, { 1, 2 })
            local legal = game.legalActions(X)
            assert.equal(7, #legal)
            for _, a in ipairs(legal) do
                assert.equal("place", a.type)
                assert.is_true(a.cell >= 3)
            end
            assert.same({}, game.legalActions("Blue"))
        end)

        it("gives agents a schema and prompt that build a valid request", function()
            require("tts").install() -- MOCK JSON for the prompt builder
            finally(function() require("tts").uninstall() end)
            assert.is_true(schema.validate(ttt.ACTION_SCHEMA, { cell = 5 }))
            assert.is_false((schema.validate(ttt.ACTION_SCHEMA, { cell = 10 })))
            assert.is_false((schema.validate(ttt.ACTION_SCHEMA, { cell = 2.5 })))
            assert.is_false((schema.validate(ttt.ACTION_SCHEMA, { cell = 5, extra = 1 })))
            assert.is_false((schema.validate(ttt.ACTION_SCHEMA, {})))
            local view = assert(observation.capture(game, X))
            local messages = observation.build_messages(view, { system_prompt = game.system_prompt(X),
                instruction = game.pendingDecisions()[1].instruction })
            assert.truthy(messages[1].content:find("you play X", 1, true))
            assert.truthy(messages[1].content:find("three of their marks", 1, true))
            assert.truthy(messages[2].content:find('Legal actions (JSON): [{"cell":1,"type":"place"}', 1, true))
            assert.is_true(#messages[1].content <= observation.LIMITS.max_text)
        end)
    end)

    describe("turn order and results", function()
        it("alternates X and O and reports the pending decision for the side to move", function()
            assert.same(X, game.pendingDecisions()[1].seat)
            play(game, { 1 })
            assert.same(O, game.pendingDecisions()[1].seat)
            assert.equal("turn", game.pendingDecisions()[1].kind)
            assert.is_true((game.apply(action(O, 2, game))))
            assert.same(X, game.pendingDecisions()[1].seat)
        end)

        for i, line in ipairs(require("adapters.tictactoe.rules").LINES) do
            it("X wins on line " .. i .. " and the game stops", function()
                -- O plays into cells off the line, avoiding an O line first.
                local free = {}
                local on = {}
                for _, c in ipairs(line) do on[c] = true end
                for c = 1, 9 do if not on[c] then free[#free + 1] = c end end
                play(game, { line[1], free[1], line[2], free[2], line[3] })
                local v = game.victory()
                assert.equal("won", v.status)
                assert.equal("X", v.winner)
                assert.equal(X, v.seat)
                assert.same(line, v.line)
                assert.same({}, game.pendingDecisions())
                assert.same({}, game.legalActions(O))
                local ok, why = game.apply(action(O, free[3], game))
                assert.is_false(ok)
                assert.equal("the game is over", why)
            end)
        end

        it("O can win too", function()
            play(game, { 1, 4, 2, 5, 9, 6 })
            assert.same({ status = "won", winner = "O", seat = O, line = { 4, 5, 6 } }, game.victory())
            assert.equal("Game 1: O wins (Red)", game.status_text())
        end)

        it("ends in a draw when the board fills without a line", function()
            play(game, { 1, 2, 3, 5, 4, 6, 8, 7, 9 })
            assert.same({ status = "draw" }, game.victory())
            assert.same({}, game.pendingDecisions())
            assert.equal("Game 1: draw", game.status_text())
        end)

        it("restarts with a new game: board cleared, X to move, game number + 1", function()
            play(game, { 1, 4, 2, 5, 3 })
            local before = game.revision()
            assert.is_true((game.new_game()))
            assert.equal(before + 1, game.revision())
            assert.same({ "", "", "", "", "", "", "", "", "" }, game.board())
            assert.equal(X, game.pendingDecisions()[1].seat)
            assert.equal("Game 2: X to move (White)", game.status_text())
            for _, id in ipairs(layout.all_piece_ids()) do assert.equal(0, game.piece_cell(id)) end
            play(game, { 5 })
            assert.equal("X", game.board()[5])
        end)
    end)

    describe("rejections leave everything unchanged", function()
        local function rejected(a, seat, rev, expected_reason)
            local before = fingerprint(game)
            local ok, why = game.validate(seat, a, rev)
            assert.is_false(ok)
            assert.truthy(tostring(why):find(expected_reason, 1, true), tostring(why))
            local applied, why2 = game.apply(a)
            assert.is_false(applied)
            assert.is_string(why2)
            assert.same(before, fingerprint(game))
        end

        it("rejects a stale revision", function()
            local a = action(X, 1, game)
            play(game, { 5, 6 })
            rejected(a, X, game.revision(), "stale revision")
            -- the revision argument itself is checked as well
            local ok, why = game.validate(X, action(X, 1, game), game.revision() - 1)
            assert.is_false(ok)
            assert.truthy(why:find("stale revision", 1, true))
        end)

        it("rejects a move out of turn", function()
            rejected(action(O, 1, game), O, game.revision(), "not your turn")
        end)

        it("rejects an occupied cell", function()
            play(game, { 5 })
            rejected(action(O, 5, game), O, game.revision(), "already taken")
        end)

        it("rejects bad cells and bad params", function()
            for _, cell in ipairs({ 0, 10, 2.5, "5", -1 }) do
                rejected(action(X, cell, game), X, game.revision(), "whole number from 1 to 9")
            end
            local a = action(X, 1, game)
            a.params = nil
            rejected(a, X, game.revision(), "params must be a table")
            rejected("place 5", X, game.revision(), "action must be a table")
            rejected(action(X, 1, game, { type = "resign" }), X, game.revision(), "unknown action type")
        end)

        it("rejects an actor that is not the seat, and seats that do not play", function()
            rejected(action(O, 1, game), X, game.revision(), "actor does not match")
            rejected(action("Blue", 1, game), "Blue", game.revision(), "does not play")
        end)

        it("rejects a duplicate idempotency key without mutation", function()
            local a = action(X, 1, game)
            assert.is_true((game.apply(a)))
            local before = fingerprint(game)
            local again = action(O, 2, game, { idempotency_key = a.idempotency_key })
            local ok, why = game.apply(again)
            assert.is_false(ok)
            assert.equal("duplicate", why)
            assert.same(before, fingerprint(game))
            -- an exact replay is reported as a duplicate, not just as stale
            assert.same({ false, "duplicate" }, { game.apply(a) })
            assert.same(before, fingerprint(game))
            assert.is_true(game.is_duplicate(a.idempotency_key))
            assert.is_false(game.is_duplicate("never-used"))
            assert.same(before, fingerprint(game)) -- the probe itself changes nothing
        end)

        it("rejects an over-long idempotency key instead of raising", function()
            rejected(action(X, 1, game, { idempotency_key = string.rep("k", 200) }), X, game.revision(),
                "idempotency key")
        end)

        it("rejects physical moves with someone else's piece or a placed piece", function()
            rejected(action(X, 1, game, { params = { cell = 1, piece = "o1" } }), X, game.revision(), "not your piece")
            rejected(action(X, 1, game, { params = { cell = 1, piece = "cell1" } }), X, game.revision(),
                "not a game piece")
            assert.is_true((game.apply(action(X, 1, game, { params = { cell = 1, piece = "x3" } }))))
            assert.equal(1, game.piece_cell("x3"))
            assert.is_true((game.apply(action(O, 2, game))))
            rejected(action(X, 4, game, { params = { cell = 4, piece = "x3" } }), X, game.revision(), "already on the board")
        end)
    end)

    describe("serialize and restore", function()
        it("round-trips a game in progress, including the revision and recent keys", function()
            play(game, { 1, 5, 9 })
            local snap = game.serialize()
            assert.is_not_nil(observation.plain_copy(snap))
            local copy = assert(ttt.restore(snap))
            assert.equal(game.revision(), copy.revision())
            assert.same(game.board(), copy.board())
            assert.same(game.observe(O), copy.observe(O))
            assert.same(game.serialize(), copy.serialize())
            -- the applied keys came along: a replay is still a duplicate
            local last = action(X, 9, game)
            last.idempotency_key = X .. ":9:r3"
            assert.is_true(copy.is_duplicate(last.idempotency_key))
            -- and play continues
            assert.is_true((copy.apply(action(O, 3, copy))))
            assert.equal("O", copy.board()[3])
        end)

        it("restores in place through the contract restore(snapshot)", function()
            play(game, { 1, 2, 3 })
            local snap = game.serialize()
            local other = assert(ttt.new({ seats = { X = X, O = O } }))
            assert.is_true((other.restore(snap)))
            assert.same(game.board(), other.board())
        end)

        it("refuses snapshots of other games, other seats or inconsistent boards, changing nothing", function()
            play(game, { 1, 2 })
            local snap = game.serialize()
            local other = assert(ttt.new({ seats = { X = X, O = O } }))
            local before = fingerprint(other)
            local bad = {
                {},
                { version = 1, game = "chess", seats = snap.seats, state = snap.state },
                { version = 2, game = "tic-tac-toe", seats = snap.seats, state = snap.state },
                { version = 1, game = "tic-tac-toe", seats = { X = "Blue", O = "Red" }, state = snap.state },
                { version = 1, game = "tic-tac-toe", seats = snap.seats, state = { version = 1 } },
            }
            for i, s in ipairs(bad) do
                local ok = other.restore(s)
                assert.is_false(ok, "snapshot " .. i)
            end
            -- a board that claims X won although no line is complete
            local tampered = game.serialize()
            for _, e in ipairs(tampered.state.entities) do
                if e.id == "game" then e.fields.status = "won"; e.fields.winner = "X" end
            end
            assert.is_false((other.restore(tampered)))
            -- two pieces on one cell
            tampered = game.serialize()
            for _, e in ipairs(tampered.state.entities) do
                if e.id == "x2" then e.fields.cell = 1 end
            end
            assert.is_false((other.restore(tampered)))
            assert.same(before, fingerprint(other))
        end)
    end)

    describe("rules()", function()
        it("serves the summary by default and is the same for every seat", function()
            assert.equal(game.rules("summary", X), game.rules(nil, O))
            assert.truthy(game.rules("board"):find("7 8 9", 1, true))
        end)
    end)

    describe("queue revision view", function()
        it("reads the state revision and never bumps it a second time", function()
            local rev = game.queue_revision()
            assert.equal(game.revision(), rev.get())
            play(game, { 1 })
            assert.equal(game.revision(), rev.bump())
            assert.equal(game.revision(), rev.get())
        end)
    end)

    describe("physical moves through sdk/board", function()
        local reg, guard, now, reverted, rc

        local function drop(guid, player, cell, dx)
            local p = layout.cell_position(cell)
            return rc:handle({ kind = "onObjectDrop", guid = guid, player = player,
                data = { x = p.x + (dx or 0), z = p.z } })
        end

        before_each(function()
            reg = assert(registry_mod.new())
            for _, id in ipairs(layout.all_piece_ids()) do assert(reg:bind("G" .. id, id)) end
            now = 0
            guard = assert(suppress_mod.new({ clock = function() return now end }))
            reverted = {}
            rc = assert(reconcile_mod.new({
                registry = reg, guard = guard, state = game.state(), adapter = game.board_adapter,
                on_revert = function(guid, entity, reason) reverted[#reverted + 1] = { guid, entity, reason } end,
            }))
        end)

        it("accepts a legal drop as one transaction on the cell under the piece", function()
            local rev = game.revision()
            assert.equal("accepted", drop("Gx2", X, 5, 0.6))
            assert.equal(rev + 1, game.revision())
            assert.equal(5, game.piece_cell("x2"))
            assert.equal("X", game.board()[5])
            assert.same({}, reverted)
        end)

        it("reverts drops off the grid and drops back onto the same cell", function()
            local p = layout.home_position("x1")
            assert.equal("rejected", rc:handle({ kind = "onObjectDrop", guid = "Gx1", player = X,
                data = { x = p.x, z = p.z } }))
            assert.same({ "Gx1", "x1", "dropped off the grid" }, reverted[1])
            assert.equal("accepted", drop("Gx1", X, 1))
            assert.equal("rejected", drop("Gx1", X, 1, 0.3))
            assert.equal("the piece is already there", reverted[2][3])
        end)

        it("reverts out-of-turn, wrong-piece and occupied-cell drops without mutation", function()
            local before = fingerprint(game)
            assert.equal("rejected", drop("Go1", O, 5))     -- O out of turn
            assert.equal("rejected", drop("Go1", X, 5))     -- X moving an O piece
            assert.same(before, fingerprint(game))
            assert.equal("accepted", drop("Gx1", X, 5))
            before = fingerprint(game)
            assert.equal("rejected", drop("Go1", O, 5))     -- occupied
            assert.equal("rejected", drop("Gx1", X, 6))     -- moving a placed piece (and out of turn)
            assert.same(before, fingerprint(game))
            assert.equal(4, #reverted)
        end)

        it("ignores events of our own scripted moves", function()
            guard:mark("Gx1")
            assert.equal("scripted", drop("Gx1", X, 5))
            assert.equal(1, game.revision())
        end)

        it("sends refused drops to the host, whose Accept applies them through one transaction", function()
            local adj = assert(adjudicate_mod.new({ state = game.state(), adapter = game.board_adapter,
                on_revert = function(guid, entity, reason) reverted[#reverted + 1] = { guid, entity, reason } end }))
            rc = assert(reconcile_mod.new({ registry = reg, guard = guard, state = game.state(),
                adapter = game.board_adapter, adjudicator = adj, on_revert = function() end }))
            local outcome, id = drop("Go1", O, 5) -- out of turn
            assert.equal("adjudicate", outcome)
            assert.equal(1, game.revision())
            assert.is_true((adj:accept(id)))
            assert.equal("O", game.board()[5])
            assert.equal(X, game.pendingDecisions()[1].seat) -- the turn passed to the other mark
            -- an occupied cell cannot be accepted, even by the host: the item stays for Revert
            outcome, id = drop("Go2", O, 5)
            assert.equal("adjudicate", outcome)
            local ok, why = adj:accept(id)
            assert.is_nil(ok)
            assert.truthy(why:find("already taken", 1, true))
            assert.is_true((adj:revert(id)))
            assert.same({ "Go2", "o2", "host reverted" }, reverted[1])
        end)
    end)

    describe("reconcileBoard plan", function()
        local function objects_at_targets()
            local list = {}
            for _, spec in ipairs(layout.objects()) do
                local pos = spec.piece and layout.target_position(spec.key, game.piece_cell(spec.key)) or spec.position
                list[#list + 1] = { guid = "G" .. spec.key:gsub("cell", "c"), memo = spec.memo, position = pos }
            end
            return list
        end

        it("spawns everything on an empty table", function()
            local plan = game.reconcileBoard({}, {})
            assert.equal(18, #plan.spawn)
            assert.same({}, plan.move)
        end)

        it("binds pieces by memo, keeps tiles and moves nothing when the table matches", function()
            local plan = game.reconcileBoard(objects_at_targets(), {})
            assert.same({}, plan.spawn)
            assert.equal(9, #plan.bind)
            assert.equal("Gc5", plan.tiles.cell5)
            assert.same({}, plan.move)
        end)

        it("moves pieces that are not where the state puts them and rebinds changed GUIDs", function()
            play(game, { 5 })
            local objects = objects_at_targets()
            for _, o in ipairs(objects) do
                if o.memo == "mm_ttt:x1" then o.position = layout.home_position("x1") end -- not moved yet
                if o.memo == "mm_ttt:o1" then o.guid = "NEW" end
            end
            local bindings = {}
            for _, id in ipairs(layout.all_piece_ids()) do bindings[#bindings + 1] = { guid = "G" .. id, entity = id } end
            local plan = game.reconcileBoard(objects, bindings)
            assert.same({ { key = "x1", guid = "Gx1", position = layout.cell_position(5) } }, plan.move)
            assert.same({ { key = "o1", guid = "NEW" } }, plan.bind)
        end)

        it("respawns a missing piece, unbinds its old GUID and reports duplicate memos", function()
            local objects = objects_at_targets()
            for i, o in ipairs(objects) do
                if o.memo == "mm_ttt:o4" then table.remove(objects, i) break end
            end
            objects[#objects + 1] = { guid = "DUP", memo = "mm_ttt:x1", position = { x = 0, z = 0 } }
            local plan = game.reconcileBoard(objects, { { guid = "Go4", entity = "o4" } })
            assert.same({ "o4" }, plan.spawn)
            assert.same({ "o4" }, plan.unbind)
            assert.same({ "DUP" }, plan.extra)
        end)
    end)
end)
