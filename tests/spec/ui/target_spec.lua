-- Unit tests (mocked: tests/spec/ui/mock_xml_ui.lua) for sdk/ui/target.lua (issue #66).
-- They prove, against a MOCK UI, that the mod's original Global UI elements
-- survive adding, updating and removing the MeepleMesh panel. How the real
-- TTS UI behaves is UNVERIFIED (probe P12 C3/C4).

local tts = require("tts")
local mock_ui = require("tests.spec.ui.mock_xml_ui")
local xml = require("sdk.ui.xml")
local ui_target = require("sdk.ui.target")

local function read(path)
    local fh = assert(io.open(path, "rb"))
    local text = fh:read("*a")
    fh:close()
    return text
end

local PANEL = assert(xml.parse(read("mod/global.xml")))

local function snapshot(list)
    -- The mod's elements as plain data, for exact comparisons.
    return mock_ui.copy(list)
end

local function mod_part(list)
    local out = {}
    for _, el in ipairs(list) do
        if el.attributes.id ~= ui_target.WRAPPER_ID then out[#out + 1] = el end
    end
    return out
end

describe("sdk/ui/target global_merge (mocked UI)", function()
    local ui, original

    before_each(function()
        tts.install()
        original = mock_ui.mod_ui()
        ui = mock_ui.new(original)
    end)

    after_each(function() tts.uninstall() end)

    local function merge_target(options)
        options = options or {}
        return assert(ui_target.new({ strategy = "global_merge", panel = PANEL, ui = options.ui or ui.instance,
            owner = "c0ffee" }))
    end

    it("adds one wrapper panel and keeps every original element unchanged", function()
        local t = merge_target()
        assert.is_true(t.install())
        assert.equal(#original + 1, #ui.list)
        assert.same(snapshot(original), mod_part(ui.list))
        local wrapper = ui.list[#ui.list]
        assert.equal(ui_target.WRAPPER_ID, wrapper.attributes.id)
        assert.equal("Host", wrapper.attributes.visibility)
        assert.equal(0, ui.count("setXml"))
    end)

    it("adds no <Defaults> (the mod's buttons keep their style) and routes handlers to the controller", function()
        local t = merge_target()
        assert.is_true(t.install())
        local defaults = 0
        for _, el in ipairs(ui.list) do if el.tag == "Defaults" then defaults = defaults + 1 end end
        assert.equal(1, defaults) -- the mod's own
        local wrapper = ui.list[#ui.list]
        xml.walk({ wrapper }, function(el)
            assert.not_equal("Defaults", el.tag)
            if el.attributes.onClick then assert.matches("^c0ffee/mm", el.attributes.onClick) end
            if el.attributes.onEndEdit then assert.matches("^c0ffee/mm", el.attributes.onEndEdit) end
        end)
        local toggle = mock_ui.find(ui.list, "mm_toggle")
        assert.equal("c0ffee/mmUiClick", toggle.attributes.onClick)
        assert.is_string(toggle.attributes.colors) -- the panel's own button style, inlined
        -- the mod's handlers are untouched
        assert.equal("menu", mock_ui.find(ui.list, "modMenu").attributes.onClick)
    end)

    it("updates only MeepleMesh ids", function()
        local t = merge_target()
        assert.is_true(t.install())
        local before = snapshot(mod_part(ui.list))
        t.set_attribute("mm_panel", "active", "true")
        t.set_value("mm_version", "v1")
        t.set_attribute("modScore", "active", "false")
        t.set_value("modScoreText", "hacked")
        assert.equal("true", mock_ui.find(ui.list, "mm_panel").attributes.active)
        assert.equal("v1", ui.values.mm_version)
        assert.is_nil(ui.values.modScoreText)
        assert.same(before, mod_part(ui.list))
    end)

    it("removes exactly its panel and restores the original elements", function()
        local t = merge_target()
        assert.is_true(t.install())
        t.set_attribute("mm_toggle", "text", "x")
        assert.is_true(t.remove())
        assert.same(snapshot(original), ui.list)
        -- not installed any more: updates are dropped
        local calls = #ui.calls
        t.set_attribute("mm_panel", "active", "true")
        assert.equal(calls, #ui.calls)
        assert.is_true(t.remove()) -- nothing left to remove: no write
        assert.equal(0, ui.count("setXml"))
    end)

    it("replaces its own panel on a second install (rewind) instead of adding another", function()
        assert.is_true(merge_target().install())
        assert.is_true(merge_target().install())
        assert.equal(#original + 1, #ui.list)
        assert.same(snapshot(original), mod_part(ui.list))
    end)

    it("works on a mod without any Global UI", function()
        local empty = mock_ui.new({})
        local t = merge_target({ ui = empty.instance })
        assert.is_true(t.install())
        assert.equal(1, #empty.list)
        assert.is_true(t.remove())
        assert.same({}, empty.list)
    end)

    it("refuses, changing nothing, when the Global UI cannot be read", function()
        local cases = {
            mock_ui.new(original, { unreadable = true }),
            mock_ui.new(original, { table_result = "nope" }),
            -- XML text present but the table came back empty: an incomplete read.
            mock_ui.new(original, { table_result = {}, xml_text = "<Panel id=\"modScore\"/>" }),
        }
        for _, bad in ipairs(cases) do
            local t = merge_target({ ui = bad.instance })
            local ok, err = t.install()
            assert.is_false(ok)
            assert.is_string(err)
            assert.equal(0, bad.count("setXmlTable"))
            assert.equal(0, bad.count("setXml"))
            t.set_attribute("mm_panel", "active", "true")
            assert.equal(0, bad.count("setAttribute"))
        end
    end)

    it("refuses when the mod already uses one of the panel's ids", function()
        local clash = mock_ui.mod_ui()
        clash[#clash + 1] = { tag = "Button", attributes = { id = "mm_toggle" }, children = {} }
        local u = mock_ui.new(clash)
        local ok, err = merge_target({ ui = u.instance }).install()
        assert.is_false(ok)
        assert.matches("mm_toggle", err)
        assert.equal(0, u.count("setXmlTable"))
    end)

    it("needs the controller's GUID, a panel and a UI", function()
        assert.is_nil((ui_target.new({ strategy = "global_merge", panel = PANEL, ui = ui.instance })))
        assert.is_nil((ui_target.new({ strategy = "global_merge", panel = {}, ui = ui.instance, owner = "x" })))
        assert.is_nil((ui_target.new({ strategy = "global_merge", panel = PANEL, owner = "x" })))
        -- never the object's UI in place of a missing Global UI
        assert.is_nil((ui_target.new({ strategy = "global_merge", panel = PANEL, owner = "x",
            object_ui = mock_ui.new({}).instance })))
        assert.is_nil((ui_target.new({ strategy = "object", panel = PANEL, ui = ui.instance })))
        assert.is_nil((ui_target.new({ strategy = "elsewhere", panel = PANEL, ui = ui.instance, owner = "x" })))
    end)

    it("refuses a panel whose ids do not start with mm", function()
        local bad = assert(xml.parse('<Panel id="score"/>'))
        local t, err = ui_target.new({ strategy = "global_merge", panel = bad, ui = ui.instance, owner = "x" })
        assert.is_nil(t)
        assert.matches("score", err)
    end)
end)

describe("sdk/ui/target object (mocked UI)", function()
    before_each(function() tts.install() end)
    after_each(function() tts.uninstall() end)

    it("puts the panel on the object's UI and never touches the Global UI", function()
        local global = mock_ui.new(mock_ui.mod_ui())
        local object_ui = mock_ui.new({})
        local t = assert(ui_target.new({ strategy = "object", panel = PANEL, ui = global.instance,
            object_ui = object_ui.instance }))
        assert.is_true(t.install())
        assert.equal(1, #object_ui.list)
        assert.equal(ui_target.WRAPPER_ID, object_ui.list[1].attributes.id)
        -- handlers stay local: the object's own script defines them
        assert.equal("mmUiClick", mock_ui.find(object_ui.list, "mm_toggle").attributes.onClick)
        t.set_attribute("mm_panel", "active", "true")
        assert.equal("true", mock_ui.find(object_ui.list, "mm_panel").attributes.active)
        assert.is_true(t.remove())
        assert.same({}, object_ui.list)
        assert.equal(0, #global.calls)
    end)
end)

describe("sdk/ui/target global_owned", function()
    it("only forwards updates to the Global UI", function()
        tts.install()
        local u = mock_ui.new({})
        _G.UI = u.instance
        local t = ui_target.global_owned()
        assert.is_true(t.install())
        t.set_attribute("mm_panel", "active", "true")
        t.set_value("mm_version", "v")
        assert.same({ "setAttribute", "setValue" }, { u.calls[1].fn, u.calls[2].fn })
        _G.UI = nil
        t.set_attribute("mm_panel", "active", "false") -- no UI outside TTS: ignored
        tts.uninstall()
    end)
end)
