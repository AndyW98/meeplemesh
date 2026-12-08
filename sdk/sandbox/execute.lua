-- sdk/sandbox/execute.lua: carry out a checked generic action as physical
-- moves, with a revert snapshot (issue #16).
--
--   local execute = require("sdk.sandbox.execute")
--   local entries, err = execute.perform(plan, { exec = exec, guard = guard, seat = "Red" })
--   local report = execute.revert(entries, { exec = exec, guard = guard })
--   local exec = execute.live_exec()     -- the real TTS calls (UNVERIFIED, see below)
--
-- Every object call runs inside the suppression guard (sdk/board/suppress,
-- guard:run(guid, fn)), so the object events our own moves cause are not
-- mistaken for human moves by sdk/board/reconcile. The plan comes from
-- sdk/sandbox/actions.check; nothing from the model reaches a TTS call
-- except as data (handles resolved to GUIDs, numbers, a button index).
--
-- Injected exec api (tests: tests/fixtures/fake_table.lua t.exec). Every
-- function may return nil/false plus a reason, or raise; both count as a
-- failed step.
--   exec.zones()                          -> list of { name, hidden, position = {x,y,z} }
--   exec.set_transform(guid, pos, rot)    -> true   (rot may be nil: keep rotation)
--   exec.to_hand(guid, seat)              -> true
--   exec.take(container_guid, dest)       -> new object's GUID; dest = { hand = seat } or { position, rotation }
--   exec.put(container_guid, guid)        -> true
--   exec.take_guid(container_guid, guid, dest) -> GUID (take one object back out, for revert)
--   exec.press(guid, index, seat)         -> true  (direct presses only, #89)
--
-- Snapshot entries (the revert data of one move; plain data, GUIDs and
-- coordinates only, never names):
--   { guid, position, rotation, hand_owner }  object moved, flipped or rotated
--   { guid, created_from = container_guid }   object drawn or taken out of a container
--   { guid, inserted_into = container_guid, position, rotation, hand_owner } object put into a container
--   { pressed = guid }                         a button press (cannot be reverted)
--
-- A step that fails rolls the steps already done back (best effort) and the
-- whole action fails, so a partial action does not stay half-done.
--
-- Revert limits (best effort, documented in sdk/sandbox/README.md): a
-- button press cannot be undone; a drawn or taken card goes back on top of
-- its container (not to its old position inside it, and a shuffled deck
-- stays shuffled); if TTS gives a taken object no GUID at once (audit
-- OBJ-1), that object cannot be put back automatically; a revert restores
-- positions and rotations, not anything the mod's own scripts did in reaction.

local M = {}

M.SPREAD = 1.5   -- table units between objects placed together
M.LIFT = 1.0     -- table units above an area or object target
M.NEAR = 2.5     -- table units beside an object target

local function vec(p)
    if type(p) ~= "table" or type(p.x) ~= "number" or type(p.y) ~= "number" or type(p.z) ~= "number" then
        return nil
    end
    return { x = p.x, y = p.y, z = p.z }
end

local function norm(deg)
    return deg % 360
end

--- Where object i of n goes for a target. Returns {x,y,z} or nil.
function M.layout(target, placement, i, n)
    local base = vec(target and target.position)
    if not base then return nil end
    if target.kind == "area" then
        return { x = base.x + ((i - 1) - (n - 1) / 2) * M.SPREAD, y = base.y + M.LIFT, z = base.z }
    end
    if placement == "near" then
        return { x = base.x + M.NEAR + (i - 1) * M.SPREAD, y = base.y + M.LIFT / 2, z = base.z }
    end
    return { x = base.x, y = base.y + M.LIFT + (i - 1) * 0.5, z = base.z }
end

-- Run fn inside the guard for every guid in `guids` (marks them all first).
-- Returns the first result of fn when it succeeded, else (nil, reason).
local function guarded(guard, guids, fn)
    for i = 2, #guids do
        if guids[i] then guard:mark(guids[i]) end
    end
    local ok, res, why = guard:run(guids[1], fn)
    if ok ~= true then return nil, ok == nil and tostring(res) or "the table call failed" end
    if res == nil or res == false then return nil, why or "the table refused" end
    return res
end

local function snapshot(r)
    return { guid = r.guid, position = vec(r.position), rotation = vec(r.rotation), hand_owner = r.hand_owner }
end

local function revert_entry(e, exec, guard)
    if e.pressed then return false end
    if e.created_from then
        if not e.guid then return false end
        return guarded(guard, { e.guid, e.created_from }, function()
            return exec.put(e.created_from, e.guid)
        end) ~= nil
    end
    local dest = e.hand_owner and { hand = e.hand_owner } or { position = e.position, rotation = e.rotation }
    if e.inserted_into then
        if not e.hand_owner and not e.position then return false end
        return guarded(guard, { e.guid, e.inserted_into }, function()
            return exec.take_guid(e.inserted_into, e.guid, dest)
        end) ~= nil
    end
    if e.hand_owner then
        return guarded(guard, { e.guid }, function() return exec.to_hand(e.guid, e.hand_owner) end) ~= nil
    end
    if not e.position then return false end
    return guarded(guard, { e.guid }, function()
        return exec.set_transform(e.guid, e.position, e.rotation)
    end) ~= nil
end

--- Undo a move from its snapshot entries, newest first. ctx: exec, guard.
-- Returns { restored = n, failed = n, total = n }.
function M.revert(entries, ctx)
    local report = { restored = 0, failed = 0, total = 0 }
    for i = #(entries or {}), 1, -1 do
        local e = entries[i]
        report.total = report.total + 1
        local ok, done = pcall(revert_entry, e, ctx.exec, ctx.guard)
        if ok and done then
            report.restored = report.restored + 1
        else
            report.failed = report.failed + 1
        end
    end
    return report
end

-- One step per object for move/flip/rotate/play.
local function transform_steps(plan)
    local steps = {}
    local n = #plan.objects
    for i, r in ipairs(plan.objects) do
        local pos, rot = vec(r.position), vec(r.rotation)
        if plan.verb == "move" or plan.verb == "play" then
            pos = M.layout(plan.target, plan.placement, i, n)
            if plan.verb == "play" then
                rot = { x = 0, y = rot and rot.y or 0, z = plan.face_down and 180 or 0 }
            end
        elseif plan.verb == "flip" then
            if rot then rot = { x = rot.x, y = rot.y, z = norm(rot.z + 180) } end
        elseif plan.verb == "rotate" then
            if rot then rot = { x = rot.x, y = norm(rot.y + plan.degrees), z = rot.z } end
        end
        steps[#steps + 1] = { record = r, position = pos, rotation = rot }
    end
    return steps
end

--- Carry out `plan` (sdk/sandbox/actions.check). ctx: exec, guard, seat.
-- Returns (entries, info) on success, where info = { count = n taken/drawn },
-- or (nil, reason) after rolling back any steps already done.
function M.perform(plan, ctx)
    local exec, guard = ctx.exec, ctx.guard
    local entries = {}
    local function fail(reason)
        M.revert(entries, ctx)
        return nil, reason
    end
    local verb = plan.verb
    if verb == "move" or verb == "flip" or verb == "rotate" or verb == "play" then
        for i, step in ipairs(transform_steps(plan)) do
            local r = step.record
            if not step.position or (verb ~= "move" and verb ~= "play" and not step.rotation) then
                return fail("the table has no position for step " .. i)
            end
            local res, why = guarded(guard, { r.guid }, function()
                return exec.set_transform(r.guid, step.position, step.rotation)
            end)
            -- Record the snapshot before checking: a failed call may have moved it.
            entries[#entries + 1] = snapshot(r)
            if not res then return fail("step " .. i .. " failed: " .. tostring(why)) end
        end
        return entries, { count = #plan.objects }
    elseif verb == "draw" or verb == "take" then
        local n = plan.count
        for i = 1, n do
            local dest
            if plan.target.kind == "hand" then
                dest = { hand = plan.seat }
            else
                dest = { position = M.layout(plan.target, plan.placement, i, n) }
                if not dest.position then return fail("the table has no position for the target") end
            end
            local guid, why = guarded(guard, { plan.source.guid }, function()
                return exec.take(plan.source.guid, dest)
            end)
            if not guid then return fail("step " .. i .. " failed: " .. tostring(why)) end
            if type(guid) == "string" then
                guard:mark(guid)
                entries[#entries + 1] = { guid = guid, created_from = plan.source.guid }
            else
                -- TTS may not give the GUID at once (OBJ-1): not revertible.
                entries[#entries + 1] = { created_from = plan.source.guid }
            end
        end
        return entries, { count = n }
    elseif verb == "put" then
        local c = plan.target.guid
        for i, r in ipairs(plan.objects) do
            local res, why = guarded(guard, { r.guid, c }, function() return exec.put(c, r.guid) end)
            if not res then return fail("step " .. i .. " failed: " .. tostring(why)) end
            local e = snapshot(r)
            e.inserted_into = c
            entries[#entries + 1] = e
        end
        return entries, { count = #plan.objects }
    elseif verb == "press" then
        local g = plan.target.guid
        local res, why = guarded(guard, { g }, function() return exec.press(g, plan.button.index, plan.seat) end)
        if not res then return nil, "the button press failed: " .. tostring(why) end
        entries[#entries + 1] = { pressed = g }
        return entries, { count = 1 }
    end
    -- pass, end_turn, ask: nothing on the table changes.
    return entries, { count = 0 }
end

-- Live TTS -------------------------------------------------------------------

-- Zone object types (UNVERIFIED: the type strings of TTS zones).
M.ZONE_TYPES = { Scripting = true, Hidden = true, Randomize = true, Layout = true, Fog = true }

local function obj(guid)
    local get = rawget(_G, "getObjectFromGUID") -- audit OBJ-3 (documented)
    return get and get(guid) or nil
end

local function hand_position(seat)
    -- UNVERIFIED: Player[colour].getHandTransform(1).position, and that an
    -- object moved there joins the hand.
    local players = rawget(_G, "Player")
    local p = players and players[seat]
    local t = p and p.getHandTransform and p.getHandTransform(1)
    return t and t.position or nil
end

local function take_params(dest, extra)
    local params = { smooth = true }
    for k, v in pairs(extra or {}) do params[k] = v end
    if dest.hand then
        params.position = hand_position(dest.hand)
        if not params.position then return nil end
    else
        params.position = dest.position
        params.rotation = dest.rotation
    end
    return params
end

--- The real TTS calls for perform/revert (call only inside TTS). UNVERIFIED
-- as a whole until the owner's desktop probe. Documented in the audit:
-- getObjectFromGUID (OBJ-3), setPositionSmooth / setRotationSmooth /
-- getPosition (OBJ-12), takeObject({ index }) (OBJ-8). UNVERIFIED: plain
-- {x,y,z} tables accepted as vectors; getObjects() listing zones and their
-- type strings; Player[colour].getHandTransform; takeObject's position /
-- rotation / smooth / guid parameters and its return value (and whether the
-- returned object's GUID is valid at once, OBJ-1); putObject; getButtons()
-- entries carrying click_function and function_owner; and calling a button's
-- click function through function_owner.call(name, params) (the documented
-- call passes ONE table, so click functions written as (obj, colour, alt)
-- may not see the colour). Never runs model text as code: the function name
-- comes from the object's own button, the model only picks an allowed button.
function M.live_exec()
    local exec = {}
    function exec.zones()
        local out = {}
        local get = rawget(_G, "getObjects") or rawget(_G, "getAllObjects")
        for _, o in ipairs(get and get() or {}) do
            local kind = o.type or o.tag
            if M.ZONE_TYPES[kind] then
                local name = o.getName()
                if type(name) == "string" and name ~= "" then
                    out[#out + 1] = { name = name, hidden = kind == "Hidden", position = vec(o.getPosition()) }
                end
            end
        end
        return out
    end
    function exec.set_transform(guid, pos, rot)
        local o = obj(guid)
        if not o then return nil, "no object" end
        o.setPositionSmooth(pos, false, false)
        if rot then o.setRotationSmooth(rot, false, false) end
        return true
    end
    function exec.to_hand(guid, seat)
        local o = obj(guid)
        local p = hand_position(seat)
        if not (o and p) then return nil, "no hand" end
        o.setPositionSmooth(p, false, false)
        return true
    end
    function exec.take(container_guid, dest)
        local c = obj(container_guid)
        local params = c and take_params(dest)
        if not params then return nil, "no container" end
        local taken = c.takeObject(params)
        if not taken then return nil, "empty" end
        local g = taken.getGUID()
        return (type(g) == "string" and g ~= "") and g or true
    end
    function exec.put(container_guid, guid)
        local c, o = obj(container_guid), obj(guid)
        if not (c and o) then return nil, "no object" end
        c.putObject(o)
        return true
    end
    function exec.take_guid(container_guid, guid, dest)
        local c = obj(container_guid)
        local params = c and take_params(dest, { guid = guid })
        if not params then return nil, "no container" end
        local taken = c.takeObject(params)
        return taken and guid or nil
    end
    -- Only for buttons the host marked "direct" (#89): the adapter hands
    -- every other press to a person. The click function is called through
    -- its owner's Object.call, which passes ONE table, so a handler written
    -- as function(obj, colour, alt) receives that table as `obj` and no
    -- colour (seen in TTS, 2026-12-07). There is no supported API to press
    -- a button as a colour. Never use getVar to fetch and call the function
    -- directly: in MoonSharp that failed after running part of the mod's
    -- function, leaving the table half-changed.
    function exec.press(guid, index, seat)
        local o = obj(guid)
        if not o then return nil, "no object" end
        for _, b in ipairs(o.getButtons() or {}) do
            if b.index == index then
                local owner = b.function_owner or rawget(_G, "Global")
                if not (owner and type(b.click_function) == "string") then return nil, "no click function" end
                owner.call(b.click_function, { o, seat, false })
                return true
            end
        end
        return nil, "no such button"
    end
    return exec
end

return M
