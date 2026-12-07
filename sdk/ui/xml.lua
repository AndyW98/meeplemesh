-- sdk/ui/xml.lua: MeepleMesh's own panel XML as a TTS XML table (issue #66).
--
--   local xml = require("sdk.ui.xml")
--   local list = assert(xml.parse(panel_xml_text))
--   list = xml.inline_defaults(list)            -- no <Defaults> left
--   xml.route_handlers(list, guid)              -- onClick="mmUiClick" -> "<guid>/mmUiClick"
--
-- The controller object (mod/controller.lua) shows the host panel without a
-- pasted Global UI, so it needs the panel as the element table that
-- UI.setXmlTable / self.UI.setXmlTable take: a list of
-- { tag = "Panel", attributes = { ... }, children = { ... }, value = "text" }
-- (the shape the TTS UI docs give for getXmlTable/setXmlTable; that TTS
-- accepts exactly this shape from an object script is UNVERIFIED, probe P12
-- C1/C4).
--
-- parse() reads only the XML MeepleMesh ships (mod/global.xml, embedded in
-- the bundle at build time): elements, attributes in single or double
-- quotes, text, comments, the five named entities and numeric character
-- references. It never sees model output or the mod's XML. Malformed input
-- returns nil and a reason; nothing is executed.
--
-- Pure Lua 5.2 / MoonSharp safe (string patterns only).

local M = {}

M.MAX_DEPTH = 64

local ENTITIES = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'" }

local function utf8_char(cp)
    if cp < 0x80 then return string.char(cp) end
    if cp < 0x800 then return string.char(0xC0 + math.floor(cp / 0x40), 0x80 + cp % 0x40) end
    if cp < 0x10000 then
        return string.char(0xE0 + math.floor(cp / 0x1000), 0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
    end
    return string.char(0xF0 + math.floor(cp / 0x40000), 0x80 + math.floor(cp / 0x1000) % 0x40,
        0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
end

local function decode_entities(s)
    local bad = nil
    local out = s:gsub("&(#?[xX]?%w+);", function(name)
        if ENTITIES[name] then return ENTITIES[name] end
        local hex = name:match("^#[xX](%x+)$")
        local dec = name:match("^#(%d+)$")
        local cp = (hex and tonumber(hex, 16)) or (dec and tonumber(dec))
        if cp and cp > 0 and cp <= 0x10FFFF then return utf8_char(cp) end
        bad = name
        return ""
    end)
    if bad then return nil, "unknown entity &" .. bad .. ";" end
    return out
end

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

--- Parse XML text into a list of element tables. Returns (list) or (nil, reason).
function M.parse(text)
    if type(text) ~= "string" then return nil, "xml must be a string" end
    local pos, n = 1, #text
    local top = { children = {} }
    local stack = { top }
    while pos <= n do
        local lt = text:find("<", pos, true)
        local chunk = text:sub(pos, (lt or n + 1) - 1)
        if chunk:find("%S") then
            local parent = stack[#stack]
            if parent == top then return nil, "text outside an element at byte " .. pos end
            local value, err = decode_entities(trim(chunk))
            if not value then return nil, err end
            parent.value = (parent.value and (parent.value .. " ") or "") .. value
        end
        if not lt then break end
        if text:sub(lt, lt + 3) == "<!--" then
            local close = text:find("-->", lt + 4, true)
            if not close then return nil, "unterminated comment at byte " .. lt end
            pos = close + 3
        elseif text:sub(lt, lt + 1) == "<?" then
            local close = text:find("?>", lt + 2, true)
            if not close then return nil, "unterminated declaration at byte " .. lt end
            pos = close + 2
        elseif text:sub(lt, lt + 1) == "</" then
            local name, after = text:match("^</([%w_:%.%-]+)%s*>()", lt)
            if not name then return nil, "bad closing tag at byte " .. lt end
            local open = stack[#stack]
            if open == top or open.tag ~= name then
                return nil, "unexpected </" .. name .. "> at byte " .. lt
            end
            stack[#stack] = nil
            pos = after
        else
            local name, p = text:match("^<([%w_:%.%-]+)()", lt)
            if not name then return nil, "bad tag at byte " .. lt end
            local element = { tag = name, attributes = {}, children = {} }
            local closed = false
            while true do
                local ws_end = text:match("^%s*()", p)
                if text:sub(ws_end, ws_end + 1) == "/>" then
                    closed, p = true, ws_end + 2
                    break
                elseif text:sub(ws_end, ws_end) == ">" then
                    p = ws_end + 1
                    break
                end
                if ws_end == p then return nil, "bad attribute in <" .. name .. "> at byte " .. p end
                local attr, q, after = text:match("^([%w_:%.%-]+)%s*=%s*([\"'])()", ws_end)
                if not attr then return nil, "bad attribute in <" .. name .. "> at byte " .. ws_end end
                local close = text:find(q, after, true)
                if not close then return nil, "unterminated attribute " .. attr end
                local value, err = decode_entities(text:sub(after, close - 1))
                if not value then return nil, err end
                if element.attributes[attr] ~= nil then return nil, "duplicate attribute " .. attr end
                element.attributes[attr] = value
                p = close + 1
            end
            local parent = stack[#stack]
            parent.children[#parent.children + 1] = element
            if not closed then
                if #stack > M.MAX_DEPTH then return nil, "nesting too deep" end
                stack[#stack + 1] = element
            end
            pos = p
        end
    end
    if #stack > 1 then return nil, "unclosed <" .. stack[#stack].tag .. ">" end
    return top.children
end

--- Deep copy of an element list (plain tables only).
function M.copy(list)
    local out = {}
    for i, el in ipairs(list or {}) do
        local attrs = {}
        for k, v in pairs(el.attributes or {}) do attrs[k] = v end
        out[i] = { tag = el.tag, attributes = attrs, children = M.copy(el.children), value = el.value }
    end
    return out
end

--- Visit every element (depth first). fn(element, depth).
function M.walk(list, fn, depth)
    depth = depth or 1
    for _, el in ipairs(list or {}) do
        fn(el, depth)
        M.walk(el.children, fn, depth + 1)
    end
end

--- Every id in the list, as a set { [id] = true }.
function M.ids(list)
    local ids = {}
    M.walk(list, function(el)
        local id = el.attributes and el.attributes.id
        if type(id) == "string" then ids[id] = true end
    end)
    return ids
end

--- Number of elements in the list, nested ones included.
function M.count(list)
    local n = 0
    M.walk(list, function() n = n + 1 end)
    return n
end

local function split_classes(value)
    local list = {}
    for c in tostring(value or ""):gmatch("[^%s]+") do list[#list + 1] = c end
    return list
end

--- Resolve <Defaults> into each element's own attributes and drop the
-- <Defaults> blocks. Precedence (TTS UI docs, "Defaults"): the element's own
-- attributes, then its classes' defaults (later classes win), then the
-- tag's unclassed defaults. Used when the panel joins a UI it does not own:
-- a <Defaults> block there would restyle the mod's own elements. Returns a
-- new list.
function M.inline_defaults(list)
    local by_tag, by_class = {}, {}
    local rest = {}
    for _, el in ipairs(list or {}) do
        if el.tag == "Defaults" then
            for _, d in ipairs(el.children or {}) do
                local attrs = {}
                local class = nil
                for k, v in pairs(d.attributes or {}) do
                    if k == "class" then class = v else attrs[k] = v end
                end
                if class then
                    for _, c in ipairs(split_classes(class)) do
                        by_class[d.tag .. "\0" .. c] = by_class[d.tag .. "\0" .. c] or {}
                        for k, v in pairs(attrs) do by_class[d.tag .. "\0" .. c][k] = v end
                    end
                else
                    by_tag[d.tag] = by_tag[d.tag] or {}
                    for k, v in pairs(attrs) do by_tag[d.tag][k] = v end
                end
            end
        else
            rest[#rest + 1] = el
        end
    end
    local out = M.copy(rest)
    M.walk(out, function(el)
        local resolved = {}
        for k, v in pairs(by_tag[el.tag] or {}) do resolved[k] = v end
        for _, c in ipairs(split_classes(el.attributes.class)) do
            for k, v in pairs(by_class[el.tag .. "\0" .. c] or {}) do resolved[k] = v end
        end
        for k, v in pairs(el.attributes) do resolved[k] = v end
        el.attributes = resolved
    end)
    return out
end

-- Event attributes of TTS XML UI elements that name a Lua function.
M.HANDLER_ATTRIBUTES = { "onClick", "onEndEdit", "onValueChanged", "onSubmit", "onMouseEnter", "onMouseExit",
    "onMouseDown", "onMouseUp", "onElementDropped" }

--- Make every handler call the function in another script: "fn" becomes
-- "<owner>/fn" (TTS UI docs, "Attribute Events": a Global UI element calls an
-- object script's function as "<GUID>/<function>"; that this works for a
-- panel added at run time by that object is UNVERIFIED, P12). Values that
-- already name a script are left alone. Changes the list in place.
function M.route_handlers(list, owner)
    assert(type(owner) == "string" and owner ~= "", "route_handlers needs an owner")
    M.walk(list, function(el)
        for _, attr in ipairs(M.HANDLER_ATTRIBUTES) do
            local v = el.attributes[attr]
            if type(v) == "string" and v ~= "" and not v:find("/", 1, true) then
                el.attributes[attr] = owner .. "/" .. v
            end
        end
    end)
    return list
end

return M
