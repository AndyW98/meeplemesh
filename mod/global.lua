-- mod/global.lua: entry point of the MeepleMesh Global script.
--
-- The build bundles this file and every module it requires into
-- build/mod/global.lua, which is what TTS loads (audit D1). Keep this file
-- thin: it wires TTS events to SDK modules. Game-specific wiring belongs in
-- an adapter entry, not here.

local version = require("sdk.version")
local host_panel = require("sdk.ui.host_panel")

-- In-TTS API key entry (audit D12): OFF until probe P07 shows that text typed
-- into a visibility="Host" InputField reaches neither the save file nor other
-- players. When on, the key is held in memory only and never saved.
local ALLOW_IN_TTS_KEY_ENTRY = false

-- ===========================================================================
-- WIRING POINT (#3 + #4): connection test provider.
-- Set this to require("sdk.providers").test_connection once issue #3 is
-- merged. Contract: test_connection(config, callback) calls callback(result)
-- exactly once, result = { ok, latency_ms, model, error = { class, message } }.
-- Until then the panel's "Test connection" button reports that the test is
-- not available in this build.
local test_connection = nil
-- ===========================================================================

local panel = nil

-- Adapter from the panel controller to TTS's runtime UI (audit UI-6). The
-- nil checks only matter outside TTS (unit tests that don't stub UI).
local ui_adapter = {
    set_attribute = function(id, attr, value)
        if UI then UI.setAttribute(id, attr, value) end
    end,
    set_value = function(id, value)
        if UI then UI.setValue(id, value) end
    end,
}

local function seated_players()
    local list = {}
    if not Player or not Player.getPlayers then return list end
    for _, p in ipairs(Player.getPlayers()) do
        list[#list + 1] = { color = p.color, name = p.steam_name }
    end
    return list
end

local function decode_state(script_state)
    if type(script_state) ~= "string" or script_state == "" or not JSON then return nil end
    local ok, data = pcall(JSON.decode, script_state)
    if ok and type(data) == "table" then return data.host_config end
    return nil
end

local function refresh_players(exclude)
    if not panel then return end
    panel:set_players(seated_players(), exclude)
    panel:render()
end

-- TTS event handlers (global by design; declared in .luacheckrc).
-- script_state is "" on a fresh game (audit SP-4). onLoad also runs on
-- rewind, which drops any in-memory key and in-flight connection test.
function onLoad(script_state)
    -- print() goes to the host's chat only (audit UI-8); log() may be public
    -- (UI-9), so it is not used for anything sensitive.
    print("[MeepleMesh] " .. version.describe() .. " loaded")
    if panel then panel:dispose() end -- rewind: drop the old panel and its key
    panel = host_panel.new({
        ui = ui_adapter,
        version = version,
        test_connection = test_connection,
        allow_key_entry = ALLOW_IN_TTS_KEY_ENTRY,
        saved = decode_state(script_state),
        players = seated_players(),
    })
    panel:render()
end

-- Global onSave runs on every save and rewind checkpoint (~10 s, SP-3): keep
-- it small. Only the non-secret settings whitelist is saved (D12, D13).
function onSave()
    if not panel or not JSON then return "" end
    return JSON.encode({ host_config = panel:saved() })
end

function onPlayerConnect(_player)
    refresh_players(nil)
end

function onPlayerDisconnect(player)
    -- The leaving player may still be listed during this event (unverified).
    refresh_players(player and player.color)
    if Wait then Wait.frames(function() refresh_players(nil) end, 1) end
end

function onPlayerChangeColor(_color)
    refresh_players(nil)
end

-- XML UI event handlers named in mod/global.xml. TTS passes
-- (player, value, id); the controller ignores everyone but the host.
-- luacheck: globals mmUiClick mmUiEndEdit mmUiKeyEndEdit
function mmUiClick(player, _value, id)
    if panel then panel:on_click(player, id) end
end

function mmUiEndEdit(player, value, id)
    if panel then panel:on_end_edit(player, value, id) end
end

-- Key field: onEndEdit only, never onValueChanged (audit UI-4, D12).
function mmUiKeyEndEdit(player, value, id)
    if panel then panel:on_key_end_edit(player, value, id) end
end
