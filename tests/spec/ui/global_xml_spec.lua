-- Static checks of mod/global.xml against sdk/ui/host_panel.lua. These read
-- the XML as text; they do not show how TTS renders it (manual in-game check,
-- docs/user-guide/host-setup.md).

local host_panel = require("sdk.ui.host_panel")
local seats = require("sdk.ui.seats")
local generic_section = require("sdk.ui.generic_section")

local function read_xml()
    local fh = assert(io.open("mod/global.xml", "r"))
    local text = fh:read("*a")
    fh:close()
    return text
end

-- Each element's opening tag: { tag = "Button", attrs = { id = ..., ... } }.
local function elements(xml)
    local list = {}
    xml = xml:gsub("<!%-%-.-%-%->", "")
    for tag, body in xml:gmatch("<(%a+)(.-)/?>") do
        local attrs = {}
        for k, v in body:gmatch('([%w_]+)="([^"]*)"') do attrs[k] = v end
        list[#list + 1] = { tag = tag, attrs = attrs }
    end
    return list
end

describe("mod/global.xml", function()
    local xml, els, by_id

    setup(function()
        xml = read_xml()
        els = elements(xml)
        by_id = {}
        for _, e in ipairs(els) do
            if e.attrs.id then
                assert.is_nil(by_id[e.attrs.id], "duplicate id " .. e.attrs.id)
                by_id[e.attrs.id] = e
            end
        end
    end)

    it("has every element the controller renders", function()
        for name, id in pairs(host_panel.IDS) do
            assert.is_table(by_id[id], name .. " (" .. id .. ") missing")
        end
        for _, seat in ipairs(seats.DEFAULT_SEATS) do
            for field, id in pairs(host_panel.seat_ids(seat)) do
                assert.is_table(by_id[id], seat .. " " .. field .. " missing")
            end
        end
    end)

    it("covers every element id the controller's first render touches", function()
        local ui = { set_attribute = function() end, set_value = function() end }
        local panel = host_panel.new({ ui = ui, version = { describe = function() return "v" end } })
        for id in pairs(panel:desired()) do
            assert.is_table(by_id[id], id .. " is rendered but not in global.xml")
        end
    end)

    it("puts the toggle top centre below the menu bar, clear of the player list (#85)", function()
        assert.equal("UpperCenter", by_id.mm_toggle.attrs.rectAlignment)
        assert.equal("0 -110", by_id.mm_toggle.attrs.offsetXY)
    end)

    it("generic window height in the XML matches the unfolded height in Lua (#88)", function()
        assert.equal(tostring(generic_section.FULL_HEIGHT), by_id.mm_gen_root.attrs.height)
    end)

    it("is host only: toggle and panel use visibility=Host, never Admin (audit D10)", function()
        assert.equal("Host", by_id.mm_toggle.attrs.visibility)
        assert.equal("Host", by_id.mm_panel.attrs.visibility)
        assert.equal("false", by_id.mm_panel.attrs.active)
        assert.is_nil(xml:find('visibility="[^"]*Admin'))
        -- every top-level element is host only
        local stripped = xml:gsub("<!%-%-.-%-%->", ""):gsub("<Defaults>.-</Defaults>", "")
        local depth, top = 0, {}
        for close, tag, body, selfclose in stripped:gmatch("<(/?)(%a+)([^>]-)(/?)>") do
            if close == "/" then
                depth = depth - 1
            else
                if depth == 0 then top[#top + 1] = body end
                if selfclose ~= "/" then depth = depth + 1 end
            end
            assert.is_true(tag ~= nil)
        end
        assert.equal(3, #top) -- toggle, panel, generic-game window (#16)
        for _, body in ipairs(top) do
            assert.truthy(body:find('visibility="Host"', 1, true), body)
        end
    end)

    it("wires buttons to mmUiClick and inputs to onEndEdit only (audit UI-4)", function()
        assert.is_nil(xml:find("onValueChanged"))
        for _, e in ipairs(els) do
            if not e.attrs.id then -- <Defaults> entries carry no id or handler
                assert.is_nil(e.attrs.onClick or e.attrs.onEndEdit)
            elseif e.tag == "Button" then
                assert.equal("mmUiClick", e.attrs.onClick, e.attrs.id)
            elseif e.tag == "InputField" then
                local expected = e.attrs.id == host_panel.IDS.key and "mmUiKeyEndEdit" or "mmUiEndEdit"
                assert.equal(expected, e.attrs.onEndEdit, e.attrs.id)
            end
        end
    end)

    it("holds no key value and no masking attribute that would imply safety (audit D11)", function()
        local key = by_id[host_panel.IDS.key]
        assert.is_nil(key.attrs.text)
        assert.is_nil(key.attrs.contentType)
        assert.equal("false", by_id[host_panel.IDS.key_row].attrs.active)
    end)

    it("reserves a container for the #37 Connect a model flow", function()
        local slot = by_id[host_panel.IDS.connect_slot]
        assert.equal("false", slot.attrs.active)
    end)

    it("keeps the disputed-moves section (#9) hidden until a move waits for the host", function()
        assert.equal("false", by_id.mm_adj_root.attrs.active)
        for i = 1, 3 do
            local row = by_id["mm_adj_row_" .. i]
            assert.is_table(row, "row " .. i .. " missing")
            assert.equal("HorizontalLayout", row.tag)
            assert.equal("false", row.attrs.active)
            assert.is_table(by_id["mm_adj_text_" .. i])
            for _, verb in ipairs({ "accept", "revert" }) do
                local button = by_id["mm_adj_" .. verb .. "_" .. i]
                assert.is_table(button, verb .. " button " .. i .. " missing")
                assert.equal("Button", button.tag)
                assert.equal("mmUiClick", button.attrs.onClick, verb .. " button " .. i)
            end
        end
        assert.equal("false", by_id.mm_adj_more.attrs.active)
        assert.equal("false", by_id.mm_adj_status.attrs.active)
    end)

    it("has the generic-game window (#16): host only, hidden until generic mode renders it", function()
        local root = by_id[generic_section.IDS.root]
        assert.equal("Host", root.attrs.visibility)
        assert.equal("false", root.attrs.active)
        for _, id in ipairs(generic_section.all_ids()) do
            assert.is_table(by_id[id], id .. " missing")
        end
        for i = 1, generic_section.QUESTION_ROWS do
            assert.equal("mmUiEndEdit", by_id[generic_section.question_ids(i).answer].attrs.onEndEdit)
        end
    end)
end)
