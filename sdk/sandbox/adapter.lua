-- sdk/sandbox/adapter.lua: the generic-mode adapter (issues #14, #15, #64).
--
--   local sandbox = require("sdk.sandbox.adapter")
--   local adapter = assert(sandbox.new({
--       api = reader.live_api(),       -- or a fake table api in tests
--       active_seat = "Red",           -- optional; or a function() -> seat; set_active_seat() later
--       private_areas = { ... },       -- optional, see sdk/sandbox/observe.lua (#61)
--       labels = { [guid] = "..." },   -- optional extra labels (#61)
--   }))
--   queue_mod.new({ adapter = adapter, ... })   -- observe + apply only
--
-- Works with ANY existing TTS table and no game-specific code: observe(seat)
-- reads the live table (sdk/sandbox/reader), keeps stable handles
-- (sdk/sandbox/handles) and builds the seat's privacy-filtered view
-- (sdk/sandbox/observe). It has NO legalActions and NO validate (optional
-- adapter features, sdk/agents/README.md): moves are not pre-checked and the
-- humans at the table dispute illegal ones.
--
-- apply(envelope) is a STUB until issue #16 (generic physical actions): it
-- changes nothing and returns false, "not implemented", so the agent queue
-- hands the decision to a human. Not wired into mod/global.lua yet.

local reader = require("sdk.sandbox.reader")
local handles_mod = require("sdk.sandbox.handles")
local observe_mod = require("sdk.sandbox.observe")

local M = {}

M.APPLY_NOT_IMPLEMENTED = "not implemented"

--- New generic adapter. options: api (reader api, required), handles
-- (a sdk/sandbox/handles table, optional), active_seat (string or
-- function() -> string, optional), private_areas, labels (optional).
-- Returns (adapter) or (nil, reason).
function M.new(options)
    options = options or {}
    local api = options.api
    if type(api) ~= "table" or type(api.objects) ~= "function" or type(api.hand_colors) ~= "function"
        or type(api.hand_objects) ~= "function" then
        return nil, "api needs objects, hand_colors and hand_objects"
    end
    local handles = options.handles
    if handles == nil then
        local err
        handles, err = handles_mod.new()
        if not handles then return nil, err end
    end
    local active = options.active_seat
    local adapter = { handles = handles, mode = "generic" }

    --- Host control: set (or clear with nil) whose turn it is.
    function adapter.set_active_seat(seat)
        active = seat
    end

    local function active_seat()
        if type(active) == "function" then
            local ok, s = pcall(active)
            return ok and s or nil
        end
        return active
    end

    --- The seat's view (plain data). Reads the live table each call.
    function adapter.observe(seat)
        local records = reader.read(api)
        local view, err = observe_mod.build(records, handles, {
            seat = seat,
            active_seat = active_seat(),
            private_areas = options.private_areas,
            labels = options.labels,
        })
        if not view then error(err, 0) end
        return view
    end

    --- STUB (#16): generic physical actions are not implemented yet.
    function adapter.apply(_envelope)
        return false, M.APPLY_NOT_IMPLEMENTED
    end

    --- A state change replaced an object (onObjectStateChange, audit OBJ-7).
    function adapter.on_state_change(old_guid, new_guid)
        return handles:rebind(old_guid, new_guid)
    end

    --- Host data for onSave: handles only (no names of private objects).
    function adapter.serialize()
        return { version = 1, handles = handles:serialize() }
    end

    --- Restore handles from serialize() output. Returns true or (nil, reason).
    function adapter.restore(data)
        if type(data) ~= "table" or data.version ~= 1 then return nil, "invalid sandbox data" end
        local h, err = handles_mod.restore(data.handles)
        if not h then return nil, err end
        handles = h
        adapter.handles = h
        return true
    end

    return adapter
end

return M
