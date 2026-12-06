-- sdk/state/revision.lua: MINIMAL state-revision stub (issue #5).
--
-- LIMITATION: this is only a monotonically increasing counter so the agent
-- queue (sdk/agents/queue.lua) can tag requests with an expected revision and
-- discard stale replies. It is NOT the canonical state: there are no
-- entities, transactions, event log or snapshots here. The real state module
-- (revisions bumped by committed transactions, serialize/restore of the whole
-- state) is issue #6, planned for iteration 2. Until then the queue bumps the
-- revision itself after every applied action.
--
--   local revision = require("sdk.state.revision")
--   local rev = revision.new()   -- starts at 0
--   rev:get()                    -- current revision
--   rev:bump()                   -- after a committed mutation; returns the new revision
--   rev:set(n)                   -- restore / rewind (non-negative integer)
--   rev:serialize()              -- { revision = n } for onSave

local M = { STUB = true }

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
