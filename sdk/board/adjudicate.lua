-- sdk/board/adjudicate.lua: the host's queue of disputed moves (issue #9).
--
--   local adjudicate_mod = require("sdk.board.adjudicate")
--   local q = assert(adjudicate_mod.new({
--       state = state,            -- sdk/state/state: the one authoritative state
--       adapter = game_adapter,   -- apply(tx, action) holds the game rules
--       on_revert = function(guid, entity, reason) ... move the object back ... end,
--       max_pending = 50,         -- optional, integer 1..500
--   }))
--   local id = q:submit(item)     -- id string, or (nil, reason)
--   q:pending()                   -- NEW array, oldest first
--   q:count()                     -- how many items are pending
--   q:accept(id)                  -- true, or (nil, reason)
--   q:revert(id)                  -- true, or (nil, "unknown id")
--   q:revert_all(reason)          -- number reverted
--   q:stats()                     -- NEW { submitted, accepted, reverted, pending }
--
--   item = { guid, entity, seat, kind, reason, action }; see submit().
--
-- When the game adapter rejects a human move (sdk/board/reconcile step 7:
-- validate did not return true), the host can decide here instead of the
-- automatic revert. The host is trusted (docs/ARCHITECTURE.md): Accept
-- applies the rejected move through ONE sdk/state transaction even though
-- validation failed; Revert asks the TTS glue (on_revert) to move the object
-- back. Pending items live in memory only - they are never saved, so after a
-- load the board is back at the saved positions and old disputes are void.
--
-- Pure Lua 5.2 / MoonSharp safe: no library beyond string/table/math.

local observation = require("sdk.security.observation")

local M = {}

M.DEFAULT_MAX_PENDING = 50
M.MAX_PENDING_CAP = 500

local function valid_text(s, max_len)
    return type(s) == "string" and #s >= 1 and #s <= max_len
end

-- The action type rule (sdk/state: action types are short identifiers).
local function valid_action_type(s)
    return type(s) == "string" and #s >= 1 and #s <= 32
        and string.find(s, "^[%w_%-%.]+$") ~= nil
end

local function is_count(n)
    return type(n) == "number" and n == math.floor(n) and n >= 1
end

local Adjudicator = {}
Adjudicator.__index = Adjudicator

--- New adjudication queue. options (all required): state (a sdk/state/state
-- with transact and revision), adapter (with apply - see the
-- sdk/board/reconcile contract) and on_revert, a function called as
-- on_revert(guid, entity, reason) when a dispute is reverted. Optional: max_pending (integer 1..500, default 50).
-- Returns (queue) or (nil, reason).
function M.new(options)
    options = options or {}
    local state = options.state
    if type(state) ~= "table" or type(state.transact) ~= "function"
        or type(state.revision) ~= "function" then
        return nil, "state required"
    end
    local adapter = options.adapter
    if type(adapter) ~= "table" or type(adapter.apply) ~= "function" then
        return nil, "adapter must have apply"
    end
    if type(options.on_revert) ~= "function" then
        return nil, "on_revert must be a function"
    end
    local max_pending = options.max_pending or M.DEFAULT_MAX_PENDING
    if not is_count(max_pending) or max_pending > M.MAX_PENDING_CAP then
        return nil, "bad max_pending"
    end
    return setmetatable({
        state = state,
        adapter = adapter,
        on_revert = options.on_revert,
        max_pending = max_pending,
        items = {}, -- array of pending items, oldest first
        seq = 0,    -- per-queue counter: ids "a1", "a2", ... are never reused
        submitted = 0,
        accepted = 0,
        reverted = 0, -- how often on_revert was asked to run (a failing callback still counts)
    }, Adjudicator)
end

-- The item at position i (internal; index 0 means "not found").
local function index_of(items, id)
    for i, item in ipairs(items) do
        if item.id == id then return i end
    end
    return 0
end

--- Queue a disputed move. item = { guid = string, entity = string,
-- seat = string, kind = string, reason = string, action = table }: guid,
-- entity, seat and kind are non-empty strings of at most 64 chars, reason a
-- string (kept truncated to 200 chars) and action a plain table whose `type`
-- is a string matching "^[%w_%-%.]+$" (1..32 chars); the action is deep-copied
-- (sdk/security/observation), so nothing the caller mutates later is applied.
-- Returns the new id ("a1", "a2", ... from a never-reused counter), or
-- (nil, "bad item") / (nil, "queue full").
function Adjudicator:submit(item)
    if type(item) ~= "table" then return nil, "bad item" end
    if not valid_text(item.guid, 64) or not valid_text(item.entity, 64)
        or not valid_text(item.seat, 64) or not valid_text(item.kind, 64) then
        return nil, "bad item"
    end
    if type(item.reason) ~= "string" then return nil, "bad item" end
    if type(item.action) ~= "table" or not valid_action_type(item.action.type) then
        return nil, "bad item"
    end
    local action = observation.plain_copy(item.action)
    if action == nil then return nil, "bad item" end
    if #self.items >= self.max_pending then return nil, "queue full" end

    self.seq = self.seq + 1
    local reason = item.reason
    if #reason > 200 then reason = string.sub(reason, 1, 200) end
    self.items[#self.items + 1] = {
        id = "a" .. self.seq,
        guid = item.guid,
        entity = item.entity,
        seat = item.seat,
        kind = item.kind,
        reason = reason,
        action = action,
    }
    self.submitted = self.submitted + 1
    return self.items[#self.items].id
end

--- NEW array, oldest first, of { id, guid, entity, seat, kind, reason,
-- action_type }: summaries only, so the action table itself (and anything
-- private inside it) never escapes to the host UI by accident.
function Adjudicator:pending()
    local out = {}
    for _, item in ipairs(self.items) do
        out[#out + 1] = {
            id = item.id,
            guid = item.guid,
            entity = item.entity,
            seat = item.seat,
            kind = item.kind,
            reason = item.reason,
            action_type = item.action.type,
        }
    end
    return out
end

--- How many items are pending.
function Adjudicator:count()
    return #self.items
end

--- Accept: apply the disputed move through ONE sdk/state transaction (the
-- host is trusted: validation failed, but the human's move stands). On
-- success the item is removed and true is returned. When the transaction
-- fails the item STAYS pending and (nil, tostring(reason)) is returned, so
-- the host can still choose Revert. Unknown id -> (nil, "unknown id").
-- The idempotency key carries the CURRENT state revision: queue ids restart
-- at "a1" for every new queue while the state keeps remembering (and
-- restoring) recent keys, so a bare "adjudicate:a1" would be rejected as a
-- "duplicate" after a save/load or a rewind. The revision changes on every
-- commit, which makes the key unique across sessions; the same id can never
-- be accepted twice in one session because accepted items are removed.
function Adjudicator:accept(id)
    local index = index_of(self.items, id)
    if index == 0 then return nil, "unknown id" end
    local item = self.items[index]
    local action = item.action
    local ok, why = self.state:transact(function(tx)
        return self.adapter.apply(tx, action)
    end, {
        actor = "host",
        action = action.type,
        event_type = "adjudicated",
        idempotency_key = "adjudicate:" .. item.id .. "@r" .. tostring(self.state:revision()),
    })
    if not ok then
        return nil, tostring(why)
    end
    table.remove(self.items, index)
    self.accepted = self.accepted + 1
    return true
end

--- Revert one dispute: ask on_revert to move the object back (a raising
-- callback is ignored), then remove the item. Returns true, or
-- (nil, "unknown id").
function Adjudicator:revert(id)
    local index = index_of(self.items, id)
    if index == 0 then return nil, "unknown id" end
    local item = self.items[index]
    pcall(self.on_revert, item.guid, item.entity, "host reverted")
    table.remove(self.items, index)
    self.reverted = self.reverted + 1
    return true
end

--- Revert every pending dispute, oldest first, as
-- on_revert(guid, entity, reason or "cleared"). Returns the number reverted.
function Adjudicator:revert_all(reason)
    local why = reason or "cleared"
    local items = self.items
    self.items = {} -- emptied first: a re-entrant on_revert sees a clean queue
    local n = 0
    for _, item in ipairs(items) do
        pcall(self.on_revert, item.guid, item.entity, why)
        self.reverted = self.reverted + 1
        n = n + 1
    end
    return n
end

--- NEW table { submitted, accepted, reverted, pending }. Mutating the result
-- never changes the counters.
function Adjudicator:stats()
    return {
        submitted = self.submitted,
        accepted = self.accepted,
        reverted = self.reverted,
        pending = #self.items,
    }
end

return M