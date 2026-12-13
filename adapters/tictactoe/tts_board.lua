-- adapters/tictactoe/tts_board.lua: the tic-tac-toe board on the TTS table (issue #10).
--
--   local tts_board = require("adapters.tictactoe.tts_board")
--   local board = tts_board.new({
--       game = game,           -- adapters/tictactoe/adapter.lua
--       registry = reg,        -- sdk/board/registry: piece entity <-> GUID
--       guard = guard,         -- sdk/board/suppress: marks our own moves
--       api = {                -- TTS functions, injected (nil outside TTS: then nothing happens)
--           spawn = function(params) return spawnObject(params) end,
--           get = getObjectFromGUID,
--           all = getAllObjects,
--           after = function(fn, s) Wait.time(fn, s) end, -- optional: enables the upright check
--       },
--   })
--   board:sync()                       -- spawn what is missing, map GUIDs, move pieces to the state
--   board:revert(guid, entity, reason) -- move one piece back to where the state has it
--
-- The board is a projection of the state (docs/ARCHITECTURE.md): sync()
-- asks the adapter's reconcileBoard() for a plan and carries it out. Every
-- object carries its key in `memo` ("mm_ttt:x1", "mm_ttt:cell5"), which TTS
-- keeps in the save (audit SP-8), so the GUID map is rebuilt from memos after
-- a load instead of trusting saved GUIDs (decision D19). Every scripted move
-- runs inside guard:run so the drop or pick-up events it may cause are not
-- taken for a human move (decision D20). Objects are looked up by GUID on
-- every use, never held across calls (decision D18).
--
-- Only built-in object types are spawned (adapters/tictactoe/board.lua):
-- no Workshop assets, no URLs. None of this has run in TTS yet; the in-game
-- checks are on the owner's checklist (#11).

local layout = require("adapters.tictactoe.board")

local M = {}

-- Seconds added to the suppression window for a smooth move (its duration
-- is undocumented, audit OBJ-13).
M.MOVE_GRACE = 2

-- Upright check (#104): this long after a spawn or a scripted move, any piece
-- tilted more than TILT_LIMIT degrees is stood up again in its place, at most
-- SETTLE_TRIES times in a row (so a piece that keeps falling cannot loop).
M.SETTLE_SECONDS = 2
M.TILT_LIMIT = 20
M.SETTLE_TRIES = 2

local Board = {}
Board.__index = Board

function M.new(options)
    options = options or {}
    assert(type(options.game) == "table", "tts_board needs the game adapter")
    assert(type(options.registry) == "table", "tts_board needs a registry")
    assert(type(options.guard) == "table", "tts_board needs a guard")
    local api = options.api
    if api ~= nil then
        assert(type(api.spawn) == "function" and type(api.get) == "function" and type(api.all) == "function",
            "api needs spawn, get and all")
        assert(api.after == nil or type(api.after) == "function", "api.after must be a function")
    end
    return setmetatable({
        game = options.game,
        registry = options.registry,
        guard = options.guard,
        api = api,
        spawning = {}, -- key -> true while a spawn callback is outstanding
        settle_pending = false,
        settle_tries = 0,
        smooth = options.smooth ~= false,
        disposed = false,
    }, Board)
end

-- Plain description of the board objects on the table ({ guid, memo, position }).
local function scan(api)
    local list = {}
    local ok, objects = pcall(api.all)
    if not ok or type(objects) ~= "table" then return list end
    for _, obj in ipairs(objects) do
        local okm, memo = pcall(function() return obj.memo end)
        -- Skip objects still spawning: their GUID is not reliable yet (audit OBJ-1).
        local oks, spawning = pcall(function() return obj.spawning end)
        if okm and layout.key_from_memo(memo) and not (oks and spawning == true) then
            local okg, guid = pcall(obj.getGUID)
            local okp, pos = pcall(obj.getPosition)
            if okg and type(guid) == "string" then
                list[#list + 1] = { guid = guid, memo = memo,
                    position = okp and type(pos) == "table" and { x = pos.x, z = pos.z } or nil }
            end
        end
    end
    return list
end

local function vec(p)
    return { x = p.x, y = p.y, z = p.z }
end

-- Map a piece to a GUID, whatever the registry held before.
function Board:bind(key, guid)
    local reg = self.registry
    local current = reg:entity_for(guid)
    if current and current ~= key then reg:unbind_guid(guid) end
    if reg:guid_for(key) then
        return reg:rebind(key, guid)
    end
    return reg:bind(guid, key)
end

-- Move one object (by GUID) inside the suppression guard. Returns true if moved.
function Board:move(guid, position)
    if not self.api then return false end
    local ok, obj = pcall(self.api.get, guid)
    if not ok or obj == nil then return false end
    local target = vec(position)
    local smooth = self.smooth
    local done = self.guard:run(guid, function()
        if smooth then obj.setPositionSmooth(target, false, true) else obj.setPosition(target) end
        obj.setRotation({ x = 0, y = 0, z = 0 })
    end, M.MOVE_GRACE)
    return done == true
end

local function find_spec(key)
    for _, spec in ipairs(layout.objects()) do
        if spec.key == key then return spec end
    end
    return nil
end

function Board:spawn(key)
    if self.spawning[key] then return end
    local spec = find_spec(key)
    if not spec then return end
    local position = spec.position
    if spec.piece then position = layout.target_position(key, self.game.piece_cell(key)) end
    self.spawning[key] = true
    local board = self
    local function finish(obj)
        board.spawning[key] = nil
        if board.disposed or obj == nil then return end
        pcall(function()
            obj.memo = spec.memo
            obj.setName(spec.name)
            obj.setColorTint(spec.tint)
            if spec.locked then
                obj.setLock(true)
                obj.interactable = false
            end
        end)
        if spec.piece then
            local okg, guid = pcall(obj.getGUID)
            if okg and type(guid) == "string" then board:bind(key, guid) end
            board:schedule_settle()
        end
    end
    local ok, obj = pcall(self.api.spawn, {
        type = spec.type,
        position = vec(position),
        rotation = { x = 0, y = 0, z = 0 },
        scale = vec(spec.scale),
        sound = false,
        snap_to_grid = false,
        callback_function = finish,
    })
    if not ok then
        self.spawning[key] = nil
        return
    end
    -- The memo can be set at once; the GUID is only reliable in the callback (audit OBJ-1).
    if obj ~= nil then pcall(function() obj.memo = spec.memo end) end
end

-- Degrees away from upright about one axis (0..180).
local function tilt(angle)
    if type(angle) ~= "number" or angle ~= angle then return 0 end
    local a = angle % 360
    if a > 180 then a = 360 - a end
    return a
end

--- Is this object tipped over? Rotation about y (turning on the spot) is fine.
function M.is_tipped(rotation)
    if type(rotation) ~= "table" then return false end
    return tilt(rotation.x) > M.TILT_LIMIT or tilt(rotation.z) > M.TILT_LIMIT
end

--- Stand up every bound piece that tipped over, in the place the state has
-- it. Returns the number of pieces stood up. Runs SETTLE_SECONDS after a
-- spawn or a scripted move when the api has `after`.
function Board:settle()
    self.settle_pending = false
    if not self.api or self.disposed then return 0 end
    local fixed = 0
    for _, b in ipairs(self.registry:bindings()) do
        local key, guid = b.entity, b.guid
        local cell = self.game.piece_cell(key)
        local ok, obj = pcall(self.api.get, guid)
        if cell ~= nil and ok and obj ~= nil then
            local okr, rotation = pcall(function() return obj.getRotation() end)
            -- Never pull a piece out of a player's hand (Object.held_by_color).
            local okh, held = pcall(function() return obj.held_by_color end)
            local in_hand = okh and held ~= nil and held ~= ""
            if okr and not in_hand and M.is_tipped(rotation)
                and self:move(guid, layout.target_position(key, cell)) then
                fixed = fixed + 1
            end
        end
    end
    if fixed > 0 and self.settle_tries < M.SETTLE_TRIES then
        self.settle_tries = self.settle_tries + 1
        self:schedule_settle(true)
    else
        self.settle_tries = 0
    end
    return fixed
end

--- Ask for one upright check soon (no-op without api.after, or if one is due).
function Board:schedule_settle(retry)
    if not self.api or not self.api.after or self.disposed or self.settle_pending then return false end
    if not retry then self.settle_tries = 0 end
    self.settle_pending = true
    local board = self
    local ok = pcall(self.api.after, function() board:settle() end, M.SETTLE_SECONDS)
    if not ok then self.settle_pending = false end
    return ok
end

--- Bring the table in line with the state: map GUIDs from memos, spawn
-- missing objects, move pieces to their cells or home slots. Returns the
-- plan that was carried out (or nil outside TTS).
function Board:sync()
    if not self.api or self.disposed then return nil end
    local plan = self.game.reconcileBoard(scan(self.api), self.registry:bindings())
    for _, entity in ipairs(plan.unbind) do self.registry:unbind_entity(entity) end
    for _, b in ipairs(plan.bind) do self:bind(b.key, b.guid) end
    for _, key in ipairs(plan.spawn) do self:spawn(key) end
    for _, m in ipairs(plan.move) do self:move(m.guid, m.position) end
    if #plan.spawn > 0 or #plan.move > 0 then self:schedule_settle() end
    return plan
end

--- on_revert for sdk/board reconcile/adjudicate: put the piece back where
-- the state has it (its cell, or its home slot).
function Board:revert(guid, entity, _reason)
    local cell = self.game.piece_cell(entity)
    if cell == nil then return false end
    if self:move(guid, layout.target_position(entity, cell)) then
        self:schedule_settle()
        return true
    end
    self:sync() -- the object is gone: respawn it
    return false
end

--- Stop acting (onLoad after a rewind builds a new board): late spawn
-- callbacks then do nothing.
function Board:dispose()
    self.disposed = true
end

return M
