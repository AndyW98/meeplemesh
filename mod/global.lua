-- mod/global.lua: entry point of the MeepleMesh Global script.
--
-- The build bundles this file and every module it requires into
-- build/mod/global.lua, which is what TTS loads (audit D1). Keep this file
-- thin: it wires TTS events to SDK modules. Game-specific wiring belongs in
-- an adapter entry, not here.

local version = require("sdk.version")
local host_panel = require("sdk.ui.host_panel")
local connect_flow = require("sdk.ui.connect_flow")
local adjudication_section = require("sdk.ui.adjudication_section")
local persist = require("sdk.state.persist")

-- In-TTS API key entry (audit D12): OFF until probe P07 shows that text typed
-- into a visibility="Host" InputField reaches neither the save file nor other
-- players. When on, the key is held in memory only and never saved.
local ALLOW_IN_TTS_KEY_ENTRY = false

-- ===========================================================================
-- WIRING POINT (#3 + #4): connection test provider.
-- Contract: test_connection(config, callback) calls callback(result) exactly
-- once, result = { ok, latency_ms, model, error = { class, message } }.
local test_connection = require("sdk.providers").test_connection
-- ===========================================================================

local panel = nil
-- Guided "Connect a model" setup (#37): a section of the panel.
local flow = nil
-- The host adjudication queue (sdk/board/adjudicate.lua); stays nil until a
-- game adapter runs in the Global script (later issue), so the section for
-- disputed moves stays hidden.
local adjudicator = nil

-- Save-file state (issue #8, sdk/state/persist.lua): the untouched text of a
-- save written by a newer MeepleMesh (never overwritten), the text a failed
-- save keeps (the last successful onSave text, seeded from the text onLoad
-- decoded so a failed first save cannot wipe the save file), and separate
-- signatures of the last drop and error warnings, so neither repeats on every
-- checkpoint and one kind of warning cannot re-trigger the other.
local newer_save = nil
local last_good = ""
local warned_drop = nil
local warned_error = nil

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
    if flow then flow:dispose() end   -- and stop the old flow's polling
    newer_save, warned_drop, warned_error = nil, nil, nil
    last_good = ""
    local sections = {}
    if JSON then
        local decoded, why = persist.decode(script_state, { decode = JSON.decode })
        if decoded then
            sections = decoded
            if type(script_state) == "string" and script_state ~= "" then
                last_good = script_state -- a failed first save keeps this text
            end
        elseif why == "newer save version" then
            newer_save = script_state
            print("[MeepleMesh] This save was made by a newer MeepleMesh version. Its settings were not "
                .. "loaded and will be kept unchanged when the game saves. Update MeepleMesh to use them.")
        elseif why == "corrupt save" then
            print("[MeepleMesh] The saved MeepleMesh settings could not be read; starting with defaults.")
        end
        -- "unrecognized save": a foreign script_state; start with defaults silently.
    end
    panel = host_panel.new({
        ui = ui_adapter,
        version = version,
        test_connection = test_connection,
        allow_key_entry = ALLOW_IN_TTS_KEY_ENTRY,
        saved = sections.host_config,
        players = seated_players(),
    })
    flow = connect_flow.new({ saved = sections.connector })
    panel:add_section(flow:section())
    panel:add_section(adjudication_section.new({
        get_queue = function() return adjudicator end,
    }))
    panel:render()
    -- Connector mode: find the Connector again (it may have moved to another port).
    flow:refresh_on_load(panel)
end

-- Global onSave runs on every save and rewind checkpoint (~10 s, SP-3): keep
-- it small. Only the non-secret settings whitelist is saved (D12, D13); the
-- envelope (sdk/state/persist.lua, issue #8) scans every string for the
-- in-memory key before it is written and never overwrites a newer save.
function onSave()
    if not panel or not JSON then return "" end
    if newer_save then return newer_save end
    local text, why, report = persist.encode(
        { host_config = panel:saved(), connector = flow and flow:saved() or nil },
        { encode = JSON.encode, is_secret = function(s) return panel:leaks_key(s) end })
    if text then report = why end -- success: (text, report); failure: (nil, reason, report)
    local dropped = report and report.dropped
    local names = {}
    for name in pairs(dropped or {}) do names[#names + 1] = name end
    table.sort(names)
    local signature = table.concat(names, ",")
    if signature ~= "" then
        if signature ~= warned_drop then
            print("[MeepleMesh] Some settings were not saved because they look like an API key: "
                .. signature .. ". Keys are never saved; re-enter them after loading.")
            warned_drop = signature
        end
    else
        warned_drop = nil
    end
    if text then
        warned_error = nil -- a good save clears the error-warning state
        last_good = text
        return text
    end
    if why ~= warned_error then
        print("[MeepleMesh] Settings could not be saved (" .. why .. "); keeping the previous save.")
        warned_error = why
    end
    return last_good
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
    if not panel then return end
    local was_open = panel.panel_open
    panel:on_click(player, id)
    -- First time the host opens the panel in this save: start the setup guide.
    if flow and not was_open and panel.panel_open then flow:on_panel_opened(panel) end
end

function mmUiEndEdit(player, value, id)
    if panel then panel:on_end_edit(player, value, id) end
end

-- Key field: onEndEdit only, never onValueChanged (audit UI-4, D12).
function mmUiKeyEndEdit(player, value, id)
    if panel then panel:on_key_end_edit(player, value, id) end
end
