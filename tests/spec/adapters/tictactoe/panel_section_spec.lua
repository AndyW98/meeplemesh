-- Unit tests for adapters/tictactoe/panel_section.lua and its elements in
-- mod/global.xml (pure Lua; the XML is read as text, not rendered).

local section_mod = require("adapters.tictactoe.panel_section")

local function make(status)
    local calls = {}
    local section = section_mod.new({
        status = function() return status end,
        new_game = function() calls[#calls + 1] = "new" end,
        toggle_ai = function() calls[#calls + 1] = "ai" end,
        retry = function() calls[#calls + 1] = "retry"; error("boom") end,
    })
    return section, calls
end

describe("adapters/tictactoe/panel_section", function()
    it("owns only mm_ttt_ ids and routes its three buttons", function()
        local section, calls = make({ game = "g", ai = "a" })
        assert.is_true(section.owns("mm_ttt_new"))
        assert.is_false(section.owns("mm_adj_accept_1"))
        assert.is_false(section.owns(nil))
        section.on_click(nil, nil, "mm_ttt_new")
        section.on_click(nil, nil, "mm_ttt_ai")
        section.on_click(nil, nil, "mm_ttt_retry") -- a raising handler is contained
        section.on_click(nil, nil, "mm_ttt_unknown")
        assert.same({ "new", "ai", "retry" }, calls)
    end)

    it("renders status, the AI button label and the retry button", function()
        local section = make({ game = "Game 1: X to move (White)", ai = "AI running.", ai_running = true,
            can_retry = false })
        local d = {}
        section.render(nil, d)
        assert.equal("true", d.mm_ttt_root.active)
        assert.equal("Game 1: X to move (White)", d.mm_ttt_status.value)
        assert.equal("Pause AI", d.mm_ttt_ai.text)
        assert.equal("#CCCCCC", d.mm_ttt_ai_status.color)
        assert.equal("false", d.mm_ttt_retry.active)
        section = make({ game = string.rep("x", 500), ai = "", ai_level = "warning", ai_running = false,
            can_retry = true })
        d = {}
        section.render(nil, d)
        assert.equal("Start AI", d.mm_ttt_ai.text)
        assert.equal("#FFC857", d.mm_ttt_ai_status.color) -- the host has to act (#57)
        assert.equal("true", d.mm_ttt_retry.active)
        assert.equal(160, #d.mm_ttt_status.value)
    end)

    it("hides itself while there is no game", function()
        local section = make(nil)
        local d = {}
        section.render(nil, d)
        assert.equal("false", d.mm_ttt_root.active)
    end)

    it("has every element in mod/global.xml, buttons wired to mmUiClick", function()
        local fh = assert(io.open("mod/global.xml", "r"))
        local xml = fh:read("*a")
        fh:close()
        for name, id in pairs(section_mod.IDS) do
            local tag = xml:match("<(%a+)[^>]-id=\"" .. id .. "\"")
            assert.is_string(tag, name .. " (" .. id .. ") missing")
            if id == "mm_ttt_new" or id == "mm_ttt_ai" or id == "mm_ttt_retry" then
                assert.equal("Button", tag)
                assert.truthy(xml:find("id=\"" .. id .. "\"[^>]-onClick=\"mmUiClick\""), id)
            end
        end
        assert.truthy(xml:find('id="mm_ttt_root" active="false"', 1, true))
    end)
end)
