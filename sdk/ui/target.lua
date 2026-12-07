-- sdk/ui/target.lua: where the host panel lives (issue #66).
--
--   local ui_target = require("sdk.ui.target")
--   local t = ui_target.global_owned()                 -- Global script + pasted mod/global.xml
--   local t = ui_target.new({ strategy = "global_merge", ui = UI, owner = self.getGUID(),
--                             panel = xml_list })
--   local t = ui_target.new({ strategy = "object", object_ui = self.UI, panel = xml_list })
--   t:install()  -> true | (false, reason)      t:remove()
--   t.set_attribute(id, attr, value)            t.set_value(id, value)   (sdk/ui/host_panel's `ui`)
--
-- Strategies:
--   global_owned  The Global script owns the Global UI (a game built for
--                 MeepleMesh, mod/global.xml pasted by the host). Only
--                 UI.setAttribute / UI.setValue (audit UI-6). install() does
--                 nothing.
--   global_merge  The controller object beside an existing mod: ADD one
--                 host-only wrapper panel (id M.WRAPPER_ID, every id inside
--                 starts with "mm") to the Global UI the mod already has,
--                 via UI.getXmlTable / UI.setXmlTable, keeping every
--                 original element. It never calls UI.setXml, refuses to
--                 install when the mod's UI cannot be read completely or
--                 already uses one of the panel's ids, and remove() takes
--                 out exactly the wrapper. Updates touch only "mm" ids.
--   object        The panel on the controller object's own UI (self.UI).
--                 Never touches the Global UI.
--
-- UNVERIFIED (official API site not reachable; owner desktop probe P12):
--   * UI.getXmlTable / UI.setXmlTable from an object script read and replace
--     the Global UI (C3, C4), and the table round-trips every attribute;
--   * a Global UI element calls an object function as "<GUID>/<function>";
--   * the wrapper (full screen, transparent, raycastTarget="false") lets
--     clicks through to the table and lays out its children like the screen;
--   * self.UI.setXmlTable on a plain object shows the panel on it, and
--     visibility="Host" hides it from other players (C1, C2);
--   * set_attribute right after setXmlTable may be lost until TTS rebuilt
--     the UI, so the controller re-sends everything a few frames later.
--
-- No TTS globals are read here except through the injected UI instances
-- (global_owned reads the global UI at call time, like mod/global.lua did).

local tts_api = require("sdk.tts_api")
local xml = require("sdk.ui.xml")

local M = {}

M.WRAPPER_ID = "mm_host_wrapper"
M.ID_PREFIX = "mm"
M.STRATEGIES = { global_merge = true, object = true }

-- Attributes of the one wrapper panel added to a UI MeepleMesh does not own.
-- All UNVERIFIED (P12): percentage sizes, raycastTarget, object placement.
M.WRAPPER_ATTRIBUTES = {
    global_merge = {
        id = M.WRAPPER_ID, visibility = "Host", width = "100%", height = "100%",
        color = "#00000000", raycastTarget = "false",
    },
    object = {
        id = M.WRAPPER_ID, visibility = "Host", width = "720", height = "900",
        position = "0 0 -60", rotation = "0 0 180", scale = "0.2 0.2 0.2", color = "#00000000",
    },
}

local function owned_id(id)
    return type(id) == "string" and id:sub(1, #M.ID_PREFIX) == M.ID_PREFIX
end

--- The Global script's own UI (mod/global.lua). The nil check only matters
-- outside TTS (unit tests that don't stub UI).
function M.global_owned()
    return {
        strategy = "global_owned",
        install = function() return true end,
        remove = function() end,
        set_attribute = function(id, attr, value)
            if UI then UI.setAttribute(id, attr, value) end
        end,
        set_value = function(id, value)
            if UI then UI.setValue(id, value) end
        end,
    }
end

local function call(ui, method, ...)
    local f = tts_api.field(ui, method)
    if type(f) ~= "function" then return false, "UI has no " .. method end
    return pcall(f, ...)
end

-- The existing elements without our wrapper (top level only: we only ever
-- add it there). Returns (list, removed_count).
local function without_wrapper(list)
    local out, removed = {}, 0
    for _, el in ipairs(list) do
        if type(el) == "table" and el.attributes and el.attributes.id == M.WRAPPER_ID then
            removed = removed + 1
        else
            out[#out + 1] = el
        end
    end
    return out, removed
end

--- New UI target for the controller. options: strategy ("global_merge" or
-- "object"), panel (element list from sdk/ui/xml.parse), ui (Global UI,
-- global_merge), owner (the controller's GUID, global_merge), object_ui
-- (self.UI, object). Returns (target) or (nil, reason).
function M.new(options)
    options = options or {}
    local strategy = options.strategy
    if not M.STRATEGIES[strategy] then return nil, "unknown UI strategy " .. tostring(strategy) end
    if type(options.panel) ~= "table" or #options.panel == 0 then return nil, "panel XML is missing" end
    local ui = options.object_ui
    if strategy == "global_merge" then ui = options.ui end
    if not tts_api.is_api(ui) then return nil, "no UI instance for " .. strategy end
    if strategy == "global_merge" and (type(options.owner) ~= "string" or options.owner == "") then
        return nil, "global_merge needs the controller's GUID"
    end

    -- Our panel: defaults resolved (a <Defaults> block would restyle the
    -- mod's elements), handlers routed to the controller (global_merge), all
    -- inside one wrapper.
    local children = xml.inline_defaults(options.panel)
    if strategy == "global_merge" then xml.route_handlers(children, options.owner) end
    local wrapper_attrs = {}
    for k, v in pairs(M.WRAPPER_ATTRIBUTES[strategy]) do wrapper_attrs[k] = v end
    local wrapper = { tag = "Panel", attributes = wrapper_attrs, children = children }
    local panel_ids = xml.ids({ wrapper })
    for id in pairs(panel_ids) do
        if not owned_id(id) then return nil, "panel id " .. id .. " does not start with " .. M.ID_PREFIX end
    end

    local t = { strategy = strategy, installed = false, ui = ui }

    --- Add the panel. Returns true or (false, reason); on false nothing was changed.
    function t.install()
        if strategy == "object" then
            local ok, err = call(ui, "setXmlTable", { wrapper })
            if not ok then return false, "object UI: " .. tostring(err) end
            t.installed = true
            return true
        end
        local ok, current = call(ui, "getXmlTable")
        if not ok then return false, "Global UI could not be read: " .. tostring(current) end
        if current == nil then current = {} end
        if type(current) ~= "table" then return false, "Global UI could not be read" end
        -- Cross-check: XML text but no elements means the table read is incomplete.
        local okx, text = call(ui, "getXml")
        if #current == 0 and okx and type(text) == "string" and text:find("<%a") then
            return false, "Global UI could not be read completely"
        end
        local kept = without_wrapper(current) -- a previous load's panel (rewind)
        for id in pairs(xml.ids(kept)) do
            if panel_ids[id] then return false, "the mod's UI already uses the id " .. id end
        end
        local merged = {}
        for i, el in ipairs(kept) do merged[i] = el end
        merged[#merged + 1] = wrapper
        local oks, err = call(ui, "setXmlTable", merged)
        if not oks then return false, "Global UI could not be updated: " .. tostring(err) end
        t.installed = true
        return true
    end

    --- Take the panel out again, keeping everything else. Returns true or (false, reason).
    function t.remove()
        t.installed = false
        if strategy == "object" then
            local ok, err = call(ui, "setXmlTable", {})
            if not ok then return false, tostring(err) end
            return true
        end
        local ok, current = call(ui, "getXmlTable")
        if not ok or type(current) ~= "table" then return false, "Global UI could not be read" end
        local kept, removed = without_wrapper(current)
        if removed == 0 then return true end
        local oks, err = call(ui, "setXmlTable", kept)
        if not oks then return false, tostring(err) end
        return true
    end

    -- host_panel's ui adapter. Only our own ids, only while installed: the
    -- mod's elements are never touched.
    function t.set_attribute(id, attr, value)
        if t.installed and owned_id(id) then call(ui, "setAttribute", id, attr, value) end
    end

    function t.set_value(id, value)
        if t.installed and owned_id(id) then call(ui, "setValue", id, value) end
    end

    return t
end

return M
