--[[
MeepleMesh probe P03: onSave/onLoad and script_state size (issue #1, claims SP-3..SP-6)

Paste as the Global script of a SEPARATE LOCAL TEST SAVE.

Steps (record each "[MM-PROBE P03]" line):
  1. Set STATE_KIB below (try 64, then 1024, then 8192, then 32768).
  2. Save & Play. The probe reports how often onSave fires (rewind checkpoints).
  3. After about 30 seconds, save the game (Games > Save & Load > Overwrite on
     your test save), then load that save again.
  4. onLoad reports the length and checksum it got back. "match" means the
     state survived intact at that size.
  5. Optional: open the save .json and confirm LuaScriptState holds the padded
     STATE marker, and that the MEMONLY marker (a value held only in memory,
     never returned by onSave) does NOT appear anywhere in the file. onLoad
     prints both markers. They are assembled at runtime so they never appear
     literally in this script source, which is itself stored in the save.

Contains no credentials and makes no network calls.
]]

local ID = "[MM-PROBE P03] "
local STATE_KIB = 64

-- Never returned by onSave: used to confirm memory-only values stay out of the save file.
local MM_PROBE_MEMORY_ONLY = table.concat({ "MMPROBE", "MEMONLY", "P03" }, "-")

local saveCalls = 0
local firstSaveTime = nil

local function report(msg)
    print(ID .. msg)
    log(ID .. msg)
end

local function checksum(s)
    local sum = 0
    for i = 1, #s, 97 do
        sum = (sum * 31 + string.byte(s, i)) % 1000000007
    end
    return sum
end

local function buildPayload()
    local pad = string.rep("s", STATE_KIB * 1024)
    return { marker = table.concat({ "MMPROBE", "STATE", "P03" }, "-"), kib = STATE_KIB, pad = pad, sum = checksum(pad) }
end

function onSave()
    saveCalls = saveCalls + 1
    if firstSaveTime == nil then
        firstSaveTime = Time.time
    elseif saveCalls <= 4 then
        report("onSave call " .. saveCalls .. " at +" .. string.format("%.1f", Time.time - firstSaveTime) .. " s")
    end
    return JSON.encode(buildPayload())
end

function onLoad(script_state)
    report("markers: MEMONLY=" .. MM_PROBE_MEMORY_ONLY .. " STATE=" .. buildPayload().marker)
    if script_state == nil or script_state == "" then
        report("onLoad got empty script_state (first run or nothing saved)")
        return
    end
    report("onLoad got script_state of " .. #script_state .. " bytes")
    local ok, data = pcall(JSON.decode, script_state)
    if not ok or type(data) ~= "table" then
        report("decode failed: " .. tostring(data))
        return
    end
    local intact = type(data.pad) == "string" and #data.pad == data.kib * 1024 and checksum(data.pad) == data.sum
    report("saved kib=" .. tostring(data.kib) .. " state " .. (intact and "match" or "MISMATCH"))
end
