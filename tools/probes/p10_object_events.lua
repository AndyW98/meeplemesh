--[[
MeepleMesh probe P10: object events, GUID stability, lock semantics and
smooth-move timing (issue #7, claims EVT-15, EVT-16, OBJ-13, OBJ-11, OBJ-5,
OBJ-6 and EVT-18 in tools/probes/README.md)

Why: sdk/board (issue #7) must decide (D19/D20/D23 in the API audit) whether
GUIDs survive save/load, copy/paste and rewind; whether object events fire
when a SCRIPT moves an object and which player value they carry; how long a
suppression guard must stay up for smooth moves; and whether a locked object
can still be picked up. This probe answers:

  EVT-15  do pick-up/drop/rotate events fire when a SCRIPT moves an object?
  EVT-16  which player value arrives for a script-caused event (type and value printed)?
  OBJ-13  how long setPositionSmooth / setRotationSmooth keep isSmoothMoving() true?
  OBJ-11  can a player pick up a locked object, and do events fire for it?
  OBJ-5   does the test object keep its GUID across save/load and rewind?
  OBJ-6   what GUID does a copy-pasted object get (watch the onObjectSpawn line)?
  EVT-18  (optional, second client) handler run once on the host or once per client?

Paste as the Global script of a SEPARATE LOCAL TEST SAVE and Save & Play.
The probe spawns at most one block at {0, 2, 0}, moves it by script, then
hands over to the player. No network requests; only "[MM-PROBE P10]" lines.

Steps:
  1. Paste, Save & Play and watch the [MM-PROBE P10] lines (chat, host only).
  2. During the "script" phase the probe moves the block itself; event lines
     with phase=script answer EVT-15/EVT-16, OBJ-13 lines time smooth moves.
  3. At "HUMAN PHASE" follow the numbered chat instructions (pick up/drop,
     Q/E rotate, pick up after "LOCK ON", copy/paste, save + reload, rewind).
  4. Optional EVT-18: connect a second client and compare its output.
  5. Copy every [MM-PROBE P10] line into tools/probes/README.md.
]]

local ID = "[MM-PROBE P10] "

local SCRIPT_START_DELAY_S = 2 -- start moving the block after it is ready
local MOVE_GAP_S = 1           -- gap between setPosition / setRotation / smooth moves
local POLL_STEP_S = 0.1        -- isSmoothMoving() polling interval
local SMOOTH_MAX_S = 10        -- give up polling a smooth move after this long
local LOCK_DELAY_S = 30        -- lock the block this long into the human phase
local SPAWN_WAIT_S = 1         -- the GUID should be known by then; if not, give up

local PHASE = "init"
local test_guid = nil          -- GUID of the probe's block, once known
local awaiting_spawn = false   -- true between spawnObjectData and the GUID capture
local phase_started = false    -- the script or human phase has begun
local event_no = 0

local function report(msg)
    print(ID .. msg)
end

local function guid_str(object)
    if object == nil then return "?" end
    local ok, guid = pcall(function() return object:getGUID() end)
    if ok and guid ~= nil then return tostring(guid) end
    return "?"
end

-- Handlers below only log and return nothing (nothing is cancelled; that is
-- itself EVT-14/EVT-15 evidence). Signatures per section 11 of the audit.

local function log_event(name, object, player_value)
    event_no = event_no + 1
    report("#" .. event_no .. " " .. name .. " guid=" .. guid_str(object)
        .. " player=" .. type(player_value) .. ":" .. tostring(player_value)
        .. " phase=" .. PHASE)
end

function onObjectPickUp(player_color, object)
    log_event("onObjectPickUp", object, player_color)
end
function onObjectDrop(player_color, object)
    log_event("onObjectDrop", object, player_color)
end
function onObjectRotate(object, spin, flip, player_color, old_spin, old_flip)
    log_event("onObjectRotate", object, player_color)
end
function onObjectDestroy(object)
    log_event("onObjectDestroy", object, nil)
end
function onObjectSpawn(object)
    -- Fallback GUID capture if the spawn callback below never fires: while
    -- awaiting_spawn is set, the block just spawned is the one we mean.
    if awaiting_spawn and object ~= nil then
        awaiting_spawn = false
        local guid = guid_str(object)
        if guid ~= "?" then test_guid = guid end
    end
    log_event("onObjectSpawn", object, nil)
end
function onPlayerAction(player, action, targets)
    event_no = event_no + 1
    report("#" .. event_no .. " onPlayerAction action=" .. tostring(action)
        .. " targets=" .. tostring(targets ~= nil and #targets or 0) .. " phase=" .. PHASE)
end

-- OBJ-13: poll isSmoothMoving() until false; first poll is POLL_STEP_S in, so approximate.
local function watch_smooth(obj, label, done)
    local ticks = 0
    local function poll()
        if not obj:isSmoothMoving() then
            report(label .. ": OBJ-13 isSmoothMoving was true for about "
                .. string.format("%.1f", ticks * POLL_STEP_S) .. " s")
            done()
            return
        end
        ticks = ticks + 1
        if ticks * POLL_STEP_S >= SMOOTH_MAX_S then
            report(label .. ": OBJ-13 isSmoothMoving still true after "
                .. string.format("%.1f", ticks * POLL_STEP_S) .. " s (poll limit)")
            done()
            return
        end
        Wait.time(poll, POLL_STEP_S)
    end
    Wait.time(poll, POLL_STEP_S)
end

local function find_test_object()
    if test_guid == nil then return nil end
    return getObjectFromGUID(test_guid)
end

local function human_phase()
    phase_started = true
    PHASE = "human"
    local obj = find_test_object()
    report("HUMAN PHASE: do these steps in order and record the lines each prints")
    report("  1. pick the block up and drop it (onObjectPickUp / onObjectDrop lines)")
    report("  2. while holding it, rotate with Q / E (onObjectRotate line)")
    report("  3. after the LOCK ON line (~" .. LOCK_DELAY_S .. " s from now), try to pick it up again (OBJ-11)"
        .. (obj and "; baseline getLock()=" .. tostring(obj:getLock()) or ""))
    report("  4. Ctrl+C then Ctrl+V the block: onObjectSpawn prints the new GUID (OBJ-6)")
    report("  5. save the game, reload the save and read the OBJ-5 line; then rewind from the top bar and read it again")
    report("  6. EVT-18 (optional): with a second client connected, watch whether it prints the same #numbered event lines")
    Wait.time(function()
        local lock_obj = find_test_object()
        if lock_obj == nil then report("LOCK step: test object gone; setLock skipped") return end
        lock_obj:setLock(true)
        report("LOCK ON setLock(true); getLock()=" .. tostring(lock_obj:getLock())
            .. " -- now try to pick the block up (OBJ-11)")
    end, LOCK_DELAY_S)
end

-- EVT-15/EVT-16/OBJ-13: move the block from the script; phase=script events are the answer.
local function script_phase()
    phase_started = true
    PHASE = "script"
    report("SCRIPT MOVES BEGIN (watch for event lines with phase=script)")
    local obj = find_test_object()
    if obj == nil then
        report("test object not found by GUID " .. tostring(test_guid) .. "; scripted moves skipped")
        human_phase()
        return
    end
    obj:setPosition({ 0, 2, 3 })
    Wait.time(function()
        obj:setRotation({ 0, 90, 0 })
        Wait.time(function()
            obj:setPositionSmooth({ 3, 2, 3 })
            watch_smooth(obj, "setPositionSmooth", function()
                obj:setRotationSmooth({ 0, 180, 0 })
                watch_smooth(obj, "setRotationSmooth", function()
                    report("SCRIPT MOVES END")
                    Wait.time(human_phase, 2)
                end)
            end)
        end, MOVE_GAP_S)
    end, MOVE_GAP_S)
end

local function object_ready()
    if phase_started then return end
    phase_started = true
    if test_guid == nil then
        report("no GUID captured; event logging still runs, move/lock steps skip")
        human_phase()
        return
    end
    report("test object GUID " .. test_guid)
    Wait.time(script_phase, SCRIPT_START_DELAY_S)
end

function onLoad(script_state)
    PHASE = "init"
    local saved_guid = nil
    local ok, decoded = pcall(JSON.decode, script_state or "")
    if ok and type(decoded) == "table" and decoded.test_guid ~= nil then
        saved_guid = tostring(decoded.test_guid)
    end
    local saved_obj = nil
    if saved_guid ~= nil then saved_obj = getObjectFromGUID(saved_guid) end
    if saved_obj ~= nil then
        test_guid = saved_obj:getGUID()
        report("OBJ-5 same GUID after load: yes (saved " .. saved_guid .. ", found " .. test_guid .. ")")
        object_ready()
        return
    end
    if saved_guid ~= nil then
        report("OBJ-5 same GUID after load: no (saved " .. saved_guid .. " not found; spawning a fresh block)")
    else
        report("OBJ-5 no saved GUID in script_state (first load); spawning a test block")
    end
    -- Spawn like p02, plus the documented spawn callback (audit OBJ-6); onObjectSpawn is the fallback.
    awaiting_spawn = true
    spawnObjectData({
        data = { Name = "BlockSquare", Nickname = "MM probe P10" },
        position = { 0, 2, 0 },
        callback_function = function(obj)
            awaiting_spawn = false
            test_guid = guid_str(obj)
            if test_guid == "?" then test_guid = nil end
            object_ready()
        end,
    })
    Wait.time(function()
        if awaiting_spawn then
            awaiting_spawn = false
            report("no spawn callback and no onObjectSpawn within " .. SPAWN_WAIT_S .. " s")
            object_ready()
        end
    end, SPAWN_WAIT_S)
end

-- SP-3: onSave runs at every rewind checkpoint, so the state stays tiny.
function onSave()
    local state = {}
    if test_guid ~= nil then state.test_guid = test_guid end
    return JSON.encode(state)
end
