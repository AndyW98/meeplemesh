-- adapters/tictactoe/rules.lua: the rules of tic-tac-toe as pure functions (issue #10).
--
--   local rules = require("adapters.tictactoe.rules")
--   rules.outcome(board)    -- "playing" | "won" | "draw", winner mark or nil, line index or nil
--   rules.other("X")        -- "O"
--   rules.text("summary")   -- the short rules text served by the adapter's rules()
--
-- A board is an array of 9 strings, "X", "O" or "" (empty), cells numbered
-- 1..9 left to right, top to bottom:
--
--    1 | 2 | 3
--   ---+---+---
--    4 | 5 | 6
--   ---+---+---
--    7 | 8 | 9
--
-- No state, no TTS, no SDK: adapters/tictactoe/adapter.lua holds the state
-- (sdk/state) and calls these functions. The rules text below is written for
-- this project; it is not taken from any published rulebook.
--
-- Pure Lua 5.2 / MoonSharp safe.

local M = {}

M.MARKS = { "X", "O" }
M.FIRST = "X"
M.CELLS = 9
-- Pieces per mark: X moves first, so X can place at most 5 and O at most 4.
M.PIECES = { X = 5, O = 4 }

-- The 8 winning lines: 3 rows, 3 columns, 2 diagonals.
M.LINES = {
    { 1, 2, 3 }, { 4, 5, 6 }, { 7, 8, 9 },
    { 1, 4, 7 }, { 2, 5, 8 }, { 3, 6, 9 },
    { 1, 5, 9 }, { 3, 5, 7 },
}

function M.is_mark(m)
    return m == "X" or m == "O"
end

function M.other(mark)
    if mark == "X" then return "O" end
    if mark == "O" then return "X" end
    return nil
end

--- True for a whole number 1..9 (rejects NaN, fractions, strings).
function M.is_cell(n)
    return type(n) == "number" and n == math.floor(n) and n >= 1 and n <= M.CELLS
end

--- A new empty board (array of 9 "").
function M.empty_board()
    local b = {}
    for i = 1, M.CELLS do b[i] = "" end
    return b
end

--- Result of a board: status ("playing", "won" or "draw"), the winning mark
-- and the index of the first completed line in M.LINES (both nil unless
-- won). A full board without a line is a draw.
function M.outcome(board)
    for i, line in ipairs(M.LINES) do
        local a = board[line[1]]
        if M.is_mark(a) and board[line[2]] == a and board[line[3]] == a then
            return "won", a, i
        end
    end
    for c = 1, M.CELLS do
        if not M.is_mark(board[c]) then return "playing", nil, nil end
    end
    return "draw", nil, nil
end

--- Empty cells, ascending.
function M.free_cells(board)
    local out = {}
    for c = 1, M.CELLS do
        if not M.is_mark(board[c]) then out[#out + 1] = c end
    end
    return out
end

--- The board as three text rows, e.g. { "X . O", ". X .", ". . O" }.
function M.rows(board)
    local out = {}
    for r = 0, 2 do
        local cells = {}
        for c = 1, 3 do
            local m = board[r * 3 + c]
            cells[c] = M.is_mark(m) and m or "."
        end
        out[#out + 1] = table.concat(cells, " ")
    end
    return out
end

-- Rules text, written for MeepleMesh (original wording, not from a rulebook).
M.TEXT = {
    summary = "Tic-tac-toe is played by two players, X and O, on a grid of 3 by 3 cells numbered 1 to 9 "
        .. "(1 2 3 on the top row, 4 5 6 in the middle, 7 8 9 on the bottom). X moves first, then the "
        .. "players alternate. On your turn you place one of your marks in any empty cell; marks never "
        .. "move once placed. The first player with three of their marks in a straight line (a row, a "
        .. "column or a diagonal) wins at once. If all nine cells fill up without a line, the game is "
        .. "a draw.",
    actions = "One action exists: place a mark. Submit it as an object with one field, cell, a whole "
        .. "number from 1 to 9 naming an empty cell, for example {\"cell\": 5}. Only cells listed in the "
        .. "legal actions are accepted.",
    board = "Cells are numbered row by row: 1 2 3 on the top row, 4 5 6 in the middle row and 7 8 9 on "
        .. "the bottom row. In the observation an empty cell is shown as \".\".",
}

M.TOPICS = { "summary", "actions", "board" }

--- Rules text for a topic (nil or unknown -> "summary").
function M.text(topic)
    return M.TEXT[topic] or M.TEXT.summary
end

return M
