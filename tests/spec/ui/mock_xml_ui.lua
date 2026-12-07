-- MOCK: a TTS UI instance with an XML table (UI.getXml / getXmlTable /
-- setXml / setXmlTable / setAttribute / setValue). NOT the real TTS API: how
-- TTS round-trips the table, and when a rebuilt UI takes attribute changes,
-- is UNVERIFIED (probe P12 C3/C4). Used by the #66 specs.
--
--   local mock_ui = require("tests.spec.ui.mock_xml_ui")
--   local ui = mock_ui.new(original_list)     -- the mod's own Global UI
--   ui.instance                               -- a userdata, as in TTS
--   ui.calls, ui.list, ui.attributes, ui.values

local tts = require("tts")

local M = { MOCK = true }

local function copy(list)
    local out = {}
    for i, el in ipairs(list or {}) do
        local attrs = {}
        for k, v in pairs(el.attributes or {}) do attrs[k] = v end
        out[i] = { tag = el.tag, attributes = attrs, children = copy(el.children), value = el.value }
    end
    return out
end
M.copy = copy

local function find(list, id)
    for _, el in ipairs(list or {}) do
        if el.attributes and el.attributes.id == id then return el end
        local hit = find(el.children, id)
        if hit then return hit end
    end
    return nil
end
M.find = find

--- options: xml_text (what getXml returns; default a marker when the list
-- is not empty), unreadable (getXmlTable raises), table_result (override
-- what getXmlTable returns).
function M.new(list, options)
    options = options or {}
    local ui = { list = copy(list), calls = {}, attributes = {}, values = {} }
    local api = {}
    local function record(fn, ...) ui.calls[#ui.calls + 1] = { fn = fn, args = { ... } } end
    function api.getXmlTable()
        record("getXmlTable")
        if options.unreadable then error("not readable") end
        if options.table_result ~= nil then return options.table_result end
        return copy(ui.list)
    end
    function api.getXml()
        record("getXml")
        if options.xml_text ~= nil then return options.xml_text end
        return #ui.list > 0 and "<Panel/>" or ""
    end
    function api.setXmlTable(t)
        record("setXmlTable", t)
        ui.list = copy(t)
    end
    function api.setXml(text)
        record("setXml", text)
        ui.list = {}
    end
    function api.setAttribute(id, attr, value)
        record("setAttribute", id, attr, value)
        local el = find(ui.list, id)
        if el then el.attributes[attr] = tostring(value) end
        ui.attributes[id] = ui.attributes[id] or {}
        ui.attributes[id][attr] = value
        return el ~= nil
    end
    function api.setValue(id, value)
        record("setValue", id, value)
        ui.values[id] = value
        return true
    end
    ui.instance = tts.userdata(api)
    function ui.count(fn)
        local n = 0
        for _, c in ipairs(ui.calls) do if c.fn == fn then n = n + 1 end end
        return n
    end
    return ui
end

--- A mod's own Global UI (stand-in for an existing mod's XML).
function M.mod_ui()
    return {
        { tag = "Defaults", attributes = {}, children = {
            { tag = "Button", attributes = { fontSize = "30", colors = "mod" }, children = {} } } },
        { tag = "Panel", attributes = { id = "modScore", rectAlignment = "UpperLeft" }, children = {
            { tag = "Text", attributes = { id = "modScoreText" }, children = {}, value = "Score 0" },
            { tag = "Button", attributes = { id = "modEndTurn", onClick = "endTurn" }, children = {},
                value = "End turn" },
        } },
        { tag = "Button", attributes = { id = "modMenu", onClick = "menu" }, children = {}, value = "Menu" },
    }
end

return M
