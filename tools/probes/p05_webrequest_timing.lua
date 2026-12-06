--[[
MeepleMesh probe P05: WebRequest timeouts, concurrency, cancellation and frame
blocking (issue #1, claims WR-10..WR-13)

Prerequisite: python3 tools/probes/probe_server.py running on the HOST machine.
Paste as the Global script of a SEPARATE LOCAL TEST SAVE and Save & Play.
The whole probe takes about LONG_DELAY_S + 10 seconds. Copy every
"[MM-PROBE P05]" line and the probe server console output.

What to look for:
  * timeout: does the LONG_DELAY_S request complete, or fail with an error, and
    after how long? (Re-run with 120 and 300 if 60 succeeds.)
  * concurrency: do the CONCURRENT requests (each delayed 2 s) finish at about
    the same time (parallel) or about 2 s apart (serialized)?
  * cancel: after dispose(), does the callback still fire, and does the probe
    server log "client disconnected early"?
  * frames: does the game keep rendering while requests are pending
    (the frame counter keeps increasing)?
]]

local ID = "[MM-PROBE P05] "
local BASE_URL = "http://127.0.0.1:8765"
local LONG_DELAY_S = 60
local CONCURRENT = 8

local t0 = 0
local frames = 0

local function report(msg)
    print(ID .. msg)
    log(ID .. msg)
end

local function elapsed()
    return string.format("%.2f", Time.time - t0)
end

function onUpdate()
    frames = frames + 1
end

local function runLong()
    local started = Time.time
    WebRequest.get(BASE_URL .. "/delay/" .. (LONG_DELAY_S * 1000), function(r)
        report("long " .. LONG_DELAY_S .. " s request finished after " .. string.format("%.2f", Time.time - started)
            .. " s is_error=" .. tostring(r.is_error) .. " error=" .. tostring(r.error)
            .. " code=" .. tostring(r.response_code))
    end)
end

local function runConcurrent()
    for i = 1, CONCURRENT do
        WebRequest.get(BASE_URL .. "/delay/2000", function(r)
            report("concurrent #" .. i .. " done at +" .. elapsed() .. " s is_error=" .. tostring(r.is_error))
        end)
    end
end

local function runCancel()
    local callbackFired = false
    local req = WebRequest.get(BASE_URL .. "/delay/10000", function(r)
        callbackFired = true
        report("cancel: callback fired at +" .. elapsed() .. " s is_error=" .. tostring(r.is_error)
            .. " error=" .. tostring(r.error) .. " is_done=" .. tostring(r.is_done))
    end)
    report("cancel: request object type=" .. type(req))
    Wait.time(function()
        local ok, err = pcall(function() req.dispose() end)
        report("cancel: dispose() at +" .. elapsed() .. " s ok=" .. tostring(ok) .. " err=" .. tostring(err))
    end, 1)
    Wait.time(function()
        report("cancel: 12 s later callbackFired=" .. tostring(callbackFired))
    end, 12)
end

function onLoad()
    t0 = Time.time
    report("start; frames so far " .. frames)
    runConcurrent()
    runCancel()
    runLong()
    Wait.time(function()
        report("frames rendered in first 5 s while requests pending: " .. frames)
    end, 5)
end
