--[[
MeepleMesh probe P06: WebRequest response size and streaming (issue #1, claims WR-14, WR-15)

Prerequisite: python3 tools/probes/probe_server.py running on the HOST machine.
Paste as the Global script of a SEPARATE LOCAL TEST SAVE and Save & Play.
Copy every "[MM-PROBE P06]" line.

What to look for:
  * size: for each size, is text length equal to the requested bytes? Note any
    error, truncation or noticeable freeze.
  * streaming: while the chunked /stream response is in progress, does
    request.text grow (partial body readable) or stay empty until is_done?
    If text never grows before completion, token streaming is not possible
    with WebRequest and #3 must use non-streaming requests.
]]

local ID = "[MM-PROBE P06] "
local BASE_URL = "http://127.0.0.1:8765"
local SIZES = { 1024, 1024 * 1024, 8 * 1024 * 1024, 32 * 1024 * 1024 }
local STREAM_CHUNKS = 10
local STREAM_INTERVAL_MS = 1000

local function report(msg)
    print(ID .. msg)
    log(ID .. msg)
end

local function runSizes(i)
    local size = SIZES[i]
    if not size then
        report("sizes done")
        return
    end
    local started = Time.time
    WebRequest.get(BASE_URL .. "/size/" .. size, function(r)
        local len = r.text and #r.text or -1
        report("size " .. size .. ": is_error=" .. tostring(r.is_error) .. " error=" .. tostring(r.error)
            .. " text_len=" .. len .. " match=" .. tostring(len == size)
            .. " seconds=" .. string.format("%.2f", Time.time - started))
        runSizes(i + 1)
    end)
end

local function runStream()
    local done = false
    local req = WebRequest.get(BASE_URL .. "/stream/" .. STREAM_CHUNKS .. "/" .. STREAM_INTERVAL_MS, function(r)
        done = true
        report("stream complete: is_error=" .. tostring(r.is_error) .. " text_len=" .. #(r.text or ""))
    end)
    local polls = 0
    Wait.time(function()
        polls = polls + 1
        if done then return end
        local ok, partial = pcall(function() return req.text end)
        report("stream poll " .. polls .. ": is_done=" .. tostring(req.is_done)
            .. " download_progress=" .. tostring(req.download_progress)
            .. " partial_text_len=" .. (ok and partial and #partial or -1))
    end, 0.5, STREAM_CHUNKS * 2 + 2)
end

function onLoad()
    runStream()
    Wait.time(function() runSizes(1) end, STREAM_CHUNKS * STREAM_INTERVAL_MS / 1000 + 3)
end
