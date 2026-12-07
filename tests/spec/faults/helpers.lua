-- Shared fixtures for the fault-injection specs (issue #12). Mocked: TTS
-- globals from tests/stubs and tests/harness/tts_world.lua, the real
-- mod/global.lua, and the fault model in tests/harness/faults.lua as the
-- provider transport. No network, no TTS.
--
-- The table: the host sits at White and plays X by hand; Red (O) is an AI seat.

local harness = require("tests.harness.tictactoe")
local faults = require("tests.harness.faults")
local layout = require("adapters.tictactoe.board")

local M = {}

-- Text that must never reach a player: key shapes, credentials, URLs.
M.FORBIDDEN = { "sk-", "Bearer", "http://", "https://", "api_key", "127.0.0.1", "[REDACTED]" }

--- Boot the table. options: script (fault steps), seed, chaos, timeout
-- (host panel timeout field, seconds), start (default true: press Start AI).
-- Returns the harness session; s.used_x counts the X pieces placed by hand.
function M.boot(options)
    options = options or {}
    local host = require("tts").userdata({ color = "White", steam_name = "Host", host = true })
    local model = faults.model({ seed = options.seed or 2, script = options.script, chaos = options.chaos })
    local s = harness.boot({ model = model, players = { host } })
    s.used_x, s.used_o = 0, 0
    _G.onLoad("")
    s.advance(0)
    s.edit("mm_model", "harness-model")
    if options.timeout then s.edit("mm_timeout", tostring(options.timeout)) end
    harness.make_ai(s, "Red")
    if options.start ~= false then s.click("mm_ttt_ai") end
    return s
end

--- The canonical game (the adapter snapshot in the save), as a table.
function M.canon()
    return JSON.decode(_G.onSave()).sections.game
end

--- Board (cells "X"/"O"/""), turn and revision from the save.
function M.board(s)
    local info, board, revision = harness.state_of(s)
    return board, info, revision
end

function M.count(board, mark)
    local n = 0
    for c = 1, 9 do if board[c] == mark then n = n + 1 end end
    return n
end

function M.first_free(board)
    for c = 1, 9 do if board[c] == "" then return c end end
    return nil
end

function M.piece(s, id)
    return assert(s.world:by_memo("mm_ttt:" .. id), "no object for " .. id)
end

--- A player drops piece `id` onto `cell` (or at x, z when cell is a table).
function M.drop(s, player, id, cell)
    local p = type(cell) == "table" and cell or layout.cell_position(cell)
    return s.world:drop(player, M.piece(s, id).guid, p.x, p.z)
end

--- The host (White, X) plays the first free cell with the next X piece.
function M.human_move(s)
    local board = M.board(s)
    local cell = assert(M.first_free(board), "board is full")
    s.used_x = s.used_x + 1
    M.drop(s, "White", "x" .. s.used_x, cell)
    return cell
end

--- The host plays O's move by hand (an AI seat that waits for the host):
-- the drop is a dispute (not the host's piece) and the host accepts it.
function M.host_plays_o(s, cell)
    local board = M.board(s)
    cell = cell or M.first_free(board)
    local used = M.count(board, "O")
    M.drop(s, "White", "o" .. (used + 1), cell)
    assert(s.ui.attributes.mm_adj_root.active == "true", "the drop should wait for the host")
    s.click("mm_adj_accept_1")
    return cell
end

--- Play the game to its end: the host moves X; the AI moves O (the clock
-- runs, the host presses Retry AI move whenever the AI waits for it).
-- Returns the final board and info.
function M.play_out(s, max_steps)
    for _ = 1, max_steps or 200 do
        local _, info = M.board(s)
        if info.status ~= "playing" then break end
        if info.turn == "X" then
            M.human_move(s)
        else
            if s.ui.attributes.mm_ttt_retry and s.ui.attributes.mm_ttt_retry.active == "true" then
                s.click("mm_ttt_retry")
            end
            s.advance(1)
        end
    end
    s.advance(0)
    local board, info = M.board(s)
    assert(info.status == "won" or info.status == "draw", "the game did not finish: " .. tostring(info.status))
    local tb = harness.table_board(s)
    for c = 1, 9 do
        assert(tb[c] == board[c], "table and state differ at cell " .. c)
    end
    return board, info
end

--- Every chat line so far (print, printToColor, broadcasts), as strings.
function M.chat_lines(s)
    local out = {}
    for _, line in ipairs(s.env.printed) do out[#out + 1] = { text = tostring(line), to = "host" } end
    for _, b in ipairs(s.env.broadcast or {}) do out[#out + 1] = { text = tostring(b.message), to = b.to } end
    return out
end

--- The first chat line containing `needle`, or nil.
function M.chat(s, needle)
    for _, line in ipairs(M.chat_lines(s)) do
        if line.text:find(needle, 1, true) then return line end
    end
    return nil
end

--- Fails if `text` contains anything a player must never see.
function M.assert_player_safe(text)
    assert(type(text) == "string" and text ~= "", "expected a message")
    for _, bad in ipairs(M.FORBIDDEN) do
        assert(not text:find(bad, 1, true), "player-facing text contains " .. bad .. ": " .. text)
    end
end

return M
