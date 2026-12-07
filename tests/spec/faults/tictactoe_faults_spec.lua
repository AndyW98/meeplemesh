-- Fault injection through the real mod/global.lua (issue #12). Mocked: TTS
-- globals, a scripted fault model as the provider transport (no network,
-- no TTS). Every scenario checks that a failure leaves the canonical game
-- unchanged and that the game can be played to its end afterwards.

local fh = require("tests.spec.faults.helpers")
local harness = require("tests.harness.tictactoe")

local s

local function ai_status() return s.ui.values.mm_ttt_ai_status end
local function harness_make_ai() harness.make_ai(s, "Red") end
local function retry_shown() return s.ui.attributes.mm_ttt_retry.active == "true" end

-- X (the host) opens on the centre; returns the canonical game right after.
local function open_centre()
    s.used_x = 1
    fh.drop(s, "White", "x1", 5)
end

describe("fault injection: tic-tac-toe through mod/global.lua (mocked)", function()
    after_each(function()
        if s then s.shutdown() end
        s = nil
    end)

    describe("unusable model output is retried with feedback", function()
        local kinds = { "malformed", "wrong_schema", "out_of_range", "prose", "empty", "refusal", "filtered",
            "illegal" }
        for _, kind in ipairs(kinds) do
            it(kind .. ": nothing applied, the next prompt says why, the game goes on", function()
                s = fh.boot({ script = { kind, "good" } })
                open_centre()
                assert.same({ kind, "good" }, s.model.log)
                assert.falsy(s.model.prompts[1]:find("previous answer was rejected", 1, true))
                assert.truthy(s.model.prompts[2]:find("Your previous answer was rejected", 1, true))
                local board, info = fh.board(s)
                assert.equal(1, fh.count(board, "O")) -- only the good answer landed
                assert.equal("X", info.turn)
                fh.play_out(s)
            end)
        end
    end)

    describe("bounded retries and hand-off to the host", function()
        local function exhaust()
            s = fh.boot({ script = { "malformed", "wrong_schema", "illegal", "good" } })
            open_centre()
        end

        it("stops after the retry bound, leaves the game unchanged and pauses the seat for the host", function()
            s = fh.boot({ script = { "malformed", "malformed", "malformed", "malformed", "malformed" } })
            open_centre()
            local before = fh.canon()
            assert.equal(3, s.model.requests) -- 1 + max_invalid_retries (2)
            s.advance(120)
            assert.equal(3, s.model.requests) -- and nothing more on its own
            assert.same(before, fh.canon())
            assert.is_true(retry_shown())
        end)

        it("Retry AI move asks the model again", function()
            exhaust()
            local before = fh.canon()
            s.click("mm_ttt_retry")
            assert.equal(4, s.model.requests)
            local board = fh.board(s)
            assert.equal(1, fh.count(board, "O"))
            assert.is_false(retry_shown())
            assert.are_not.same(before, fh.canon())
            fh.play_out(s)
        end)
        it("the host makes the move on the board instead; the AI plays its next turn", function()
            exhaust()
            local before = fh.canon()
            fh.host_plays_o(s, 1)
            assert.are_not.same(before, fh.canon())
            assert.is_false(retry_shown())
            local requests = s.model.requests
            fh.human_move(s)
            assert.equal(requests + 1, s.model.requests) -- the seat was released, not left paused
            assert.equal(2, fh.count(fh.board(s), "O"))
            fh.play_out(s)
        end)

        it("the host takes the seat over (Human) and later gives it back to the AI", function()
            exhaust()
            s.click("mm_seat_Red_kind") -- AI -> Empty: the AI no longer plays O
            s.click("mm_seat_Red_kind") -- Empty -> Human
            assert.is_false(retry_shown())
            fh.host_plays_o(s, 1)
            harness_make_ai()
            local requests = s.model.requests
            fh.human_move(s)
            assert.equal(requests + 1, s.model.requests)
            assert.equal(2, fh.count(fh.board(s), "O"))
            fh.play_out(s)
        end)
    end)

    describe("timeouts and late replies", function()
        it("a silent model times out, is asked again, and its late reply is ignored", function()
            s = fh.boot({ script = { "silent", "good" } })
            open_centre()
            local before = fh.canon()
            s.advance(59)
            assert.equal(1, s.model.requests)
            assert.same(before, fh.canon())
            s.advance(1)                      -- the decision timer (60 s) fires
            assert.equal(2, s.model.requests) -- asked again, answered at once
            assert.is_true(s.model.handles[1].cancelled)
            local after = fh.canon()
            assert.equal(1, s.model.release()) -- the first answer arrives late
            assert.same(after, fh.canon())     -- and changes nothing
            fh.play_out(s)
        end)

        it("two timeouts hand the move to the host; late replies change nothing", function()
            s = fh.boot({ script = { "silent", "silent" } })
            open_centre()
            local before = fh.canon()
            s.advance(60)
            s.advance(60)
            assert.equal(2, s.model.requests)
            assert.is_true(retry_shown())
            assert.equal(2, s.model.release())
            assert.same(before, fh.canon())
            fh.play_out(s)
        end)

        it("the host's longer timeout is honoured: a slow model is not cut off at 60 s", function()
            s = fh.boot({ timeout = 120, script = { { kind = "good", delay = 90 } } })
            open_centre()
            local before = fh.canon()
            for _ = 1, 8 do s.advance(10) end
            assert.same(before, fh.canon())
            s.advance(10)                    -- 90 s: the answer arrives
            assert.equal(1, s.model.requests)
            assert.equal(1, fh.count(fh.board(s), "O"))
            assert.is_false(retry_shown())
            fh.play_out(s)
        end)

        it("the host's shorter timeout is honoured too", function()
            s = fh.boot({ timeout = 20, script = { "silent", "good" } })
            open_centre()
            s.advance(20)
            assert.equal(2, s.model.requests)
            assert.equal(1, fh.count(fh.board(s), "O"))
            fh.play_out(s)
        end)

        it("a late reply after the host made the move another way is ignored", function()
            s = fh.boot({ script = { "hold" } })
            open_centre()
            assert.equal(1, s.model.requests)
            fh.host_plays_o(s, 1)            -- the host plays O by hand while the model thinks
            assert.equal(1, s.model.requests) -- O's turn is over: the model is not asked again
            local after = fh.canon()
            assert.is_true(s.model.handles[1].cancelled)
            assert.equal(1, s.model.release())
            assert.same(after, fh.canon())
            local board = fh.board(s)
            assert.equal(1, fh.count(board, "O"))
            fh.play_out(s)
        end)
    end)

    describe("HTTP and transport errors", function()
        it("429 waits for Retry-After, then succeeds without the host", function()
            s = fh.boot({ script = { { kind = "http", status = 429, retry_after = 3 }, "good" } })
            open_centre()
            local before = fh.canon()
            s.advance(2.5)
            assert.equal(1, s.model.requests)
            assert.same(before, fh.canon())
            s.advance(0.5)
            assert.equal(2, s.model.requests)
            assert.equal(1, fh.count(fh.board(s), "O"))
            fh.play_out(s)
        end)

        for _, step in ipairs({ { kind = "http", status = 500 }, { kind = "http", status = 503 }, "network" }) do
            local name = type(step) == "table" and ("HTTP " .. step.status) or step
            it(name .. " is retried with backoff and the game goes on", function()
                s = fh.boot({ script = { step, "good" } })
                open_centre()
                local before = fh.canon()
                assert.equal(1, s.model.requests)
                s.advance(1) -- backoff: 1 s before the first provider retry
                assert.equal(2, s.model.requests)
                assert.are_not.same(before, fh.canon())
                fh.play_out(s)
            end)
        end

        it("a server that keeps failing ends with the host, bounded, game unchanged", function()
            local script = {}
            for i = 1, 20 do script[i] = { kind = "http", status = 500 } end
            s = fh.boot({ script = script })
            open_centre()
            local before = fh.canon()
            for _ = 1, 30 do s.advance(1) end
            -- (1 + 2 provider retries) per queue attempt, 1 + 1 queue attempts
            assert.equal(6, s.model.requests)
            assert.same(before, fh.canon())
            assert.is_true(retry_shown())
        end)

        for _, status in ipairs({ 401, 403 }) do
            it("HTTP " .. status .. " goes to the host at once (no retry can help)", function()
                s = fh.boot({ script = { { kind = "http", status = status, body = '{"error":{"message":"bad key sk-abc123"}}' } } })
                open_centre()
                local before = fh.canon()
                s.advance(120)
                assert.equal(1, s.model.requests)
                assert.same(before, fh.canon())
                assert.is_true(retry_shown())
                s.click("mm_ttt_retry") -- the key was fixed: Retry works
                assert.equal(1, fh.count(fh.board(s), "O"))
                fh.play_out(s)
            end)
        end
    end)

    describe("the Connector", function()
        it("down mid-game: the AI waits for the host, the game is unchanged; restarted: Retry and play on", function()
            s = fh.boot({})
            open_centre()
            fh.human_move(s)
            assert.equal(2, fh.count(fh.board(s), "O"))
            s.model.down = true -- the Connector stopped
            local before_requests = s.model.requests
            fh.human_move(s)
            local before = fh.canon()
            for _ = 1, 30 do s.advance(1) end
            assert.equal(before_requests + 6, s.model.requests)
            assert.same(before, fh.canon())
            assert.is_true(retry_shown())
            s.model.down = false -- restarted
            s.click("mm_ttt_retry")
            assert.are_not.same(before, fh.canon())
            fh.play_out(s)
        end)

        it("restarted while a request was failing: the provider's retry reaches it, no host needed", function()
            s = fh.boot({ script = { "network", "network", "good" } })
            open_centre()
            s.advance(1)
            s.advance(2)
            assert.equal(3, s.model.requests)
            assert.equal(1, fh.count(fh.board(s), "O"))
            assert.is_false(retry_shown())
            fh.play_out(s)
        end)
    end)

    describe("duplicates, save/load and rewind", function()
        it("a reply delivered twice is applied once", function()
            s = fh.boot({ script = { { kind = "good", duplicate = true } } })
            open_centre()
            assert.equal(2, s.model.answers)
            local board, info = fh.board(s)
            assert.equal(1, fh.count(board, "O"))
            assert.equal("X", info.turn)
            fh.play_out(s)
        end)

        it("save and load with a request in flight: the reply is dropped, the host restarts the AI", function()
            s = fh.boot({ script = { "hold" } })
            open_centre()
            local saved = _G.onSave()
            local before = fh.canon()
            _G.onLoad(saved)
            s.advance(0)
            assert.equal(1, s.model.release())
            assert.same(before, fh.canon())
            assert.equal("Start AI", s.ui.attributes.mm_ttt_ai.text)
            s.click("mm_ttt_ai")
            assert.equal(1, fh.count(fh.board(s), "O"))
            fh.play_out(s)
        end)

        it("rewind to an earlier save with a request in flight: the earlier game comes back unchanged", function()
            s = fh.boot({ script = { "good", "hold" } })
            open_centre()                    -- X 5, O answers
            local earlier_text = _G.onSave()
            local earlier = fh.canon()
            fh.human_move(s)                 -- X again; O's request is held
            assert.equal(2, s.model.requests)
            _G.onLoad(earlier_text)          -- rewind
            s.advance(0)
            assert.equal(1, s.model.release())
            assert.same(earlier, fh.canon())
            s.used_x = 1
            s.advance(5) -- the board sync after the load moved x2 home: let its echo window pass
            s.click("mm_ttt_ai")
            fh.play_out(s)
        end)
    end)

    describe("human illegal moves and host controls", function()
        it("a piece dropped off the grid goes back; only that player is told what to do", function()
            s = fh.boot({})
            local before = fh.canon()
            fh.drop(s, "White", "x1", { x = 30, z = 30 })
            assert.same(before, fh.canon())
            local line = fh.chat(s, "That move was put back")
            assert.equal("White", line.to)
            fh.assert_player_safe(line.text)
            fh.play_out(s)
        end)

        it("a wrong-turn drop while the AI thinks pauses the AI; Revert lets it continue", function()
            s = fh.boot({ script = { "hold", "hold" } })
            open_centre()
            local before = fh.canon()
            fh.drop(s, "White", "x2", 1)     -- O to move: not White's turn
            assert.equal("true", s.ui.attributes.mm_adj_root.active)
            assert.equal("AI paused until the disputed moves are settled.", ai_status())
            assert.is_true(s.model.handles[1].cancelled)
            s.click("mm_adj_revert_1")
            assert.same(before, fh.canon())
            assert.equal(2, s.model.requests) -- the AI was asked again after the revert
            assert.equal(2, s.model.release()) -- the cancelled request's late reply, then the live one
            local board, info = fh.board(s)
            assert.equal(1, fh.count(board, "O"))
            assert.equal("", board[1])
            assert.equal("X", info.turn)
            s.advance(5) -- the revert moved x2 home: let its echo window pass
            fh.play_out(s)
        end)

        it("Pause AI mid-decision cancels the request; Start AI asks again", function()
            s = fh.boot({ script = { "hold", "good" } })
            open_centre()
            local before = fh.canon()
            s.click("mm_ttt_ai") -- Pause AI
            assert.equal("Start AI", s.ui.attributes.mm_ttt_ai.text)
            assert.is_true(s.model.handles[1].cancelled)
            assert.equal(1, s.model.release())
            assert.same(before, fh.canon())
            s.click("mm_ttt_ai") -- Start AI
            assert.equal(2, s.model.requests)
            assert.equal(1, fh.count(fh.board(s), "O"))
            fh.play_out(s)
        end)

        it("New game mid-decision cancels it; the old reply never reaches the new game", function()
            s = fh.boot({ script = { "hold" } })
            open_centre()
            s.click("mm_ttt_new")
            local fresh = fh.canon()
            assert.equal(1, s.model.release())
            assert.same(fresh, fh.canon())
            assert.equal(0, fh.count(fh.board(s), "O"))
            s.used_x = 0
            fh.play_out(s)
        end)
    end)
    describe("messages for the host", function()
        local cases = {
            { name = "rejected key", want = "API key",
                script = { { kind = "http", status = 401, body = '{"error":{"message":"bad key sk-abc123"}}' } } },
            { name = "model kept failing", script = { "malformed", "malformed", "malformed" }, want = "not allowed" },
            { name = "service down", down = true, want = "Connector" },
            { name = "no answer in time", script = { "silent", "silent" }, want = "longer timeout" },
            { name = "bad request", script = { { kind = "http", status = 404 } }, want = "model name" },
        }
        for _, case in ipairs(cases) do
            it(case.name .. ": friendly, safe, says what to do, in the panel and the host's chat", function()
                s = fh.boot({ script = case.script })
                s.model.down = case.down == true
                open_centre()
                for _ = 1, 130 do s.advance(1) end
                assert.is_true(retry_shown())
                local text = ai_status()
                assert.truthy(text:find("Red's AI move needs you", 1, true), text)
                assert.truthy(text:find(case.want, 1, true), text)
                assert.truthy(text:find("Retry AI move", 1, true), text)
                assert.truthy(#text <= 160)
                fh.assert_player_safe(text)
                local line = fh.chat(s, "Red's AI move needs you")
                assert.equal("host", line.to)
                for _, l in ipairs(fh.chat_lines(s)) do fh.assert_player_safe(l.text) end
            end)
        end
    end)
end)
