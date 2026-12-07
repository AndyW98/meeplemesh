-- mod/controller.lua: entry point of the MeepleMesh controller OBJECT script (issue #66).
--
-- Adds MeepleMesh to an EXISTING mod: the host puts this script on one
-- object (the "MeepleMesh controller") in a LOCAL copy of the save. The mod's
-- own Global script is never edited, and its Global UI is never replaced:
-- the host panel is added beside it (or shown on the controller object
-- itself), see sdk/ui/target.lua. Games built for MeepleMesh (tic-tac-toe)
-- keep using the Global install (mod/global.lua).
--
-- The core (panel, connection, seats, queue loop, persistence) is the same
-- sdk/host/runtime.lua the Global script runs; the state lives in THIS
-- object's onSave/onLoad script state with the same secret-safe rules
-- (sdk/host/save.lua). The game mode is "generic" (sdk/host/generic_mode.lua):
-- no game rules and no tic-tac-toe code; AI seats observe the live table
-- through the sandbox adapter and play with the generic physical actions
-- (#16): the host sets whose turn it is and presses Start AI in the panel's
-- "Generic game" section; any player can object to an AI move in chat
-- ("!object", "!object N") and answer an AI question to the table
-- ("!answer <text>").
--
-- UNVERIFIED until the owner's desktop probe P12 (tools/probes/
-- p12_controller_object.lua) has run: everything about object scripts that
-- the audit does not already document, in particular showing the panel
-- (C1-C4), WebRequest from an object script (C5), object onSave/onLoad (C6),
-- object events for other objects (C7) and the host check (C8). Also
-- UNVERIFIED: that onChat runs in an object script, that its sender is a
-- Player instance with .color, and that returning nothing leaves the
-- message and other handlers alone (audit UI-12 documents the Global
-- signature only). Not yet checked in TTS at all.

local runtime_mod = require("sdk.host.runtime")
local generic_mode = require("sdk.host.generic_mode")
local ui_target = require("sdk.ui.target")
local xml = require("sdk.ui.xml")
local tts_api = require("sdk.tts_api")

-- Where the host panel goes (sdk/ui/target.lua), both UNVERIFIED (P12):
--   "global_merge"  add one host-only panel to the mod's Global UI, keeping
--                   every original element (refused when that is not
--                   possible; then "object" is used instead);
--   "object"        on the controller object itself (self.UI).
local UI_STRATEGY = "global_merge"

-- In-TTS API key entry stays OFF (audit D12, probe P07), as in the Global script.
local ALLOW_IN_TTS_KEY_ENTRY = false

-- Frames to wait before sending every panel value again after the panel
-- was added: a UI rebuilt by setXmlTable may drop attribute changes made in
-- the same frame (UNVERIFIED).
local REFRESH_FRAMES = 3

-- The panel XML (mod/global.xml), embedded by the build (tools/build/bundle.py
-- generates the module sdk.build_ui). Absent only in an unbundled copy.
local has_ui, build_ui = pcall(require, "sdk.build_ui")
local panel_list, panel_error = nil, "panel XML is not in this bundle"
if has_ui and type(build_ui) == "table" and type(build_ui.global) == "string" then
    panel_list, panel_error = xml.parse(build_ui.global)
end

local target = nil

local function say(text)
    print("[MeepleMesh] " .. text) -- host chat only (audit UI-8)
end

local function controller_guid()
    local guid = tts_api.call(self, "getGUID")
    if type(guid) ~= "string" then guid = tts_api.field(self, "guid") end
    return type(guid) == "string" and guid or nil
end

-- Put the panel up, removing the one of a previous load (rewind) first.
local function install_panel()
    if target then target.remove() end
    target = nil
    if not panel_list then
        say("The host panel could not be built (" .. tostring(panel_error) .. ").")
        return
    end
    local order = { UI_STRATEGY }
    if UI_STRATEGY ~= "object" then order[2] = "object" end
    for i, strategy in ipairs(order) do
        local t, err = ui_target.new({ strategy = strategy, panel = panel_list, ui = UI,
            object_ui = tts_api.field(self, "UI"), owner = controller_guid() })
        local ok = false
        if t then ok, err = t.install() end
        if ok then
            target = t
            if i > 1 then say("The host panel is shown on the controller object instead.") end
            return
        end
        say("The host panel could not be added (" .. strategy .. ": " .. tostring(err) .. ").")
    end
end

-- host_panel's ui adapter: whatever target is installed now.
local ui_proxy = {
    set_attribute = function(id, attr, value)
        if target then target.set_attribute(id, attr, value) end
    end,
    set_value = function(id, value)
        if target then target.set_value(id, value) end
    end,
}

local runtime = runtime_mod.new({
    ui = ui_proxy,
    mode = generic_mode.new(),
    test_connection = require("sdk.providers").test_connection,
    allow_key_entry = ALLOW_IN_TTS_KEY_ENTRY,
})

-- TTS event handlers of this object script (declared in .luacheckrc).
-- script_state is this object's own saved state (P12 C6).
function onLoad(script_state)
    install_panel()
    runtime:on_load(script_state)
    if Wait then Wait.frames(function() runtime:refresh_ui() end, REFRESH_FRAMES) end
end

function onSave()
    return runtime:on_save()
end

-- The controller is deleted: take the panel out of the mod's Global UI.
-- luacheck: globals onDestroy
function onDestroy()
    if target then target.remove() end
    target = nil
end

function onPlayerConnect(_player)
    runtime:on_player_connect()
end

function onPlayerDisconnect(player)
    runtime:on_player_disconnect(player)
end

function onPlayerChangeColor(_color)
    runtime:on_player_change_color()
end

-- Object events for any object on the table (Universal events, EVT-1..EVT-9;
-- that they fire in an object script for OTHER objects is P12 C7).
function onObjectDrop(player_color, object)
    runtime:on_object_event("onObjectDrop", player_color, object)
end

function onObjectStateChange(object, old_state_guid)
    runtime:on_object_event("onObjectStateChange", nil, object, old_state_guid)
end

-- Chat commands for every player ("!object", "!object N", "!answer ...").
-- UNVERIFIED in an object script (see the header). Returns nothing: the
-- message stays visible and the mod's own onChat still runs (EVT-14).
function onChat(message, sender)
    runtime:on_chat(message, sender)
end

-- XML UI handlers. In the merged Global UI they are routed here as
-- "<controller GUID>/mmUiClick" (sdk/ui/xml.lua route_handlers). TTS passes
-- (player, value, id); the runtime ignores everyone but the host.
-- luacheck: globals mmUiClick mmUiEndEdit mmUiKeyEndEdit
function mmUiClick(player, value, id)
    runtime:ui_click(player, value, id)
end

function mmUiEndEdit(player, value, id)
    runtime:ui_end_edit(player, value, id)
end

-- Key field: onEndEdit only, never onValueChanged (audit UI-4, D12).
function mmUiKeyEndEdit(player, value, id)
    runtime:ui_key_end_edit(player, value, id)
end
