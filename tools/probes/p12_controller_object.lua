--[[
MeepleMesh probe P12: object-hosted controller (issue #66, iteration 4)

Why: to join an EXISTING mod, MeepleMesh must run from an object script and
leave the mod's Global script and Global UI alone. These points are
UNVERIFIED (the official API site was not reachable from the cloud session):

  C1  self.UI.setXml works on a plain object and shows the panel on the object.
  C2  An object UI element with visibility="Host" is shown to the host only.
  C3  The Global UI instance is readable from an object script (UI.getXml).
  C4  A panel can be ADDED to the Global UI from an object script with
      UI.getXmlTable / UI.setXmlTable while every original element is kept,
      and the original can be restored exactly afterwards.
  C5  WebRequest works from an object script (loopback probe server).
  C6  onSave in an object script persists its string; onLoad gets it back.
  C7  onObjectDrop / onObjectPickUp in an object script fire for OTHER
      objects (needed to see moves anywhere on the table).
  C8  The controller can read Player[colour].host and the seated colours.
  C9  Object script size: run P02 as well (object script limit).
  C10 A full-screen transparent wrapper (width/height "100%",
      raycastTarget="false") added to the Global UI lets clicks reach the
      table, and its child panel lays out like a screen panel.
  C11 A Global UI button calls this object's function as "<GUID>/fn".

How to run (local copy of the mod only; never in the subscribed original,
never upload):
  1. Load the mod, Games > Save & Load > Create a LOCAL save, load that save.
  2. Optional for C5: run `python3 tools/probes/probe_server.py` (loopback).
  3. Spawn a small object (Objects > Components > a block), right-click it >
     Scripting > Scripting Editor, paste this file, Save & Play.
  4. Read the "[MM-PROBE P12]" lines in chat (host only). For C2, ask a second
     player to report whether they see the panel on the block.
  5. For C7, pick up and drop any other object after the probe says "ready".
  6. For C6: save the game, load it again, and read the C6 line.
  7. Copy the lines into tools/probes/README.md (P12 results) and update
     docs/developer/tts-api-audit.md. Delete the block or reload without
     saving afterwards.

Safety: C4 restores the Global UI it read, after STEP_DELAY_S seconds. If
anything looks wrong with the mod's own UI, reload the save WITHOUT saving.
The probe sends no credentials and logs no object names (only counts).
]]

local ID = "[MM-PROBE P12] "
local BASE_URL = "http://127.0.0.1:8765" -- probe_server.py; set to nil to skip C5
local STEP_DELAY_S = 5
local PANEL_ID = "mmProbeP12Panel"

local function say(text) print(ID .. text) end

local function try(label, fn)
    local ok, err = pcall(fn)
    if not ok then say(label .. " ERROR " .. tostring(err)) end
    return ok
end

local drops, pickups, foreign, clicks = 0, 0, 0, 0

-- C1/C2: object UI on the controller itself.
local function check_object_ui()
    try("C1", function()
        self.UI.setXml(
            '<Panel id="mmP12Obj" visibility="Host" width="300" height="80" position="0 0 -60" rotation="0 0 180">'
                .. '<Text fontSize="24">MeepleMesh P12 (host only)</Text></Panel>'
        )
        say("C1 self.UI.setXml called; is a panel shown on the block? (report)")
        say("C2 ask another player whether they see it (expected: no)")
    end)
end

local function count_elements(tbl)
    local n = 0
    local function walk(list)
        for _, el in ipairs(list or {}) do
            n = n + 1
            walk(el.children)
        end
    end
    walk(tbl)
    return n
end

-- C3/C4: read, extend and restore the Global UI.
local function check_global_ui()
    local original_xml, original_tbl
    local ok3 = try("C3", function()
        original_xml = UI.getXml()
        original_tbl = UI.getXmlTable()
        say(("C3 UI.getXml length=%d, top-level elements=%d, all elements=%d"):format(
            #(original_xml or ""), #(original_tbl or {}), count_elements(original_tbl)))
    end)
    if not ok3 or original_tbl == nil then
        say("C4 skipped: Global UI not readable")
        return
    end
    try("C4", function()
        local extended = {}
        for i, el in ipairs(original_tbl) do extended[i] = el end
        extended[#extended + 1] = {
            tag = "Panel",
            attributes = { id = "mmProbeP12Wrapper", visibility = "Host", width = "100%", height = "100%",
                color = "#00000000", raycastTarget = "false" },
            children = { {
                tag = "Panel",
                attributes = { id = PANEL_ID, width = 280, height = 90,
                    rectAlignment = "UpperRight", offsetXY = "-10 -120", color = "#202020E0" },
                children = {
                    { tag = "Text", attributes = { color = "#FFFFFF", alignment = "UpperCenter" },
                      value = "MeepleMesh P12 panel" },
                    { tag = "Button", attributes = { id = "mmProbeP12Button", height = 30, width = 200,
                      rectAlignment = "LowerCenter", onClick = self.getGUID() .. "/p12Click" },
                      value = "P12 click me" },
                },
            } },
        }
        UI.setXmlTable(extended)
        say("C4 panel added; is it at the top right, AND does the mod's own UI still work? (report)")
        say("C10 can you still pick up objects anywhere on the table while it shows? (report)")
        say("C11 click 'P12 click me' within " .. (STEP_DELAY_S * 4) .. " s")
        Wait.time(function()
            say("C11 button clicks received by the object: " .. clicks)
            local after = UI.getXmlTable() or {}
            say(("C4 after add: top-level=%d all=%d (expected %d / %d)"):format(
                #after, count_elements(after), #original_tbl + 1, count_elements(original_tbl) + 4))
            UI.setXml(original_xml)
            Wait.time(function()
                local restored = UI.getXml() or ""
                say(("C4 restored: length %d (original %d), identical=%s"):format(
                    #restored, #original_xml, tostring(restored == original_xml)))
            end, STEP_DELAY_S)
        end, STEP_DELAY_S * 4)
    end)
end

-- C11: called from the Global UI button as "<GUID>/p12Click".
function p12Click()
    clicks = clicks + 1
end

-- C5: WebRequest from an object script.
local function check_webrequest()
    if BASE_URL == nil then say("C5 skipped (BASE_URL nil)") return end
    try("C5", function()
        WebRequest.get(BASE_URL .. "/inspect", function(r)
            say(("C5 WebRequest from object: done=%s error=%s code=%s bytes=%d"):format(
                tostring(r.is_done), tostring(r.is_error), tostring(r.response_code), #(r.text or "")))
        end)
    end)
end

-- C8: host and seats.
local function check_players()
    try("C8", function()
        local seated, host = 0, "none"
        for _, p in ipairs(Player.getPlayers()) do
            seated = seated + 1
            if p.host then host = p.color end
        end
        say(("C8 players=%d host colour=%s"):format(seated, host))
    end)
end

-- C7: events for other objects.
function onObjectDrop(_, obj)
    drops = drops + 1
    if obj ~= self then foreign = foreign + 1 end
end

function onObjectPickUp(_, obj)
    pickups = pickups + 1
    if obj ~= self then foreign = foreign + 1 end
end

-- C6: object script state.
function onSave()
    return "mm-p12-state-v1"
end

function onLoad(saved)
    say("C6 onLoad saved_data=" .. (saved == "mm-p12-state-v1" and "restored" or ("'" .. tostring(saved) .. "'")))
    Wait.time(function()
        check_object_ui()
        check_players()
        check_webrequest()
        check_global_ui()
        say("ready: pick up and drop any OTHER object, then wait")
        Wait.time(function()
            say(("C7 pickups=%d drops=%d of other objects=%d"):format(pickups, drops, foreign))
        end, STEP_DELAY_S * 6)
    end, 2)
end
