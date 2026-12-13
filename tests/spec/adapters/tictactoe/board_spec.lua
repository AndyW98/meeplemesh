-- Unit tests for adapters/tictactoe/board.lua (pure geometry, no TTS involved).

local layout = require("adapters.tictactoe.board")

describe("adapters/tictactoe/board layout", function()
    it("maps every cell centre back to its cell", function()
        for cell = 1, 9 do
            local p = layout.cell_position(cell)
            assert.equal(cell, layout.cell_at(p.x, p.z))
            assert.equal(cell, layout.cell_at(p.x + 1.0, p.z - 1.0))
        end
    end)

    it("numbers cells row by row from the top left", function()
        local c1, c3, c7 = layout.cell_position(1), layout.cell_position(3), layout.cell_position(7)
        assert.is_true(c1.x < c3.x)            -- left to right
        assert.is_true(c1.z > c7.z)            -- top (far, +z) to bottom
        assert.equal(c1.z, c3.z)
    end)

    it("refuses positions off the grid, on a cell edge or not numbers", function()
        local s = layout.SPACING
        assert.is_nil(layout.cell_at(5 * s, 0))
        assert.is_nil(layout.cell_at(0, -5 * s))
        assert.is_nil(layout.cell_at(s / 2, 0))           -- the edge between two cells
        assert.is_nil(layout.cell_at(0 / 0, 0))
        assert.is_nil(layout.cell_at(math.huge, 0))
        assert.is_nil(layout.cell_at("1", 0))
        assert.is_nil(layout.cell_at(nil, nil))
    end)

    it("gives every piece a home slot off the grid", function()
        for _, id in ipairs(layout.all_piece_ids()) do
            local h = layout.home_position(id)
            assert.is_nil(layout.cell_at(h.x, h.z), id)
            assert.same(h, layout.target_position(id, 0))
        end
        assert.same(layout.cell_position(4), layout.target_position("o2", 4))
    end)

    it("leaves room between home slots for the scaled pieces (#104)", function()
        -- MOCK: the Chess_Pawn base width is not measured in TTS; assume at most 1 unit at scale 1.
        for _, mark in ipairs({ "X", "O" }) do
            local ids, width = layout.piece_ids(mark), layout.PIECE_TYPES[mark].scale.x
            for i = 2, #ids do
                local a, b = layout.home_position(ids[i - 1]), layout.home_position(ids[i])
                assert.equal(a.x, b.x)
                assert.is_true(math.abs(a.z - b.z) - width >= 0.5, mark .. " slots too close")
            end
        end
    end)

    it("has 5 X pieces and 4 O pieces with parseable ids", function()
        assert.same({ "x1", "x2", "x3", "x4", "x5" }, layout.piece_ids("X"))
        assert.same({ "o1", "o2", "o3", "o4" }, layout.piece_ids("O"))
        assert.same({ "X", 2 }, { layout.parse_piece("x2") })
        for _, bad in ipairs({ "x0", "x6", "o5", "cell1", "game", "X1", 3 }) do
            assert.is_nil(layout.parse_piece(bad), tostring(bad))
        end
    end)

    it("describes only basic built-in objects: no URLs, no custom assets", function()
        local allowed = { BlockSquare = true, Chess_Pawn = true }
        local objects = layout.objects()
        assert.equal(18, #objects) -- 9 tiles + 9 pieces
        for _, o in ipairs(objects) do
            assert.is_true(allowed[o.type], o.type)
            for k, v in pairs(o) do
                if type(v) == "string" then
                    assert.is_nil(v:lower():find("http", 1, true), k)
                    assert.is_nil(v:lower():find("custom", 1, true), k)
                end
            end
            assert.equal(o.key, layout.key_from_memo(o.memo))
        end
    end)

    it("reads only its own memos", function()
        assert.is_nil(layout.key_from_memo("mm_ttt:cell0"))
        assert.is_nil(layout.key_from_memo("mm_ttt:x9"))
        assert.is_nil(layout.key_from_memo("other:x1"))
        assert.is_nil(layout.key_from_memo(nil))
        assert.equal("cell9", layout.key_from_memo("mm_ttt:cell9"))
    end)
end)
