-- adapters/tictactoe/board.lua: table layout of the tic-tac-toe board (issue #10).
--
--   local layout = require("adapters.tictactoe.board")
--   layout.cell_position(5)          -- { x, y, z } of the centre of cell 5
--   layout.cell_at(x, z)             -- cell number under a table position, or nil
--   layout.home_position("x3")       -- where piece x3 waits while it is not on the grid
--   layout.target_position(id, cell) -- cell centre, or the home slot when cell == 0
--   layout.objects()                 -- every board object: grid tiles and pieces
--
-- Pure geometry and object descriptions; no TTS calls. The TTS side
-- (adapters/tictactoe/tts_board.lua) spawns and moves objects from these
-- descriptions. Every object is a basic built-in TTS object type (Base:
-- spawnObject `type`, names from the TTS API docs "Built-in Object" page):
-- no Workshop asset, no image or model URL. The grid is 9 flattened, locked
-- BlockSquare tiles; X pieces are BlockSquare cubes and O pieces Chess_Pawn
-- figures, tinted, so they differ by shape as well as colour.
--
-- Positions are in TTS world units around ORIGIN. The table height and the
-- look of the pieces are not checked in TTS yet (owner checklist #11).
--
-- Pure Lua 5.2 / MoonSharp safe.

local rules = require("adapters.tictactoe.rules")

local M = {}

M.ORIGIN = { x = 0, y = 1.5, z = 0 }
M.SPACING = 2.5     -- distance between cell centres
M.TOLERANCE = 1.15  -- how far from a cell centre a drop still counts (< SPACING / 2)
M.HOME_X = 6.5      -- X pieces wait at -HOME_X, O pieces at +HOME_X
-- Distance between home slots. 2.0, not 1.5 (#104): an O pawn at scale 1.4
-- left little room to its neighbour, and a pawn tipped over in its slot after
-- spawning and after New game on a live table (owner report, v1.6.0). The
-- physical cause was not isolated; tts_board also stands tipped pieces up.
M.HOME_STEP = 2.0
M.MEMO_PREFIX = "mm_ttt:"

M.PIECE_TYPES = {
    X = { type = "BlockSquare", scale = { x = 0.8, y = 0.8, z = 0.8 }, tint = { r = 0.85, g = 0.2, b = 0.2 } },
    O = { type = "Chess_Pawn", scale = { x = 1.4, y = 1.4, z = 1.4 }, tint = { r = 0.2, g = 0.4, b = 0.9 } },
}
M.TILE = { type = "BlockSquare", scale = { x = 2.3, y = 0.2, z = 2.3 }, tint = { r = 0.75, g = 0.75, b = 0.7 } }

--- Piece entity ids of a mark, in order: x1..x5 or o1..o4.
function M.piece_ids(mark)
    local out = {}
    local prefix = string.lower(mark)
    for i = 1, rules.PIECES[mark] do out[i] = prefix .. i end
    return out
end

--- Every piece entity id, X first.
function M.all_piece_ids()
    local out = {}
    for _, mark in ipairs(rules.MARKS) do
        for _, id in ipairs(M.piece_ids(mark)) do out[#out + 1] = id end
    end
    return out
end

--- Mark and index of a piece id ("x3" -> "X", 3), or nil.
function M.parse_piece(id)
    if type(id) ~= "string" then return nil end
    local letter, n = string.match(id, "^([xo])(%d)$")
    if not letter then return nil end
    local mark = string.upper(letter)
    n = tonumber(n)
    if n < 1 or n > rules.PIECES[mark] then return nil end
    return mark, n
end

local function finite(n)
    return type(n) == "number" and n == n and n ~= math.huge and n ~= -math.huge
end

--- Centre of a cell (1..9) as { x, y, z }.
function M.cell_position(cell)
    assert(rules.is_cell(cell), "cell must be 1..9")
    local row = math.floor((cell - 1) / 3) -- 0 = top row
    local col = (cell - 1) % 3             -- 0 = left column
    return {
        x = M.ORIGIN.x + (col - 1) * M.SPACING,
        y = M.ORIGIN.y,
        z = M.ORIGIN.z + (1 - row) * M.SPACING,
    }
end

--- The cell under table position (x, z), or nil when it is off the grid or
-- too close to a cell edge to tell.
function M.cell_at(x, z)
    if not finite(x) or not finite(z) then return nil end
    local fx = (x - M.ORIGIN.x) / M.SPACING + 1 -- 0..2 across the columns
    local fz = 1 - (z - M.ORIGIN.z) / M.SPACING -- 0..2 down the rows
    local col = math.floor(fx + 0.5)
    local row = math.floor(fz + 0.5)
    if col < 0 or col > 2 or row < 0 or row > 2 then return nil end
    local cell = row * 3 + col + 1
    local centre = M.cell_position(cell)
    if math.abs(x - centre.x) > M.TOLERANCE or math.abs(z - centre.z) > M.TOLERANCE then return nil end
    return cell
end

--- Home slot of a piece while it is not on the grid.
function M.home_position(id)
    local mark, n = M.parse_piece(id)
    assert(mark, "not a piece id")
    local side = mark == "X" and -1 or 1
    return {
        x = M.ORIGIN.x + side * M.HOME_X,
        y = M.ORIGIN.y,
        z = M.ORIGIN.z + (3 - n) * M.HOME_STEP,
    }
end

--- Where a piece belongs: its cell centre, or its home slot for cell 0.
function M.target_position(id, cell)
    if cell == 0 or cell == nil then return M.home_position(id) end
    return M.cell_position(cell)
end

--- Descriptions of every board object: { key, memo, type, scale, tint,
-- name, locked, position }. key is the piece entity id ("x1") or "cell<n>"
-- for a grid tile. Tiles are decoration (locked, not interactable, not in
-- the board registry); pieces are mapped to sdk/state entities.
function M.objects()
    local out = {}
    for cell = 1, rules.CELLS do
        local p = M.cell_position(cell)
        out[#out + 1] = {
            key = "cell" .. cell,
            memo = M.MEMO_PREFIX .. "cell" .. cell,
            type = M.TILE.type,
            scale = M.TILE.scale,
            tint = M.TILE.tint,
            name = "Cell " .. cell,
            locked = true,
            piece = false,
            position = { x = p.x, y = p.y - 0.4, z = p.z },
        }
    end
    for _, id in ipairs(M.all_piece_ids()) do
        local mark = M.parse_piece(id)
        local spec = M.PIECE_TYPES[mark]
        out[#out + 1] = {
            key = id,
            memo = M.MEMO_PREFIX .. id,
            type = spec.type,
            scale = spec.scale,
            tint = spec.tint,
            name = mark,
            locked = false,
            piece = true,
            position = M.home_position(id),
        }
    end
    return out
end

--- The board-object key named by an object's memo ("mm_ttt:x1" -> "x1"), or nil.
function M.key_from_memo(memo)
    if type(memo) ~= "string" then return nil end
    if string.sub(memo, 1, #M.MEMO_PREFIX) ~= M.MEMO_PREFIX then return nil end
    local key = string.sub(memo, #M.MEMO_PREFIX + 1)
    if M.parse_piece(key) then return key end
    local cell = string.match(key, "^cell(%d)$")
    if cell and rules.is_cell(tonumber(cell)) then return key end
    return nil
end

return M
