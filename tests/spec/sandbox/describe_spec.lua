-- sdk/sandbox/describe (issue #14). Pure Lua; mocked records, no TTS.
local describe_mod = require("sdk.sandbox.describe")

describe("sdk/sandbox/describe", function()
    local saved
    before_each(function()
        saved = {}
        for k, v in pairs(describe_mod.LIMITS) do saved[k] = v end
    end)
    after_each(function()
        for k, v in pairs(saved) do describe_mod.LIMITS[k] = v end
    end)

    it("describes from metadata in the documented order, without coordinates", function()
        local text = describe_mod.object({
            guid = "abc123", type = "Deck", name = "Shared Deck", description = "Draw from here",
            tags = { "Cards", "Main" }, face_down = true, quantity = 12,
            contents = { count = 12, names = { "Hidden A" } }, tint = { r = 0.86, g = 0.1, b = 0.09 },
            position = { x = 12.34, y = 1.5, z = -3.21 }, buttons = { "Shuffle" },
        }, { label = "draw pile" })
        assert.equal('Shared Deck; "Draw from here"; tags: Cards, Main; deck; face down; deck of 12 cards; '
            .. "red tint; label: draw pile; buttons: #0 Shuffle", text)
        assert.is_nil(string.find(text, "12.34", 1, true))
        assert.is_nil(string.find(text, "abc123", 1, true))
        assert.is_nil(string.find(text, "Hidden A", 1, true)) -- contents names only on request
        local shown = describe_mod.object({ type = "Bag", name = "Bag", contents = { count = 2, names = { "a", "b" } } },
            { show_contents = true })
        assert.equal("Bag; bag; holds 2 items: a, b", shown)
    end)

    it("works with no name, no label and stacks", function()
        assert.equal("unnamed token", describe_mod.object({ type = "Generic" }))
        assert.equal("unnamed chip; stack of 5", describe_mod.object({ type = "Chip", quantity = 5 }))
        assert.equal("Cube; token", describe_mod.object({ name = "Cube", tint = { r = 1, g = 1, b = 1 } }))
    end)

    it("renders opaque records with nothing but type and counts", function()
        assert.equal("face-down card", describe_mod.object({ opaque = true, type = "Card", face_down = true,
            name = "LEAK", description = "LEAK", tags = { "LEAK" } }))
        assert.equal("face-down deck (7 cards)", describe_mod.object({ opaque = true, type = "Deck",
            face_down = true, contents = { count = 7 } }))
    end)

    it("names tints and ignores white", function()
        assert.equal("orange", describe_mod.tint_word({ r = 0.95, g = 0.4, b = 0.1 }))
        assert.equal("blue", describe_mod.tint_word({ r = 0.1, g = 0.5, b = 1 }))
        assert.is_nil(describe_mod.tint_word({ r = 1, g = 1, b = 1 }))
        assert.is_nil(describe_mod.tint_word({ r = "x" }))
    end)

    it("puts locations into words", function()
        assert.equal("in your hand", describe_mod.location({ hand_owner = "Red" }, "Red"))
        assert.equal("in Blue's hand", describe_mod.location({ hand_owner = "Blue" }, "Red"))
        assert.equal("held by Blue", describe_mod.location({ held_by_color = "Blue" }, "Red"))
        assert.equal("held by you", describe_mod.location({ held_by_color = "Red" }, "Red"))
        assert.equal("in Forest / Region 2", describe_mod.location({ zones = { "Forest", "Region 2" } }, "Red"))
        assert.equal("on the table", describe_mod.location({ position = { x = 1, y = 2, z = 3 } }, "Red"))
    end)

    it("caps one object's text", function()
        local text = describe_mod.object({ name = string.rep("x", 70), description = string.rep("y", 500),
            tags = { string.rep("t", 50), "b", "c", "d", "e", "f", "g" } })
        assert.is_true(#text <= describe_mod.LIMITS.max_object_text)
        assert.matches("%.%.%.$", text)
    end)

    it("lists buttons with #index; blank labels show tooltip and click function (#90)", function()
        local text = describe_mod.object({ name = "Faction Board", type = "Board", buttons = {
            { index = 0, tooltip = "Choose Alpha", click_function = "pickAlpha" },
            { index = 1, click_function = "pickBeta" },
            { index = 2, label = "Done", tooltip = "Finish" },
            { index = 3, label = "Go", tooltip = "Go" },
            { index = 4 },
        } })
        assert.equal("Faction Board; board; buttons: #0 (no label; tooltip: Choose Alpha; function: pickAlpha), "
            .. "#1 (no label; function: pickBeta), #2 Done (tooltip: Finish), #3 Go, #4 (no label)", text)
    end)

    it("bounds the button list on top of the object text", function()
        local list = {}
        for i = 1, 14 do
            list[i] = { index = i - 1, tooltip = string.rep("t", 200), click_function = string.rep("f", 200) }
        end
        local text = describe_mod.object({ name = string.rep("x", 300), buttons = list })
        local L = describe_mod.LIMITS
        assert.is_true(#text <= L.max_object_text + #"; buttons: " + L.max_buttons_text)
        local one = describe_mod.buttons({ list[1] })
        assert.is_true(#one <= L.max_button_text)
        assert.matches("and 4 more", describe_mod.buttons({ { label = "a" }, { label = "b" }, { label = "c" },
            { label = "d" }, { label = "e" }, { label = "f" }, { label = "g" }, { label = "h" }, { label = "i" },
            { label = "j" }, { label = "k" }, { label = "l" }, { label = "m" }, { label = "n" } }))
        assert.is_nil(describe_mod.buttons({}))
        -- opaque records never show buttons
        assert.equal("face-down card", describe_mod.object({ opaque = true, type = "Card", face_down = true,
            buttons = { { label = "LEAK" } } }))
    end)

    local function items(n, noun)
        local out = {}
        for i = 1, n do out[i] = { handle = noun .. "_" .. i, text = "a " .. noun, noun = noun } end
        return out
    end

    it("lists up to max_per_area objects and counts the rest", function()
        describe_mod.LIMITS.max_per_area = 3
        local mixed = items(4, "card")
        for _, it in ipairs(items(2, "token")) do mixed[#mixed + 1] = it end
        local areas, truncated = describe_mod.areas({ { location = "in Region 1", items = mixed } })
        assert.is_true(truncated)
        assert.equal(3, #areas[1].objects)
        assert.equal("and 3 more: 1 card, 2 token", areas[1].more)
    end)

    it("summarises whole areas once the total budget is spent", function()
        describe_mod.LIMITS.max_total = 40
        local areas, truncated = describe_mod.areas({
            { location = "A", items = items(2, "card") },   -- 2 x "card_i: a card" = 30 bytes
            { location = "B", items = items(5, "token") },
        })
        assert.is_true(truncated)
        assert.equal(2, #areas[1].objects)
        assert.equal("5 objects: 5 token", areas[2].summary)
        assert.is_nil(areas[2].objects)
    end)

    it("folds areas past max_areas into one summary", function()
        describe_mod.LIMITS.max_areas = 2
        local groups = {}
        for i = 1, 5 do groups[i] = { location = "Z" .. i, items = items(1, "card") } end
        local areas, truncated = describe_mod.areas(groups)
        assert.is_true(truncated)
        assert.equal(3, #areas)
        assert.equal("elsewhere (3 more areas)", areas[3].location)
        assert.equal("3 objects: 3 card", areas[3].summary)
    end)

    it("keeps a large table within the total budget", function()
        local groups = {}
        for i = 1, 60 do groups[i] = { location = "Zone " .. i, items = items(40, "card") } end
        local areas = describe_mod.areas(groups)
        local total = 0
        for _, a in ipairs(areas) do
            for _, line in ipairs(a.objects or {}) do total = total + #line end
        end
        assert.is_true(total <= describe_mod.LIMITS.max_total)
        assert.is_true(#areas <= describe_mod.LIMITS.max_areas + 1)
    end)
end)
