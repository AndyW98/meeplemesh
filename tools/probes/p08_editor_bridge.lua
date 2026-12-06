--[[
MeepleMesh probe P08: External Editor API custom messages (issue #1, claims EE-5, EE-6)

Paste as the Global script of a SEPARATE LOCAL TEST SAVE and Save & Play, then
run on the same machine:
    python3 tools/probes/editor_bridge_probe.py
That script sends "get scripts" (messageID 0) and one custom message
(messageID 2). It never sends messageID 3 (Execute Lua Code).

Record: whether onExternalMessage fired, the keys received, and whether the
reply sent with sendExternalMessage arrived at the Python listener as
messageID 4.
]]

local ID = "[MM-PROBE P08] "

local function report(msg)
    print(ID .. msg)
    log(ID .. msg)
end

function onExternalMessage(data)
    local keys = {}
    for k, _ in pairs(data or {}) do keys[#keys + 1] = tostring(k) end
    table.sort(keys)
    report("onExternalMessage fired; keys=" .. table.concat(keys, ","))
    local ok = sendExternalMessage({ probe = "P08", received_keys = #keys })
    report("sendExternalMessage returned " .. tostring(ok))
end

function onLoad()
    report("ready; run tools/probes/editor_bridge_probe.py on this machine")
end
