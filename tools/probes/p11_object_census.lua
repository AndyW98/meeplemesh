--[[
MeepleMesh probe P11: object metadata census (issue #13, iteration 4)

Why: the generic sandbox (#14 descriptors, #15 seat views, #16 actions)
describes TTS objects to text-only models from their own metadata. This probe
measures how much usable metadata an EXISTING Workshop mod provides, and
confirms in TTS which object calls exist and what they return (the official
API site was not reachable from the cloud session, so these calls are
UNVERIFIED there):

  type, getName, getDescription, getGMNotes, getTags, is_face_down,
  getQuantity, getObjects (containers), getColorTint, held_by_color,
  getButtons, getStates, getCustomObject, getSnapPoints, getZones, memo,
  getLuaScript (length only), Player[colour].getHandObjects, Hands.getHands

It is an OBJECT-SCRIPT probe on purpose: it runs next to the mod's own Global
script without touching it (this is also a first check for #66).

How to run (local copy of the mod only; never in the subscribed original,
never upload):
  1. Load the mod, Games > Save & Load > Create a LOCAL save, load that save.
  2. Optional: run `python3 tools/probes/census_receiver.py` (loopback only)
     so the full dump is saved to build/probes/ on this computer. TTS may show
     its Network access prompt for 127.0.0.1: allow it.
  3. Spawn any small object (e.g. Objects > Components > a block), right-click
     it > Scripting > Scripting Editor, paste this file, Save & Play.
  4. Read the "[MM-PROBE P11]" summary in chat (host) and copy it into
     tools/probes/README.md. Without the receiver, the per-object lines go to
     the System Console (~) via log().
  5. Delete the probe block afterwards or reload without saving.

Privacy: the dump lists the names of ALL objects, including cards in hands
and face-down cards. It is for the owner's eyes only: keep it on this
computer, never commit it, never paste it into an issue. The summary posted
in chat contains counts only.
]]

local ID = "[MM-PROBE P11] "
local RECEIVER_URL = "http://127.0.0.1:8766/census" -- set to nil to skip the upload
local START_DELAY_S = 3
local CHUNK = 150 -- objects per upload request / log batch

local function say(text) print(ID .. text) end

-- Call obj[name](...) or read obj[name]; returns ok, value, how ("fn"/"field"/"missing"/"error").
local function probe_call(obj, name, ...)
    local okf, member = pcall(function() return obj[name] end)
    if not okf then return false, nil, "error" end
    if member == nil then return false, nil, "missing" end
    if type(member) == "function" then
        local ok, value = pcall(member, ...)
        if ok then return true, value, "fn" end
        return false, nil, "error"
    end
    return true, member, "field"
end

local API = {
    "type", "getName", "getDescription", "getGMNotes", "getTags", "is_face_down",
    "getQuantity", "getObjects", "getColorTint", "held_by_color", "getButtons",
    "getStates", "getCustomObject", "getSnapPoints", "getZones", "memo", "getLuaScript",
    "getGUID", "getPosition", "locked", "interactable",
}

local function short(v, max)
    v = tostring(v or "")
    max = max or 120
    if #v > max then return v:sub(1, max) .. "..." end
    return v
end

local function count(t)
    if type(t) ~= "table" then return 0 end
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    return n
end

local api_stats = {}   -- name -> { fn=, field=, missing=, error= }
local function note_api(name, how)
    local s = api_stats[name] or { fn = 0, field = 0, missing = 0, error = 0 }
    s[how] = s[how] + 1
    api_stats[name] = s
end

local function hand_owner_map()
    local owner = {}
    local okp, colors = pcall(function() return Player.getAvailableColors() end)
    if not okp or type(colors) ~= "table" then
        colors = { "White", "Brown", "Red", "Orange", "Yellow", "Green", "Teal", "Blue", "Purple", "Pink" }
    end
    for _, c in ipairs(colors) do
        local ok, objs = pcall(function() return Player[c].getHandObjects() end)
        if ok and type(objs) == "table" then
            for _, o in ipairs(objs) do
                local okg, g = pcall(function() return o.getGUID() end)
                if okg and g then owner[g] = c end
            end
        end
    end
    return owner
end

local function record(obj, owner)
    local r = {}
    for _, name in ipairs(API) do
        local ok, value, how = probe_call(obj, name)
        note_api(name, how)
        if ok then r[name] = value end
    end
    local out = {
        guid = r.getGUID,
        type = r.type and tostring(r.type) or nil,
        name = r.getName and short(r.getName) or nil,
        description = r.getDescription and short(r.getDescription, 200) or nil,
        gm_notes_len = type(r.getGMNotes) == "string" and #r.getGMNotes or nil,
        tags = type(r.getTags) == "table" and r.getTags or nil,
        face_down = r.is_face_down,
        quantity = r.getQuantity,
        contents = nil,
        tint = r.getColorTint and tostring(r.getColorTint) or nil,
        held_by = r.held_by_color,
        buttons = nil,
        states = count(r.getStates),
        has_custom = type(r.getCustomObject) == "table" and count(r.getCustomObject) > 0 or false,
        snap_points = count(r.getSnapPoints),
        zones = nil,
        memo_len = type(r.memo) == "string" and #r.memo or nil,
        script_len = type(r.getLuaScript) == "string" and #r.getLuaScript or nil,
        locked = r.locked,
        interactable = r.interactable,
        in_hand_of = r.getGUID and owner[r.getGUID] or nil,
        position = r.getPosition and { x = r.getPosition.x, y = r.getPosition.y, z = r.getPosition.z } or nil,
    }
    if type(r.getObjects) == "table" then
        local names = {}
        for i, item in ipairs(r.getObjects) do
            if i > 60 then break end
            names[#names + 1] = short(type(item) == "table" and (item.name or item.nickname) or "?", 60)
        end
        out.contents = { count = #r.getObjects, names = names }
    end
    if type(r.getButtons) == "table" then
        local labels = {}
        for _, b in ipairs(r.getButtons) do
            labels[#labels + 1] = short(type(b) == "table" and (b.label or b.click_function) or "?", 60)
        end
        out.buttons = labels
    end
    if type(r.getZones) == "table" then
        local zones = {}
        for _, z in ipairs(r.getZones) do
            local okn, zn = pcall(function() return z.getName() end)
            local okt, zt = pcall(function() return z.type end)
            zones[#zones + 1] = short((okn and zn ~= "" and zn) or (okt and zt) or "zone", 60)
        end
        out.zones = zones
    end
    return out
end

local function summary(records)
    local s = { total = #records, named = 0, described = 0, tagged = 0, face_down = 0, in_hand = 0,
        containers = 0, with_buttons = 0, in_zone = 0, scripted = 0, unnamed = 0, types = {} }
    for _, r in ipairs(records) do
        if r.name and r.name ~= "" then s.named = s.named + 1 else s.unnamed = s.unnamed + 1 end
        if r.description and r.description ~= "" then s.described = s.described + 1 end
        if r.tags and #r.tags > 0 then s.tagged = s.tagged + 1 end
        if r.face_down then s.face_down = s.face_down + 1 end
        if r.in_hand_of then s.in_hand = s.in_hand + 1 end
        if r.contents then s.containers = s.containers + 1 end
        if r.buttons and #r.buttons > 0 then s.with_buttons = s.with_buttons + 1 end
        if r.zones and #r.zones > 0 then s.in_zone = s.in_zone + 1 end
        if r.script_len and r.script_len > 0 then s.scripted = s.scripted + 1 end
        local t = r.type or "?"
        s.types[t] = (s.types[t] or 0) + 1
    end
    return s
end

local function post(payload, part, parts)
    if not RECEIVER_URL then return end
    local okj, body = pcall(JSON.encode, payload)
    if not okj then say("could not encode part " .. part); return end
    local okw = pcall(function()
        WebRequest.custom(RECEIVER_URL, "POST", true, body,
            { ["Content-Type"] = "application/json" },
            function(req)
                if req.is_error then
                    say("receiver part " .. part .. "/" .. parts .. ": not saved (" .. short(req.error, 80) .. ")")
                else
                    say("receiver part " .. part .. "/" .. parts .. ": HTTP " .. tostring(req.response_code))
                end
            end)
    end)
    if not okw then say("WebRequest.custom not available from an object script (part " .. part .. ")") end
end

local function run()
    local okall, objects = pcall(getAllObjects)
    if not okall or type(objects) ~= "table" then say("getAllObjects() failed"); return end
    local owner = hand_owner_map()
    local records = {}
    for _, obj in ipairs(objects) do
        local okr, r = pcall(record, obj, owner)
        if okr then records[#records + 1] = r end
    end
    local s = summary(records)
    say(string.format("objects=%d named=%d unnamed=%d described=%d tagged=%d face_down=%d in_hand=%d",
        s.total, s.named, s.unnamed, s.described, s.tagged, s.face_down, s.in_hand))
    say(string.format("containers=%d with_buttons=%d in_zone=%d with_script=%d",
        s.containers, s.with_buttons, s.in_zone, s.scripted))
    local types = {}
    for t, n in pairs(s.types) do types[#types + 1] = t .. "=" .. n end
    table.sort(types)
    say("types: " .. table.concat(types, " "))
    local api = {}
    for _, name in ipairs(API) do
        local a = api_stats[name] or {}
        api[#api + 1] = string.format("%s fn=%d field=%d missing=%d error=%d", name,
            a.fn or 0, a.field or 0, a.missing or 0, a.error or 0)
    end
    for _, line in ipairs(api) do say("api " .. line) end
    local okh, hands = pcall(function() return Hands.getHands() end)
    say("Hands.getHands: " .. ((okh and type(hands) == "table") and (#hands .. " hand zones") or "not available"))
    local parts = math.max(1, math.ceil(#records / CHUNK))
    for p = 1, parts do
        local chunk = {}
        for i = (p - 1) * CHUNK + 1, math.min(p * CHUNK, #records) do chunk[#chunk + 1] = records[i] end
        if RECEIVER_URL then
            post({ probe = "P11", part = p, parts = parts, summary = (p == 1) and s or nil, objects = chunk }, p, parts)
        else
            for _, r in ipairs(chunk) do
                local okj, line = pcall(JSON.encode, r)
                log(ID .. (okj and line or "unencodable record"))
            end
        end
    end
    say("done. Keep the dump private (it names hidden cards); copy only the summary lines into README.")
end

function onLoad()
    say("object-script probe loaded; census starts in " .. START_DELAY_S .. " s")
    Wait.time(run, START_DELAY_S)
end
