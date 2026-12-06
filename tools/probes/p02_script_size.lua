--[[
MeepleMesh probe P02: object script size limit (issue #1, claim LUA-9)

Paste as the Global script of a SEPARATE LOCAL TEST SAVE. Save & Play.
The probe spawns one plain block per size in SIZES_KIB. Each block's script is
a fixed, locally generated padding comment followed by a one-line onLoad that
reports back to Global. No string from outside this file is ever run.

Record, per size: "loaded" (onLoad reported back) or "missing" (no report
within the wait), plus any error shown in chat. Then delete the blocks or
reload the save without saving.

A larger Global script is checked separately by deploying a padded bundle with
the #2 deploy tool (see README); this probe only covers object scripts.
]]

local ID = "[MM-PROBE P02] "
local SIZES_KIB = { 16, 64, 256, 1024, 4096 }
local WAIT_SECONDS = 15

local reported = {}

local function report(msg)
    print(ID .. msg)
    log(ID .. msg)
end

-- Called by each spawned block's onLoad.
function probeScriptLoaded(params)
    reported[params.kib] = true
    report(params.kib .. " KiB object script: loaded (script length " .. params.len .. ")")
end

local function paddedScript(kib)
    local tail = "\nfunction onLoad() Global.call('probeScriptLoaded', {kib = " .. kib
        .. ", len = #self.getLuaScript()}) end\n"
    local line = "-- " .. string.rep("p", 60) .. "\n" -- 64 bytes
    local lines = math.floor((kib * 1024 - #tail) / #line)
    return string.rep(line, lines) .. tail
end

function onLoad()
    for i, kib in ipairs(SIZES_KIB) do
        local script = paddedScript(kib)
        report("spawning block with " .. kib .. " KiB script (" .. #script .. " bytes)")
        spawnObjectData({
            data = { Name = "BlockSquare", Nickname = "MM probe P02 " .. kib .. " KiB", LuaScript = script },
            position = { -8 + i * 3, 3, 0 },
        })
    end
    Wait.time(function()
        for _, kib in ipairs(SIZES_KIB) do
            if not reported[kib] then
                report(kib .. " KiB object script: missing after " .. WAIT_SECONDS .. " s")
            end
        end
        report("done")
    end, WAIT_SECONDS)
end
