-- Unit tests for adapters/tictactoe/rules.lua (pure Lua, no TTS involved).

local rules = require("adapters.tictactoe.rules")

local function board_from(text)
    -- "XO.|...|..X" style: 9 characters, "." empty, "|" ignored.
    local b = {}
    for ch in text:gsub("|", ""):gmatch(".") do b[#b + 1] = ch == "." and "" or ch end
    assert(#b == 9, "board text needs 9 cells")
    return b
end

describe("adapters/tictactoe/rules", function()
    it("lists exactly the 8 winning lines (3 rows, 3 columns, 2 diagonals)", function()
        assert.equal(8, #rules.LINES)
        local seen = {}
        for _, line in ipairs(rules.LINES) do
            table.sort(line)
            local key = table.concat(line, ",")
            assert.is_nil(seen[key], "duplicate line " .. key)
            seen[key] = true
        end
        for _, key in ipairs({ "1,2,3", "4,5,6", "7,8,9", "1,4,7", "2,5,8", "3,6,9", "1,5,9", "3,5,7" }) do
            assert.is_true(seen[key], key)
        end
    end)

    for i, line in ipairs(rules.LINES) do
        for _, mark in ipairs({ "X", "O" }) do
            it("detects a win for " .. mark .. " on line " .. i .. " (" .. table.concat(line, "-") .. ")", function()
                local b = rules.empty_board()
                for _, c in ipairs(line) do b[c] = mark end
                local status, winner, index = rules.outcome(b)
                assert.equal("won", status)
                assert.equal(mark, winner)
                assert.equal(i, index)
            end)
        end
    end

    it("is still playing with an empty or unfinished board", function()
        assert.equal("playing", (rules.outcome(rules.empty_board())))
        assert.equal("playing", (rules.outcome(board_from("XO.|.X.|..O"))))
    end)

    it("does not count a line of mixed marks", function()
        assert.equal("playing", (rules.outcome(board_from("XXO|...|..."))))
    end)

    it("calls a full board without a line a draw", function()
        local status, winner, line = rules.outcome(board_from("XOX|XOO|OXX"))
        assert.equal("draw", status)
        assert.is_nil(winner)
        assert.is_nil(line)
    end)

    it("prefers a win over a draw when the last mark completes a line on a full board", function()
        assert.equal("won", (rules.outcome(board_from("XOX|OXO|OXX"))))
    end)

    it("knows the other mark, cell numbers and free cells", function()
        assert.equal("O", rules.other("X"))
        assert.equal("X", rules.other("O"))
        assert.is_nil(rules.other("Z"))
        for _, bad in ipairs({ 0, 10, 1.5, -1, 0 / 0, "5", math.huge }) do
            assert.is_false(rules.is_cell(bad), tostring(bad))
        end
        for c = 1, 9 do assert.is_true(rules.is_cell(c)) end
        assert.same({ 3, 4, 7, 8 }, rules.free_cells(board_from("XO.|.XO|..X")))
    end)

    it("renders rows with dots for empty cells", function()
        assert.same({ "X O .", ". X O", ". . X" }, rules.rows(board_from("XO.|.XO|..X")))
    end)

    it("serves short original rules text by topic, defaulting to the summary", function()
        for _, topic in ipairs(rules.TOPICS) do
            local text = rules.text(topic)
            assert.is_string(text)
            assert.is_true(#text > 40 and #text < 800, topic)
        end
        assert.equal(rules.text("summary"), rules.text("nope"))
        assert.equal(rules.text("summary"), rules.text(nil))
        assert.truthy(rules.text("actions"):find('{"cell": 5}', 1, true))
    end)
end)
