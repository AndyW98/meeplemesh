-- sdk/state/revision.lua: the canonical state revision counter (issue #6).
--
--   local revision_mod = require("sdk.state.revision")
--   local rev = revision_mod.new()   -- starts at 0
--   rev:get()                    -- current revision
--   rev:bump()                   -- after a committed mutation; returns the new revision
--   rev:set(n)                   -- restore / rewind (non-negative integer)
--   rev:serialize()              -- { revision = n } for snapshots and onSave
--
-- This counter is the single ordering device for the canonical state
-- (sdk/state/state.lua): every committed transaction bumps it exactly once,
-- and every agent request is tagged with the revision it was built against,
-- so a reply whose expected revision no longer matches is stale and is
-- rejected without mutation (docs/ARCHITECTURE.md, "Adapter contract").
--
-- The agent queue (sdk/agents/queue.lua) also uses this counter directly to
-- tag and stale-check its requests. When an adapter applies actions through
-- state transactions, the transaction owns the bump (see sdk/state/README.md
-- for the integration note).
--
-- Pure Lua 5.2 / MoonSharp safe: no library beyond assert/math.

local M = {}

local Revision = {}
Revision.__index = Revision

local function is_revision(n)
    return type(n) == "number" and n >= 0 and n == math.floor(n)
end

--- New revision counter starting at `start` (default 0).
function M.new(start)
    if start == nil then start = 0 end
    assert(is_revision(start), "revision must be a non-negative integer")
    return setmetatable({ value = start }, Revision)
end

function Revision:get()
    return self.value
end

function Revision:bump()
    self.value = self.value + 1
    return self.value
end

function Revision:set(n)
    assert(is_revision(n), "revision must be a non-negative integer")
    self.value = n
    return n
end

function Revision:serialize()
    return { revision = self.value }
end

--- Rebuild from serialize() output. Returns (revision) or (nil, reason).
function M.restore(data)
    if type(data) ~= "table" or not is_revision(data.revision) then
        return nil, "invalid revision data"
    end
    return M.new(data.revision)
end

return M
