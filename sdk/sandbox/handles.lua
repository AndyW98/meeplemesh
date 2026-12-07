-- sdk/sandbox/handles.lua: short stable handles for table objects (issue #14).
--
--   local handles_mod = require("sdk.sandbox.handles")
--   local h = handles_mod.new()
--   h:sync(records, is_public)       -- bind every GUID not seen before
--   h:handle(guid)                   -- "soldier_3", "unknown_token_4", or nil
--   h:opaque(guid)                   -- name-free alias for hidden views ("card_12")
--   h:resolve("soldier_3")       -- GUID, for later actions (#16)
--   h:rebind(old_guid, new_guid)     -- a state change replaced the object (audit OBJ-7)
--   local data = h:serialize()       -- for onSave; handles_mod.restore(data) rebuilds
--
-- Handles are what the model sees instead of GUIDs. The primary mapping is
-- a sdk/board/registry (GUID <-> handle, one-to-one, rebind, snapshot), so
-- handles are entity ids in the registry's sense.
--
-- Privacy rule: a handle is built from the object's NAME only when the
-- object was public when it was first bound (is_public(record) == true).
-- An object first seen in a hand, face down, in a hidden area or otherwise
-- private gets a name-free handle from its type ("card_7"), so a handle can
-- never reveal a private name, in a prompt or in the save. A name-based
-- handle of an object that later becomes hidden (picked into a hand, flipped)
-- is still not shown for it: observe.lua uses h:opaque(guid) for anything
-- the seat cannot fully see, and opaque() is always name-free.
--
-- Unnamed objects (no usable name) get "unknown_<type>_<n>" and are counted
-- (h:stats().unnamed) so the host can see what needs labelling.
--
-- Stability: handles survive re-reads (sync never renames a bound GUID),
-- GUID changes (rebind) and save/load (serialize/restore). If TTS assigns
-- new GUIDs on load (audit OBJ-5, unverified), restored handles point at
-- GUIDs that no longer exist and the objects get new handles on the next
-- sync; h:prune(records) releases the dead ones.

local registry_mod = require("sdk.board.registry")

local M = {}

M.MAX_SLUG = 24

-- Type words for handles and descriptions. Unknown types become "token".
M.NOUNS = {
    Card = "card", Deck = "deck", Bag = "bag", Infinite = "bag", Dice = "die",
    Tile = "tile", Figurine = "figure", Board = "board", Coin = "coin", Chip = "chip",
    Block = "block", Generic = "token", Token = "token", Notecard = "note", Counter = "counter",
    Calculator = "counter", Tablet = "tablet", Checker = "checker", Chess = "piece",
    ["3D Text"] = "text", Domino = "domino", Mahjong = "tile", Jigsaw = "puzzle_piece",
}

function M.noun(kind)
    return M.NOUNS[kind or ""] or "token"
end

--- Lower-case slug of `name` ("Red Soldier (big)" -> "red_soldier_big"), or
-- nil when nothing usable is left (no letter). BBCode tags like [b] are
-- dropped first.
function M.slug(name)
    if type(name) ~= "string" then return nil end
    local s = string.gsub(name, "%[[^%]]*%]", " ")
    s = string.lower(s)
    s = string.gsub(s, "[^%w]+", "_")
    s = string.gsub(s, "^_+", "")
    s = string.gsub(s, "_+$", "")
    if #s > M.MAX_SLUG then
        s = string.sub(s, 1, M.MAX_SLUG)
        s = string.gsub(s, "_+$", "")
    end
    if not string.find(s, "%a") then return nil end
    return s
end

local Handles = {}
Handles.__index = Handles

--- New handle table. options: max_bindings (passed to the registry).
-- Returns (handles) or (nil, reason).
function M.new(options)
    local reg, err = registry_mod.new(options)
    if not reg then return nil, err end
    return setmetatable({
        reg = reg,                 -- guid <-> primary handle
        aliases = {},              -- guid -> opaque alias (only when different from the handle)
        by_alias = {},             -- opaque alias -> guid
        unnamed = {},              -- guid -> true for "unknown_" handles
        counter = 0,
    }, Handles)
end

function Handles:next_number()
    self.counter = self.counter + 1
    return self.counter
end

--- Bind `record.guid` if new. public: whether the object was publicly
-- visible at this moment (decides whether the name may go into the handle).
-- Returns the handle, or (nil, reason).
function Handles:bind(record, public)
    if type(record) ~= "table" or type(record.guid) ~= "string" then return nil, "bad record" end
    local existing = self.reg:entity_for(record.guid)
    if existing then return existing end
    local noun = M.noun(record.type)
    local slug = M.slug(record.name)
    local base
    if slug == nil then
        base = "unknown_" .. noun
    elseif public then
        base = slug
    else
        base = noun -- named but private at first sight: never put the name in the handle
    end
    local handle = base .. "_" .. self:next_number()
    local ok, err = self.reg:bind(record.guid, handle)
    if not ok then return nil, err end
    if slug == nil then self.unnamed[record.guid] = true end
    if base ~= noun and base ~= "unknown_" .. noun then
        -- Name-based handle: remember the type noun for opaque() later.
        self.aliases[record.guid] = { noun = noun }
    end
    return handle
end

--- Bind every record not seen before. is_public(record) -> boolean decides
-- whether a name may be used (default: never, i.e. type-only handles).
-- Returns the number of new bindings.
function Handles:sync(records, is_public)
    local n = 0
    for _, r in ipairs(records or {}) do
        if type(r) == "table" and type(r.guid) == "string" and not self.reg:entity_for(r.guid) then
            local public = false
            if is_public then
                local ok, v = pcall(is_public, r)
                public = ok and v == true
            end
            if self:bind(r, public) then n = n + 1 end
        end
    end
    return n
end

function Handles:handle(guid)
    return self.reg:entity_for(guid)
end

--- A name-free alias for `guid`: the handle itself when it is already
-- name-free, else a lazily allocated "<type>_<n>". Nil for unknown GUIDs.
function Handles:opaque(guid)
    local handle = self.reg:entity_for(guid)
    if not handle then return nil end
    local a = self.aliases[guid]
    if a == nil then return handle end
    if a.alias == nil then
        a.alias = a.noun .. "_" .. self:next_number()
        self.by_alias[a.alias] = guid
    end
    return a.alias
end

--- GUID for a handle or an opaque alias, or nil.
function Handles:resolve(handle)
    if type(handle) ~= "string" then return nil end
    return self.reg:guid_for(handle) or self.by_alias[handle]
end

--- A state change replaced the object (audit OBJ-7, onObjectStateChange):
-- move its handle (and alias) to the new GUID. Returns true or (nil, reason).
function Handles:rebind(old_guid, new_guid)
    local handle = self.reg:entity_for(old_guid)
    if not handle then return nil, "unknown guid" end
    local ok, err = self.reg:rebind(handle, new_guid)
    if not ok then return nil, err end
    if old_guid ~= new_guid then
        local a = self.aliases[old_guid]
        self.aliases[old_guid] = nil
        self.aliases[new_guid] = a
        if a and a.alias then self.by_alias[a.alias] = new_guid end
        self.unnamed[new_guid] = self.unnamed[old_guid]
        self.unnamed[old_guid] = nil
    end
    return true
end

--- Release handles whose GUID is not among `records` (destroyed objects, or
-- GUIDs that did not survive a load). Returns the number released. Do not
-- call with a partial read: objects inside containers are not records.
function Handles:prune(records)
    local live = {}
    for _, r in ipairs(records or {}) do
        if type(r) == "table" and r.guid then live[r.guid] = true end
    end
    local n = 0
    for _, b in ipairs(self.reg:bindings()) do
        if not live[b.guid] then
            self.reg:unbind_guid(b.guid)
            local a = self.aliases[b.guid]
            if a and a.alias then self.by_alias[a.alias] = nil end
            self.aliases[b.guid] = nil
            self.unnamed[b.guid] = nil
            n = n + 1
        end
    end
    return n
end

--- { bound = n, unnamed = n }: how many objects have handles, and how many of
-- those have no usable name (they need a label, issue #61).
function Handles:stats()
    local unnamed = 0
    for guid in pairs(self.unnamed) do
        if self.reg:entity_for(guid) then unnamed = unnamed + 1 end
    end
    return { bound = self.reg:count(), unnamed = unnamed }
end

--- Plain snapshot for onSave. Holds handles and GUIDs only: handles are
-- name-based only for objects that were public when first bound.
function Handles:serialize()
    local aliases, unnamed = {}, {}
    for guid, a in pairs(self.aliases) do
        aliases[#aliases + 1] = { guid = guid, noun = a.noun, alias = a.alias }
    end
    table.sort(aliases, function(x, y) return x.guid < y.guid end)
    for guid in pairs(self.unnamed) do unnamed[#unnamed + 1] = guid end
    table.sort(unnamed)
    return { version = 1, counter = self.counter, registry = self.reg:serialize(),
        aliases = aliases, unnamed = unnamed }
end

--- Rebuild from serialize() output. Strict: anything malformed rejects the
-- whole snapshot. Returns (handles) or (nil, reason).
function M.restore(data, options)
    if type(data) ~= "table" or data.version ~= 1 or type(data.counter) ~= "number"
        or data.counter < 0 or data.counter % 1 ~= 0 then
        return nil, "invalid handles data"
    end
    local reg, err = registry_mod.restore(data.registry, options)
    if not reg then return nil, err end
    local h = setmetatable({ reg = reg, aliases = {}, by_alias = {}, unnamed = {}, counter = data.counter },
        Handles)
    for _, a in ipairs(type(data.aliases) == "table" and data.aliases or {}) do
        if type(a) ~= "table" or type(a.guid) ~= "string" or type(a.noun) ~= "string"
            or not reg:entity_for(a.guid) or (a.alias ~= nil and type(a.alias) ~= "string") then
            return nil, "invalid alias"
        end
        h.aliases[a.guid] = { noun = a.noun, alias = a.alias }
        if a.alias then h.by_alias[a.alias] = a.guid end
    end
    for _, guid in ipairs(type(data.unnamed) == "table" and data.unnamed or {}) do
        if type(guid) ~= "string" then return nil, "invalid unnamed list" end
        h.unnamed[guid] = true
    end
    return h
end

return M
