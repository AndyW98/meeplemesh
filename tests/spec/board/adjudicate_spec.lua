-- Host adjudication of disputed moves (issue #9): the queue that lets the
-- host Accept or Revert a move the game adapter rejected.
-- Pure Lua: a real state, a fake adapter, a revert log.
local state_mod = require("sdk.state.state")
local adjudicate = require("sdk.board.adjudicate")

local GUID = "guid0001"
local ENTITY = "piece-1"
local SEAT = "Red"

-- The contract fake: apply writes the destination through the tx; a "boom"
-- destination raises, which aborts and rolls the transaction back.
local function fake_adapter()
    return {
        apply = function(tx, action)
            if action.to == "boom" then error("boom", 0) end
            tx:update(action.entity, { at = action.to })
        end,
    }
end

-- A real state with one entity at "home", plus the queue under test. Every
-- on_revert call is recorded in reverts.
local function new_env(overrides)
    overrides = overrides or {}
    local state = assert(state_mod.new())
    local reverts = {}
    local q = assert(adjudicate.new({
        state = state,
        adapter = overrides.adapter or fake_adapter(),
        on_revert = overrides.on_revert or function(guid, entity, reason)
            reverts[#reverts + 1] = { guid = guid, entity = entity, reason = reason }
        end,
        max_pending = overrides.max_pending,
    }))
    assert(state:transact(function(tx)
        tx:create(ENTITY, "piece", { at = "home" })
    end))
    return { q = q, state = state, reverts = reverts }
end

-- A valid disputed move: the host is asked about ENTITY's move to "field".
local function item(fields)
    local it = {
        guid = GUID,
        entity = ENTITY,
        seat = SEAT,
        kind = "move",
        reason = "illegal destination",
        action = { type = "move", entity = ENTITY, to = "field" },
    }
    for key, value in pairs(fields or {}) do it[key] = value end
    return it
end

describe("sdk/board/adjudicate", function()
    it("requires state, adapter and on_revert, and bounds max_pending", function()
        local function complete_options()
            return {
                state = assert(state_mod.new()),
                adapter = fake_adapter(),
                on_revert = function() end,
            }
        end

        assert.is_table(adjudicate.new(complete_options()))
        assert.is_nil(adjudicate.new(nil))

        local function rejects(options, reason)
            local ok, err = adjudicate.new(options)
            assert.is_nil(ok)
            assert.equal(reason, err)
        end

        local options
        options = complete_options(); options.state = nil
        rejects(options, "state required")
        options = complete_options(); options.state = "nope"
        rejects(options, "state required")
        options = complete_options(); options.state = { transact = "x" }
        rejects(options, "state required")
        options = complete_options(); options.state = { transact = function() end }
        rejects(options, "state required") -- transact alone is not enough: revision is required
        options = complete_options(); options.adapter = nil
        rejects(options, "adapter must have apply")
        options = complete_options(); options.adapter = "nope"
        rejects(options, "adapter must have apply")
        options = complete_options(); options.adapter = { apply = "x" }
        rejects(options, "adapter must have apply")
        options = complete_options(); options.on_revert = nil
        rejects(options, "on_revert must be a function")
        options = complete_options(); options.on_revert = "nope"
        rejects(options, "on_revert must be a function")
        for _, bad in ipairs({ 0, -1, 501, 1.5, "50", true }) do
            options = complete_options(); options.max_pending = bad
            rejects(options, "bad max_pending")
        end
        -- the bounds themselves are fine
        options = complete_options(); options.max_pending = 1
        assert.is_table(adjudicate.new(options))
        options = complete_options(); options.max_pending = 500
        assert.is_table(adjudicate.new(options))
    end)

    it("hands out increasing ids a1, a2, ...", function()
        local env = new_env()
        assert.equal("a1", env.q:submit(item()))
        assert.equal("a2", env.q:submit(item()))
        assert.equal(2, env.q:count())
    end)

    it("rejects bad items", function()
        local env = new_env()
        local q = env.q
        -- a valid item with one key missing (pairs() would skip nil values)
        local function without(key)
            local it = item()
            it[key] = nil
            return it
        end
        local bad = {
            -- guid / entity / seat / kind: non-empty strings, <= 64 chars
            without("guid"), item({ guid = 42 }), item({ guid = "" }),
            item({ guid = string.rep("g", 65) }),
            without("entity"), item({ entity = 7 }), item({ entity = "" }),
            item({ entity = string.rep("e", 65) }),
            without("seat"), item({ seat = true }), item({ seat = "" }),
            item({ seat = string.rep("s", 65) }),
            without("kind"), item({ kind = 42 }), item({ kind = "" }),
            item({ kind = string.rep("k", 65) }),
            -- reason: a string (any length; long ones are truncated)
            without("reason"), item({ reason = 42 }), item({ reason = {} }),
            -- action: a table whose type is "^[%w_%-%.]+$", 1..32 chars
            without("action"), item({ action = "move" }), item({ action = 42 }),
            item({ action = {} }),
            item({ action = { type = nil } }), item({ action = { type = 42 } }),
            item({ action = { type = "" } }),
            item({ action = { type = string.rep("m", 33) } }),
            item({ action = { type = "move it!" } }),
            -- anything plain_copy cannot hold (functions, cycles)
            item({ action = { type = "move", cb = function() end } }),
        }
        local cyclic = { type = "move" }
        cyclic.self = cyclic
        bad[#bad + 1] = item({ action = cyclic })
        for _, bad_item in ipairs(bad) do
            local ok, why = q:submit(bad_item)
            assert.is_nil(ok)
            assert.equal("bad item", why)
        end
        assert.is_nil((q:submit(nil)))
        assert.is_nil((q:submit("nope")))
        assert.is_nil((q:submit({})))
        assert.equal(0, q:count())
        assert.equal(0, q:stats().submitted)
    end)

    it("keeps reason strings to 200 chars", function()
        local env = new_env()
        assert.equal("a1", env.q:submit(item({ reason = string.rep("r", 300) })))
        local pending = env.q:pending()
        assert.equal(200, #pending[1].reason)
    end)

    it("refuses when the queue is full", function()
        local env = new_env({ max_pending = 2 })
        assert.equal("a1", env.q:submit(item()))
        assert.equal("a2", env.q:submit(item()))
        local ok, why = env.q:submit(item())
        assert.is_nil(ok)
        assert.equal("queue full", why)
        assert.equal(2, env.q:count())
    end)

    it("reports pending items oldest first, as summaries without the action", function()
        local env = new_env()
        assert.equal("a1", env.q:submit(item()))
        assert.equal("a2", env.q:submit(item({
            reason = "second",
            action = { type = "push", entity = ENTITY, to = "x" },
        })))
        local pending = env.q:pending()
        assert.equal(2, #pending)
        assert.same({ id = "a1", guid = GUID, entity = ENTITY, seat = SEAT,
            kind = "move", reason = "illegal destination", action_type = "move" },
            pending[1])
        assert.same({ id = "a2", guid = GUID, entity = ENTITY, seat = SEAT,
            kind = "move", reason = "second", action_type = "push" },
            pending[2])
        -- a summary: the action table itself never escapes
        assert.is_nil(pending[1].action)
        -- a fresh array every call: mutating never changes the queue
        pending[1].reason = "mutated"
        assert.equal("illegal destination", env.q:pending()[1].reason)
    end)

    it("accept applies the action through one transaction and removes the item", function()
        local env = new_env()
        assert.equal("a1", env.q:submit(item()))
        local rev_before = env.state:revision()
        local log_before = env.state:log():count()
        assert.equal(true, env.q:accept("a1"))
        assert.same({ at = "field" }, env.state:get(ENTITY))
        assert.equal(rev_before + 1, env.state:revision())
        assert.equal(0, env.q:count())
        -- the transaction carried host metadata
        local entries = env.state:log():entries()
        assert.equal(log_before + 1, #entries)
        local entry = entries[#entries]
        assert.equal("host", entry.actor)
        assert.equal("move", entry.action)
        assert.equal("adjudicated", entry.type)
        local stats = env.q:stats()
        assert.same({ submitted = 1, accepted = 1, reverted = 0, pending = 0 }, stats)
    end)

    it("accepts after a save/load: idempotency keys do not collide across sessions", function()
        local env = new_env()
        local st = env.state
        -- session 1: the first queue accepts its first item ("a1")
        assert.equal("a1", env.q:submit(item()))
        assert.equal(true, env.q:accept("a1"))
        assert.same({ at = "field" }, st:get(ENTITY))

        -- save, then load into a fresh state and a FRESH queue: its ids
        -- restart at "a1" while the state still remembers the session-1 key
        local st2 = assert(state_mod.restore(st:serialize()))
        local q2 = assert(adjudicate.new({
            state = st2,
            adapter = fake_adapter(),
            on_revert = function() end,
        }))
        assert.equal("a1", q2:submit(item({
            action = { type = "move", entity = ENTITY, to = "elsewhere" },
        })))
        -- would be rejected as "duplicate" with a bare "adjudicate:a1" key
        assert.equal(true, q2:accept("a1"))
        assert.same({ at = "elsewhere" }, st2:get(ENTITY))
    end)

    it("accept applies a COPY of the submitted action", function()
        local env = new_env()
        local action = { type = "move", entity = ENTITY, to = "field" }
        assert.equal("a1", env.q:submit(item({ action = action })))
        action.to = "boom" -- would abort apply() if the live table leaked through
        assert.equal(true, env.q:accept("a1"))
        assert.same({ at = "field" }, env.state:get(ENTITY))
    end)

    it("accept keeps the item pending when apply() raises", function()
        local env = new_env()
        assert.equal("a1", env.q:submit(item({
            action = { type = "move", entity = ENTITY, to = "boom" },
        })))
        local rev_before = env.state:revision()
        local ok, why = env.q:accept("a1")
        assert.is_nil(ok)
        assert.equal("boom", why)
        assert.same({ at = "home" }, env.state:get(ENTITY)) -- rolled back
        assert.equal(rev_before, env.state:revision())
        assert.equal(1, env.q:count()) -- still pending: the host may Revert
        assert.equal("a1", env.q:pending()[1].id)
        assert.equal(0, env.q:stats().accepted)
        -- reverting the failed dispute now works
        assert.equal(true, env.q:revert("a1"))
        assert.equal(0, env.q:count())
    end)

    it("accept with an unknown id fails without touching the queue", function()
        local env = new_env()
        assert.equal("a1", env.q:submit(item()))
        local ok, why = env.q:accept("a9")
        assert.is_nil(ok)
        assert.equal("unknown id", why)
        assert.equal(1, env.q:count())
    end)

    it("revert asks on_revert to move the object back and removes the item", function()
        local env = new_env()
        assert.equal("a1", env.q:submit(item()))
        assert.equal(true, env.q:revert("a1"))
        assert.equal(1, #env.reverts)
        assert.equal(GUID, env.reverts[1].guid)
        assert.equal(ENTITY, env.reverts[1].entity)
        assert.equal("host reverted", env.reverts[1].reason)
        assert.equal(0, env.q:count())
        local ok, why = env.q:revert("a9")
        assert.is_nil(ok)
        assert.equal("unknown id", why)
    end)

    it("revert survives a raising on_revert", function()
        local env = new_env({ on_revert = function() error("callback down", 0) end })
        assert.equal("a1", env.q:submit(item()))
        assert.equal(true, env.q:revert("a1"))
        assert.equal(0, env.q:count())
        assert.equal(1, env.q:stats().reverted) -- a failing callback still counts
    end)

    it("revert_all reverts everything oldest first", function()
        local env = new_env()
        assert.equal("a1", env.q:submit(item({ guid = "guid0001", entity = "piece-1" })))
        assert.equal("a2", env.q:submit(item({ guid = "guid0002", entity = "piece-2" })))
        assert.equal("a3", env.q:submit(item({ guid = "guid0003", entity = "piece-3" })))
        local n = env.q:revert_all("board reload")
        assert.equal(3, n)
        assert.equal(0, env.q:count())
        assert.equal(3, #env.reverts)
        assert.equal("guid0001", env.reverts[1].guid)
        assert.equal("guid0002", env.reverts[2].guid)
        assert.equal("guid0003", env.reverts[3].guid)
        for _, revert in ipairs(env.reverts) do
            assert.equal("board reload", revert.reason)
        end
        assert.equal(3, env.q:stats().reverted)
        -- nothing left: a second sweep reverts zero
        assert.equal(0, env.q:revert_all())
    end)

    it("revert_all defaults the reason to \"cleared\"", function()
        local env = new_env()
        assert.equal("a1", env.q:submit(item()))
        assert.equal(1, env.q:revert_all())
        assert.equal("cleared", env.reverts[1].reason)
    end)

    it("never reuses ids after removal", function()
        local env = new_env()
        assert.equal("a1", env.q:submit(item()))
        assert.equal("a2", env.q:submit(item()))
        assert.equal(true, env.q:revert("a1"))
        assert.equal(true, env.q:accept("a2"))
        assert.equal(0, env.q:count())
        assert.equal("a3", env.q:submit(item()))
        assert.equal("a4", env.q:submit(item()))
        local ids = {}
        for _, pending in ipairs(env.q:pending()) do ids[#ids + 1] = pending.id end
        assert.same({ "a3", "a4" }, ids)
    end)

    it("stats() counts submitted, accepted, reverted and pending, freshly", function()
        local env = new_env()
        assert.equal("a1", env.q:submit(item()))
        assert.equal("a2", env.q:submit(item()))
        assert.equal("a3", env.q:submit(item()))
        assert.equal(true, env.q:accept("a1"))
        assert.equal(true, env.q:revert("a2"))
        local stats = env.q:stats()
        assert.same({ submitted = 3, accepted = 1, reverted = 1, pending = 1 }, stats)
        stats.accepted = 99 -- a fresh table every call: mutating never counts
        local again = env.q:stats()
        assert.is_not_equal(stats, again)
        assert.equal(1, again.accepted)
        assert.equal(1, again.pending)
    end)
end)