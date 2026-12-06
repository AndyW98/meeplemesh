-- sdk/board/registry.lua: the GUID <-> entity mapping (issue #7).
--
--   local registry_mod = require("sdk.board.registry")
--   local reg = assert(registry_mod.new())           -- options: max_bindings
--   reg:bind(guid, entity_id)      -- true, or (nil, reason); one-to-one
--   reg:entity_for(guid)           -- canonical entity id for a GUID, or nil
--   reg:guid_for(entity_id)        -- GUID for an entity, or nil
--   reg:unbind_guid(guid)          -- true if it was bound, else false
--   reg:unbind_entity(entity_id)   -- true if it was bound, else false
--   reg:rebind(entity_id, new_guid) -- move an entity to a new GUID
--   reg:serialize()                -- { version = 1, bindings = ... }; M.restore rebuilds
--
-- Maps TTS object GUIDs to the canonical entity ids of sdk/state, strictly
-- one-to-one: one GUID per entity and one entity per GUID. Pure data with no
-- TTS calls: the adapter owns which GUID means which entity and when to bind.
--
-- GUIDs can change underneath us, so rebind() exists: a state change spawns a
-- new object with a new GUID (audit OBJ-7, documented), and nothing guarantees
-- GUIDs survive a load, copy or paste (OBJ-5, OBJ-6, unverified - see
-- docs/developer/tts-api-audit.md section 11). The entity id is the stable
-- side of the mapping; rebind() keeps it and moves the GUID.
--
-- Pure Lua 5.2 / MoonSharp safe: no library beyond string/table/math/assert.

local M = {}

M.DEFAULT_MAX_BINDINGS = 10000
M.MAX_BINDINGS_CAP = 100000

local function valid_guid(s)
    return type(s) == "string" and #s >= 1 and #s <= 32
        and string.find(s, "^[%w]+$") ~= nil
end

-- Same rule as sdk/state/state.lua valid_id.
local function valid_entity_id(s)
    return type(s) == "string" and #s >= 1 and #s <= 64
        and string.find(s, "^[%w_%-%.]+$") ~= nil
end

local function is_count(n)
    return type(n) == "number" and n == math.floor(n) and n >= 0
end

local Registry = {}
Registry.__index = Registry

--- New registry. options: max_bindings (integer 1..100000, default 10000).
-- Returns (registry) or (nil, reason).
function M.new(options)
    options = options or {}
    local max_bindings = options.max_bindings or M.DEFAULT_MAX_BINDINGS
    if not is_count(max_bindings) or max_bindings < 1 or max_bindings > M.MAX_BINDINGS_CAP then
        return nil, "max_bindings must be an integer 1.." .. M.MAX_BINDINGS_CAP
    end
    return setmetatable({
        by_guid = {},
        by_entity = {},
        n = 0,
        max_bindings = max_bindings,
    }, Registry)
end

-- Bindings ------------------------------------------------------------------

--- Bind a GUID to an entity, one-to-one. Binding the SAME guid to the SAME
-- entity again is a no-op success. Returns true or (nil, reason).
function Registry:bind(guid, entity_id)
    if not valid_guid(guid) then return nil, "bad guid" end
    if not valid_entity_id(entity_id) then return nil, "bad entity id" end
    if self.by_guid[guid] == entity_id then return true end
    if self.by_guid[guid] then return nil, "guid already bound" end
    if self.by_entity[entity_id] then return nil, "entity already bound" end
    if self.n >= self.max_bindings then return nil, "binding limit reached" end
    self.by_guid[guid] = entity_id
    self.by_entity[entity_id] = guid
    self.n = self.n + 1
    return true
end

--- Remove the binding of a GUID. True if it was bound, false if not.
function Registry:unbind_guid(guid)
    local entity_id = self.by_guid[guid]
    if not entity_id then return false end
    self.by_guid[guid] = nil
    self.by_entity[entity_id] = nil
    self.n = self.n - 1
    return true
end

--- Remove the binding of an entity. True if it was bound, false if not.
function Registry:unbind_entity(entity_id)
    local guid = self.by_entity[entity_id]
    if not guid then return false end
    self.by_guid[guid] = nil
    self.by_entity[entity_id] = nil
    self.n = self.n - 1
    return true
end

--- Move an existing entity to a new GUID, releasing the old one (the
-- documented way to survive a state change, audit OBJ-7). Returns true or
-- (nil, reason): "bad guid", "unknown entity" or "guid already bound" (the
-- new GUID belongs to a DIFFERENT entity).
function Registry:rebind(entity_id, new_guid)
    if not valid_guid(new_guid) then return nil, "bad guid" end
    local guid = self.by_entity[entity_id]
    if not guid then return nil, "unknown entity" end
    if guid == new_guid then return true end
    if self.by_guid[new_guid] then return nil, "guid already bound" end
    self.by_guid[guid] = nil
    self.by_guid[new_guid] = entity_id
    self.by_entity[entity_id] = new_guid
    return true
end

-- Reads (always copies: internal tables never escape) -------------------------

function Registry:entity_for(guid)
    return self.by_guid[guid]
end

function Registry:guid_for(entity_id)
    return self.by_entity[entity_id]
end

function Registry:count()
    return self.n
end

--- NEW array of { guid = ..., entity = ... } sorted by entity id.
function Registry:bindings()
    local entity_ids = {}
    for entity_id in pairs(self.by_entity) do entity_ids[#entity_ids + 1] = entity_id end
    table.sort(entity_ids)
    local out = {}
    for _, entity_id in ipairs(entity_ids) do
        out[#out + 1] = { guid = self.by_entity[entity_id], entity = entity_id }
    end
    return out
end

-- Snapshots --------------------------------------------------------------------

function Registry:serialize()
    return { version = 1, bindings = self:bindings() }
end

--- Rebuild from serialize() output. options (max_bindings) goes to M.new.
-- Strict: any malformed part rejects the whole snapshot and nothing is
-- applied half-way (the host decides what to do with a corrupt save).
-- Returns (registry) or (nil, reason).
function M.restore(data, options)
    if type(data) ~= "table" or data.version ~= 1 or type(data.bindings) ~= "table" then
        return nil, "invalid registry data"
    end
    local reg, err = M.new(options)
    if not reg then return nil, err end
    for _, item in ipairs(data.bindings) do
        if type(item) ~= "table" then return nil, "invalid binding" end
        local ok, reason = reg:bind(item.guid, item.entity)
        if not ok then return nil, reason end
    end
    return reg
end

return M
