-- MOCK: a tiny Tabletop Simulator object world for headless tests. NOT the real TTS API.
--
-- Companion to tests/stubs/tts.lua (print, Wait, JSON, WebRequest) and
-- tests/stubs/tts_ui.lua (UI, Player). Installs the object globals the
-- tic-tac-toe board driver uses, imitating the documented API (audit IDs in
-- docs/developer/tts-api-audit.md):
--   spawnObject(params) -> object; `spawning` is true and the GUID not
--     reliable until the spawn callback ran (OBJ-1); callback_function(obj)
--     runs one frame later through Wait.frames (timing in TTS is undocumented).
--   getObjectFromGUID(guid) -> object or nil (OBJ-3); getAllObjects().
--   Object: getGUID, getPosition, setPosition, setPositionSmooth (instant
--     here: TTS timing is undocumented, OBJ-13), setRotation, setLock,
--     setName, setColorTint, memo and interactable fields, destruct.
--   Time.time: the fake Wait clock (seconds).
-- Nothing here shows how TTS really behaves; results are "mocked".
--
--   local world = require("tests.harness.tts_world").install(env) -- env from tts.install()
--   world:drop("White", guid, x, z)   -- a player drops an object at (x, z): fires onObjectDrop
--   world.echo = "White"              -- also fire onObjectDrop for SCRIPTED moves, with this
--                                     -- colour (EVT-15/EVT-16 are unknown in TTS)
--   world:reassign_guids()            -- give every object a new GUID (OBJ-5 is unverified)
--   world:uninstall()

local M = { MOCK = true }

local NAMES = { "spawnObject", "getObjectFromGUID", "getAllObjects", "Time" }

local World = {}
World.__index = World

local function copy_vec(v)
    return { x = v.x or v[1] or 0, y = v.y or v[2] or 0, z = v.z or v[3] or 0 }
end

function World:new_guid()
    self.next_guid = self.next_guid + 1
    return string.format("%06x", self.next_guid)
end

function World:make_object(params)
    local world = self
    local obj = {
        type = params.type,
        memo = nil,
        interactable = true,
        locked = false,
        name = "",
        position = copy_vec(params.position or {}),
        rotation = copy_vec(params.rotation or {}),
        scale = copy_vec(params.scale or { x = 1, y = 1, z = 1 }),
        moves = 0,
    }
    obj.guid = world:new_guid()
    function obj.getGUID() return obj.guid end
    function obj.getPosition() return { x = obj.position.x, y = obj.position.y, z = obj.position.z } end
    local function moved(v)
        obj.position = copy_vec(v)
        obj.moves = obj.moves + 1
        if world.echo and type(_G.onObjectDrop) == "function" then
            _G.onObjectDrop(world.echo, obj) -- a scripted move seen as a drop (worst case for EVT-15)
        end
    end
    function obj.setPosition(v) moved(v) end
    function obj.setPositionSmooth(v, _collide, _fast) moved(v) end
    function obj.setRotation(v) obj.rotation = copy_vec(v) end
    function obj.getRotation()
        local r = obj.rotation or { x = 0, y = 0, z = 0 }
        return { x = r.x, y = r.y, z = r.z }
    end
    function obj.setLock(b) obj.locked = b end
    function obj.setName(n) obj.name = n end
    function obj.setColorTint(c) obj.tint = c end
    function obj.destruct()
        world.objects[obj.guid] = nil
        return true
    end
    return obj
end

function World:spawn(params)
    assert(type(params) == "table" and type(params.type) == "string", "spawnObject needs a type")
    self.spawned = self.spawned + 1
    local obj = self:make_object(params)
    self.objects[obj.guid] = obj
    local callback = params.callback_function or function() end
    if self.instant_callbacks then
        callback(obj)
    else
        obj.spawning = true -- the GUID is reliable only once spawning ends (OBJ-1)
        self.env.wait.frames(function()
            obj.spawning = false
            if self.objects[obj.guid] then callback(obj) end
        end, 1)
    end
    return obj
end

--- A player drops object `guid` at (x, z): moves it and fires onObjectDrop.
function World:drop(player, guid, x, z)
    local obj = assert(self.objects[guid], "no object " .. tostring(guid))
    obj.position = { x = x, y = obj.position.y, z = z }
    if type(_G.onObjectDrop) == "function" then _G.onObjectDrop(player, obj) end
    return obj
end

--- Objects sorted by GUID (deterministic).
function World:list()
    local guids = {}
    for guid in pairs(self.objects) do guids[#guids + 1] = guid end
    table.sort(guids)
    local out = {}
    for i, guid in ipairs(guids) do out[i] = self.objects[guid] end
    return out
end

--- The object whose memo is `memo`, or nil.
function World:by_memo(memo)
    for _, obj in ipairs(self:list()) do
        if obj.memo == memo then return obj end
    end
    return nil
end

--- Give every object a new GUID (what a load might do; OBJ-5 is unverified).
function World:reassign_guids()
    local objects = self:list()
    self.objects = {}
    for _, obj in ipairs(objects) do
        obj.guid = self:new_guid()
        self.objects[obj.guid] = obj
    end
end

function World:uninstall()
    for name, entry in pairs(self.saved) do rawset(_G, name, entry.value) end
end

--- Install the object globals. env: the table returned by tts.install()
-- (its fake Wait clock drives spawn callbacks and Time.time).
function M.install(env, options)
    options = options or {}
    local world = setmetatable({ env = env, objects = {}, next_guid = 0, spawned = 0, saved = {},
        instant_callbacks = options.instant_callbacks == true, echo = nil }, World)
    for _, name in ipairs(NAMES) do world.saved[name] = { value = rawget(_G, name) } end
    _G.spawnObject = function(params) return world:spawn(params) end
    _G.getObjectFromGUID = function(guid) return world.objects[guid] end
    _G.getAllObjects = function() return world:list() end
    -- Time is userdata in TTS (tests/stubs/tts.lua M.userdata).
    _G.Time = require("tts").userdata(setmetatable({}, {
        __index = function(_, k) if k == "time" then return env.wait.now end end,
    }))
    return world
end

return M
