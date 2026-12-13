-- The tic-tac-toe wiring in mod/global.lua (mocked: TTS globals from
-- tests/stubs and tests/harness/tts_world.lua, a scripted model as the
-- provider transport). Human vs AI, physical moves, host adjudication,
-- save/load and the game's panel section.

local harness = require("tests.harness.tictactoe")
local layout = require("adapters.tictactoe.board")

local function piece(s, id)
    return assert(s.world:by_memo("mm_ttt:" .. id), "no object for " .. id)
end

local function at(obj, pos)
    return math.abs(obj.position.x - pos.x) < 0.01 and math.abs(obj.position.z - pos.z) < 0.01
end

local function drop_on(s, player, id, cell)
    local p = layout.cell_position(cell)
    return s.world:drop(player, piece(s, id).guid, p.x + 0.4, p.z - 0.3)
end

local function chat(s, needle)
    for _, line in ipairs(s.env.printed) do
        if tostring(line):find(needle, 1, true) then return true end
    end
    for _, b in ipairs(s.env.broadcast) do
        if tostring(b.message):find(needle, 1, true) then return b.to end
    end
    return false
end

describe("tic-tac-toe in mod/global.lua (mocked)", function()
    local s

    -- Host at White plays X by hand; Red (O) is an AI seat.
    local function human_vs_ai(options)
        options = options or {}
        local host = require("tts").userdata({ color = "White", steam_name = "Host", host = true })
        s = harness.boot({ seed = options.seed or 2, hold = options.hold, delay = options.delay,
            mistakes = options.mistakes, players = { host } })
        s.host = host
        _G.onLoad(options.saved or "")
        s.advance(0)
        if not options.saved then
            s.edit("mm_model", "harness-model")
            harness.make_ai(s, "Red")
        end
        return s
    end

    after_each(function()
        if s then s.shutdown() end
        s = nil
    end)

    it("builds the board from basic objects, pieces at home, mapped by memo", function()
        human_vs_ai()
        assert.equal(18, s.world.spawned)
        for _, id in ipairs(layout.all_piece_ids()) do
            local obj = piece(s, id)
            assert.is_true(at(obj, layout.home_position(id)), id)
            assert.is_true(obj.type == "BlockSquare" or obj.type == "Chess_Pawn")
        end
        local tile = s.world:by_memo("mm_ttt:cell5")
        assert.is_true(tile.locked)
        assert.is_false(tile.interactable)
        local data = JSON.decode(_G.onSave())
        assert.equal(9, #data.sections.board.bindings)
        -- a second load in the same world finds the objects instead of spawning more
        _G.onLoad(_G.onSave())
        s.advance(0)
        assert.equal(18, s.world.spawned)
    end)

    it("shows the X and O seats and the game section, AI paused until Start AI", function()
        human_vs_ai()
        assert.equal("White", s.ui.values.mm_seat_White_label)
        assert.equal("Red", s.ui.values.mm_seat_Red_label)
        assert.equal("Human", s.ui.attributes.mm_seat_White_kind.text)
        assert.equal("AI", s.ui.attributes.mm_seat_Red_kind.text)
        assert.equal("true", s.ui.attributes.mm_ttt_root.active)
        assert.equal("Game 1: X to move (White)", s.ui.values.mm_ttt_status)
        assert.equal("Start AI", s.ui.attributes.mm_ttt_ai.text)
        -- #57: the AI is ready but paused, and the line says which button starts it;
        -- #103: no connection test has run, so it says that too.
        assert.equal("AI ready, but the connection is not tested yet: press Test connection, or Start AI to try it.",
            s.ui.values.mm_ttt_ai_status)
        assert.equal("#FFC857", s.ui.attributes.mm_ttt_ai_status.color)
        assert.equal(0, s.model.requests)
    end)

    it("does not call the AI seats ready after a failed connection test (#103)", function()
        human_vs_ai()
        -- MOCK: a transport that fails every request, as an unreachable endpoint would.
        s.providers.set_transport({ send = function(_, on_response)
            on_response({ status = 0, error = "connection refused" })
            return { cancel = function() return false end }
        end })
        s.click("mm_test")
        s.advance(1)
        assert.truthy(s.ui.values.mm_test_status:find("^Failed"), s.ui.values.mm_test_status)
        assert.equal("AI seats: settings valid, but the connection test failed", s.ui.values.mm_start_status)
        assert.equal("The last connection test failed: fix the connection or test again before Start AI.",
            s.ui.values.mm_ttt_ai_status)
        assert.equal("#FF6B6B", s.ui.attributes.mm_ttt_ai_status.color)
        s.providers.set_transport(s.model)
        s.click("mm_test")
        s.advance(1)
        assert.equal("AI seats: ready (connection tested)", s.ui.values.mm_start_status)
        assert.equal("AI ready: press Start AI to let the AI seats play.", s.ui.values.mm_ttt_ai_status)
    end)

    it("plays human vs AI: a drop is a proposal, the AI answers through the queue", function()
        human_vs_ai()
        s.click("mm_ttt_ai")
        assert.equal("Pause AI", s.ui.attributes.mm_ttt_ai.text)
        assert.equal(0, s.model.requests) -- X (the human) is to move: nothing to ask
        drop_on(s, "White", "x1", 5)
        assert.is_true(at(piece(s, "x1"), layout.cell_position(5))) -- snapped onto the cell
        assert.equal(1, s.model.requests)                          -- now O's turn: the AI is asked
        -- the scripted model answers at once, so O has already moved
        local info, board = harness.state_of(s)
        assert.equal("X", board[5])
        assert.equal("X", info.turn)
        local moved = nil
        for c = 1, 9 do
            if harness.table_board(s)[c] == "O" then moved = c end
        end
        assert.is_number(moved)                                    -- the AI's piece was moved onto its cell
        assert.equal("O", board[moved])
        assert.equal("Game 1: X to move (White)", s.ui.values.mm_ttt_status)
    end)

    it("reverts a piece dropped off the grid and tells only that player", function()
        human_vs_ai()
        local obj = s.world:drop("White", piece(s, "x2").guid, 30, 30)
        assert.is_true(at(obj, layout.home_position("x2")))
        assert.equal("White", chat(s, "That move was put back: dropped off the grid"))
        local _, board = harness.state_of(s)
        assert.same({ "", "", "", "", "", "", "", "", "" }, board)
    end)

    it("ignores the events of its own scripted moves (EVT-15 worst case)", function()
        human_vs_ai()
        s.world.echo = "White" -- every scripted move also fires onObjectDrop as White
        s.click("mm_ttt_ai")
        drop_on(s, "White", "x1", 1)
        local info, board = harness.state_of(s)
        assert.equal("X", board[1])
        assert.equal("X", info.turn) -- the AI moved; its echo was not taken for a human move
        local o = 0
        for c = 1, 9 do if board[c] == "O" then o = o + 1 end end
        assert.equal(1, o)
        assert.is_false(chat(s, "That move was put back")) -- no echo was treated as a human move
    end)

    it("sends an illegal drop to host adjudication and pauses the AI until it is settled", function()
        human_vs_ai()
        s.click("mm_ttt_ai")
        drop_on(s, "White", "o1", 3) -- White moves an O piece: not their piece
        assert.equal("true", s.ui.attributes.mm_adj_root.active)
        assert.truthy(s.ui.values.mm_adj_text_1:find("not your piece", 1, true))
        assert.truthy(chat(s, "waits for your decision"))
        assert.equal("Start AI", s.ui.attributes.mm_ttt_ai.text)
        assert.equal("AI paused until the disputed moves are settled.", s.ui.values.mm_ttt_ai_status)
        s.click("mm_adj_revert_1")
        assert.is_true(at(piece(s, "o1"), layout.home_position("o1")))
        assert.equal("false", s.ui.attributes.mm_adj_root.active)
        assert.equal("Pause AI", s.ui.attributes.mm_ttt_ai.text) -- resumed

        drop_on(s, "White", "x1", 5)               -- legal; the AI answers at once
        local _, board = harness.state_of(s)
        local free = nil
        for c = 1, 9 do if board[c] == "" then free = c break end end
        drop_on(s, "Red", "o4", free)              -- the O seat is an AI: Red is not to move...
        assert.equal("true", s.ui.attributes.mm_adj_root.active)
        s.click("mm_adj_accept_1")                 -- ...but the host accepts it
        local info2, board2 = harness.state_of(s)
        assert.equal("O", board2[free])
        assert.equal("X", info2.turn)
        assert.is_true(at(piece(s, "o4"), layout.cell_position(free)))
    end)

    it("restarts with New game: pieces home, queue cleared, X to move", function()
        human_vs_ai()
        s.click("mm_ttt_ai")
        drop_on(s, "White", "x1", 5)
        s.click("mm_ttt_new")
        local info, board = harness.state_of(s)
        assert.same({ "", "", "", "", "", "", "", "", "" }, board)
        assert.equal("X", info.turn)
        assert.equal(2, info.number)
        for _, id in ipairs(layout.all_piece_ids()) do
            assert.is_true(at(piece(s, id), layout.home_position(id)), id)
        end
        assert.equal("Game 2: X to move (White)", s.ui.values.mm_ttt_status)
    end)

    it("asks no model while the AI settings are incomplete", function()
        local host = require("tts").userdata({ color = "White", steam_name = "Host", host = true })
        s = harness.boot({ players = { host } })
        _G.onLoad("")
        harness.make_ai(s, "White") -- the host sits at White: a conflict, and no model is set
        s.click("mm_ttt_ai")
        assert.equal(0, s.model.requests)
        assert.truthy(s.ui.values.mm_start_status:find("can't start", 1, true))
        -- #57: the game section says why instead of "AI running".
        assert.truthy(s.ui.values.mm_ttt_ai_status:find("^AI can't start yet: "), s.ui.values.mm_ttt_ai_status)
        assert.equal("#FF6B6B", s.ui.attributes.mm_ttt_ai_status.color)
    end)

    it("after a reload, a failed AI move waits for Start AI, which asks the model again (#57)", function()
        human_vs_ai({ mistakes = 100 })
        s.click("mm_ttt_ai")
        drop_on(s, "White", "x1", 5)
        assert.equal("true", s.ui.attributes.mm_ttt_retry.active) -- running: Retry sends at once
        local saved = _G.onSave()

        _G.onLoad(saved)
        s.advance(0)
        local before = s.model.requests
        assert.equal("Start AI", s.ui.attributes.mm_ttt_ai.text)    -- restored paused (D15)
        assert.equal("false", s.ui.attributes.mm_ttt_retry.active)  -- Retry would send nothing: hidden
        assert.equal("AI paused. Red's AI move did not go through: press Start AI to ask the model again.",
            s.ui.values.mm_ttt_ai_status)
        s.advance(60)
        assert.equal(before, s.model.requests)                      -- nothing is sent before Start AI
        s.click("mm_ttt_ai")
        assert.equal("Pause AI", s.ui.attributes.mm_ttt_ai.text)
        assert.is_true(s.model.requests > before)                   -- Start AI asked again
    end)

    it("hands a move to the host after repeated invalid answers, and Retry asks again", function()
        human_vs_ai({ mistakes = 100 })
        s.click("mm_ttt_ai")
        drop_on(s, "White", "x1", 5)
        assert.equal("true", s.ui.attributes.mm_ttt_retry.active)
        assert.truthy(s.ui.values.mm_ttt_ai_status:find("needs you", 1, true))
        local before = s.model.requests
        s.click("mm_ttt_retry")
        assert.is_true(s.model.requests > before)
        local _, board = harness.state_of(s)
        for c = 1, 9 do assert.is_true(board[c] ~= "O") end -- no invalid answer was ever applied
    end)

    it("saves and loads mid-game; a reply from before the load is never applied", function()
        human_vs_ai({ hold = true })
        s.click("mm_ttt_ai")
        drop_on(s, "White", "x1", 1)
        assert.equal(1, s.model.requests) -- O's request is in flight (held)
        local saved = _G.onSave()
        local _, _, revision = harness.state_of(s)

        -- Reload (a rewind runs onLoad in the same script); GUIDs may change (OBJ-5).
        s.world:reassign_guids()
        _G.onLoad(saved)
        s.advance(0)
        assert.equal("Start AI", s.ui.attributes.mm_ttt_ai.text)   -- restored paused (D15)
        assert.is_true(s.model.handles[1].cancelled)        -- the old request was cancelled at load
        assert.equal(1, s.model.release())                  -- the late reply arrives now
        local _, board, revision2 = harness.state_of(s)
        assert.equal(revision, revision2)                   -- ...and changed nothing
        assert.same({ "X", "", "", "", "", "", "", "", "" }, board)
        assert.is_true(at(piece(s, "x1"), layout.cell_position(1)))
        assert.equal(18, s.world.spawned)                   -- found by memo, nothing respawned

        -- The host starts the AI again: a fresh request, answered, applied.
        s.click("mm_ttt_ai")
        assert.equal(2, s.model.requests)
        assert.equal(1, s.model.release())
        local info, board3 = harness.state_of(s)
        local o = 0
        for c = 1, 9 do if board3[c] == "O" then o = o + 1 end end
        assert.equal(1, o)
        assert.equal("X", info.turn)
        -- a human move after the load still maps through the rebuilt registry
        local free = nil
        for c = 2, 9 do if board3[c] == "" then free = c break end end
        drop_on(s, "White", "x2", free)
        local _, board4 = harness.state_of(s)
        assert.equal("X", board4[free])
    end)

    it("starts a new game when the saved game cannot be read, and says so", function()
        human_vs_ai()
        local data = JSON.decode(_G.onSave())
        data.sections.game.state.entities[1].fields.status = "won" -- inconsistent with the board
        _G.onLoad(JSON.encode(data))
        assert.truthy(chat(s, "The saved game could not be loaded"))
        assert.equal("Game 1: X to move (White)", s.ui.values.mm_ttt_status)
    end)
end)
