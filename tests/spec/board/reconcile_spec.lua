-- Reconciling human object events as proposals (issue #7).
-- Pure Lua: real registry/guard/state objects, a fake adapter, a revert log.
local registry_mod = require("sdk.board.registry")
local suppress_mod = require("sdk.board.suppress")
local state_mod = require("sdk.state.state")
local reconcile = require("sdk.board.reconcile")
local adjudicate_mod = require("sdk.board.adjudicate")

local GUID = "guid0001"
local ENTITY = "piece-1"
local PLAYER = "Red"
local SECRET = "hunter2-secret"

-- The contract fake: interpret -> { type = "move", entity, to }, validate
-- refuses only "illegal", apply writes the destination through the tx.
local function fake_adapter(overrides)
    local adapter = {
        interpret = function(proposal)
            return { type = "move", entity = proposal.entity, to = proposal.data.to }
        end,
        validate = function(seat, action, revision)
            if type(seat) ~= "string" or type(action) ~= "table" or type(revision) ~= "number" then
                return nil, "bad validate call"
            end
            if action.to == "illegal" then return nil, "illegal destination" end
            return true
        end,
        apply = function(tx, action)
            tx:update(action.entity, { at = action.to })
        end,
    }
    for key, value in pairs(overrides or {}) do adapter[key] = value end
    return adapter
end

-- Real objects throughout: a registry, a guard on a fake clock and a state.
-- The entity exists before any event (created via tx:create, its guid bound
-- in the registry); every on_revert call is recorded in reverts.
local function new_env(overrides)
    overrides = overrides or {}
    local clock_now = 0
    local guard = assert(suppress_mod.new({ clock = function() return clock_now end }))
    local registry = assert(registry_mod.new())
    local state = assert(state_mod.new())
    local reverts = {}
    local on_revert = overrides.on_revert or function(guid, entity, reason)
        reverts[#reverts + 1] = { guid = guid, entity = entity, reason = reason }
    end
    local rc = assert(reconcile.new({
        registry = registry,
        guard = guard,
        state = state,
        adapter = overrides.adapter or fake_adapter(),
        on_revert = on_revert,
    }))
    assert(state:transact(function(tx)
        tx:create(ENTITY, "piece", { at = "home" })
    end))
    assert(registry:bind(GUID, ENTITY))
    return { rc = rc, registry = registry, guard = guard, state = state, reverts = reverts }
end

local function move_event(fields)
    local event = { kind = "move", guid = GUID, player = PLAYER, data = { to = "field" } }
    for key, value in pairs(fields or {}) do event[key] = value end
    return event
end

describe("sdk/board/reconcile", function()
    it("commits an accepted move through exactly one transaction", function()
        local env = new_env()
        local rev_before = env.state:revision()
        local log_before = env.state:log():count()
        local outcome, reason = env.rc:handle(move_event())
        assert.equal("accepted", outcome)
        assert.is_nil(reason)
        assert.same({ at = "field" }, env.state:get(ENTITY))
        assert.equal(rev_before + 1, env.state:revision())
        assert.equal(0, #env.reverts)
        local stats = env.rc:stats()
        assert.equal(1, stats.accepted)
        assert.equal(0, stats.rejected)
        -- the transaction carried the player and the action type as metadata
        local entries = env.state:log():entries()
        assert.equal(log_before + 1, #entries)
        local entry = entries[#entries]
        assert.equal(PLAYER, entry.actor)
        assert.equal("move", entry.action)
    end)

    it("hands interpret() a proposal with a plain copy of the data", function()
        local seen = {}
        local env = new_env({ adapter = fake_adapter({
            interpret = function(proposal)
                seen[#seen + 1] = proposal
                return { type = "move", entity = proposal.entity, to = proposal.data.to }
            end,
        }) })
        local event = move_event({ data = { to = "field", extra = { deep = 1 } } })
        assert.equal("accepted", env.rc:handle(event))
        assert.equal(1, #seen)
        local proposal = seen[1]
        assert.equal(PLAYER, proposal.seat)
        assert.equal(ENTITY, proposal.entity)
        assert.equal(GUID, proposal.guid)
        assert.equal("move", proposal.kind)
        assert.same({ to = "field", extra = { deep = 1 } }, proposal.data)
        assert.is_not_equal(event.data, proposal.data) -- a copy, not the event's table
    end)

    it("ignores a suppressed (scripted) guid without reverting", function()
        local env = new_env()
        assert.is_true(env.guard:mark(GUID))
        local rev_before = env.state:revision()
        local outcome = env.rc:handle(move_event())
        assert.equal("scripted", outcome)
        assert.same({ at = "home" }, env.state:get(ENTITY))
        assert.equal(rev_before, env.state:revision())
        assert.equal(0, #env.reverts)
        assert.equal(1, env.rc:stats().scripted)
    end)

    it("ignores a guid that maps to no entity", function()
        local env = new_env()
        local rev_before = env.state:revision()
        local outcome = env.rc:handle(move_event({ guid = "guid9999" }))
        assert.equal("unmapped", outcome)
        assert.same({ at = "home" }, env.state:get(ENTITY))
        assert.equal(rev_before, env.state:revision())
        assert.equal(0, #env.reverts)
        assert.equal(1, env.rc:stats().unmapped)
    end)

    it("ignores events without a usable player colour", function()
        local env = new_env()
        local rev_before = env.state:revision()
        for _, player in ipairs({ "", 42, true, string.rep("p", 33) }) do
            assert.equal("no_player", env.rc:handle(move_event({ player = player })))
        end
        local missing = move_event()
        missing.player = nil
        assert.equal("no_player", env.rc:handle(missing))
        assert.same({ at = "home" }, env.state:get(ENTITY))
        assert.equal(rev_before, env.state:revision())
        assert.equal(0, #env.reverts)
        assert.equal(5, env.rc:stats().no_player)
    end)

    it("rejects malformed events as invalid", function()
        local env = new_env()
        local rev_before = env.state:revision()
        local malformed = {
            { kind = "move", guid = 42 },                 -- guid not a string
            { kind = "move", player = PLAYER },           -- guid missing
            { kind = "bad kind!", guid = GUID },          -- kind with a space
            { kind = "move-drop", guid = GUID },          -- kind with a dash
            { kind = "", guid = GUID },                   -- empty kind
            { kind = string.rep("k", 33), guid = GUID },  -- kind too long
            { guid = GUID },                              -- kind missing
        }
        for _, event in ipairs(malformed) do
            assert.equal("invalid", env.rc:handle(event))
        end
        assert.equal("invalid", env.rc:handle(nil))
        assert.equal("invalid", env.rc:handle("move"))
        assert.equal("invalid", env.rc:handle(42))
        assert.same({ at = "home" }, env.state:get(ENTITY))
        assert.equal(rev_before, env.state:revision())
        assert.equal(0, #env.reverts)
        assert.equal(10, env.rc:stats().invalid)
    end)

    it("reverts and rejects a move validate() refuses", function()
        local env = new_env()
        local rev_before = env.state:revision()
        local outcome, reason = env.rc:handle(move_event({ data = { to = "illegal" } }))
        assert.equal("rejected", outcome)
        assert.equal("illegal destination", reason)
        assert.equal(1, #env.reverts)
        assert.equal(GUID, env.reverts[1].guid)
        assert.equal(ENTITY, env.reverts[1].entity)
        assert.equal("illegal destination", env.reverts[1].reason)
        assert.same({ at = "home" }, env.state:get(ENTITY))
        assert.equal(rev_before, env.state:revision())
        assert.equal(1, env.rc:stats().rejected)
    end)

    it("rejects and reverts when interpret() fails", function()
        -- returns nil + reason
        local env1 = new_env({ adapter = fake_adapter({
            interpret = function() return nil, "not a move" end,
        }) })
        local outcome, reason = env1.rc:handle(move_event())
        assert.equal("rejected", outcome)
        assert.equal("not a move", reason)
        assert.equal(1, #env1.reverts)
        assert.equal("not a move", env1.reverts[1].reason)
        assert.same({ at = "home" }, env1.state:get(ENTITY))

        -- raises: the reason is the fixed "adapter error", not the error text
        local env2 = new_env({ adapter = fake_adapter({
            interpret = function() error("interpret exploded", 0) end,
        }) })
        local o2, r2 = env2.rc:handle(move_event())
        assert.equal("rejected", o2)
        assert.equal("adapter error", r2)
        assert.equal(1, #env2.reverts)
        assert.equal("adapter error", env2.reverts[1].reason)

        -- action with a bad type and no reason: "uninterpretable"
        local env3 = new_env({ adapter = fake_adapter({
            interpret = function() return { type = "move it!" } end,
        }) })
        local o3, r3 = env3.rc:handle(move_event())
        assert.equal("rejected", o3)
        assert.equal("uninterpretable", r3)
        assert.equal(1, #env3.reverts)

        -- a non-table action is treated the same way
        local env4 = new_env({ adapter = fake_adapter({
            interpret = function() return "not an action" end,
        }) })
        assert.equal("rejected", env4.rc:handle(move_event()))
        assert.equal("uninterpretable", env4.reverts[1].reason)

        -- bad type WITH a reason: the returned reason wins
        local env5 = new_env({ adapter = fake_adapter({
            interpret = function() return { type = 42 }, "bad action" end,
        }) })
        local o5, r5 = env5.rc:handle(move_event())
        assert.equal("rejected", o5)
        assert.equal("bad action", r5)
    end)

    it("rejects with the default when validate() returns falsy without a reason", function()
        local env = new_env({ adapter = fake_adapter({
            validate = function() return false end,
        }) })
        local outcome, reason = env.rc:handle(move_event())
        assert.equal("rejected", outcome)
        assert.equal("invalid action", reason)
        assert.equal(1, #env.reverts)
        assert.equal("invalid action", env.reverts[1].reason)
    end)

    it("rolls the transaction back and reverts when apply() raises", function()
        local env = new_env({ adapter = fake_adapter({
            apply = function(tx, action)
                tx:update(action.entity, { at = action.to })
                error("boom", 0)
            end,
        }) })
        local rev_before = env.state:revision()
        local outcome, reason = env.rc:handle(move_event())
        assert.equal("rejected", outcome)
        assert.equal("boom", reason)
        assert.same({ at = "home" }, env.state:get(ENTITY)) -- the update was rolled back
        assert.equal(rev_before, env.state:revision())
        assert.equal(1, #env.reverts)
        assert.equal("boom", env.reverts[1].reason)
        assert.equal(1, env.rc:stats().rejected)
    end)

    it("accepts two moves with distinct idempotency keys", function()
        local env = new_env()
        assert.equal("accepted", env.rc:handle(move_event()))
        assert.equal("accepted", env.rc:handle(move_event({ data = { to = "elsewhere" } })))
        assert.same({ at = "elsewhere" }, env.state:get(ENTITY))
        assert.equal(2, env.rc:stats().accepted)
        assert.equal(0, #env.reverts)
        -- A repeated idempotency key would have made the second call
        -- "duplicate" (and a revert) - both committing proves the
        -- per-reconciler counter kept the keys unique.
    end)

    it("keeps working when on_revert raises", function()
        local env = new_env({ on_revert = function() error("callback down", 0) end })
        local rev_before = env.state:revision()
        local outcome, reason = env.rc:handle(move_event({ data = { to = "illegal" } }))
        assert.equal("rejected", outcome)
        assert.equal("illegal destination", reason)
        assert.same({ at = "home" }, env.state:get(ENTITY))
        assert.equal(rev_before, env.state:revision())
    end)

    it("requires registry, guard, state, adapter and on_revert", function()
        local function complete_options()
            local clock_now = 0
            return {
                registry = assert(registry_mod.new()),
                guard = assert(suppress_mod.new({ clock = function() return clock_now end })),
                state = assert(state_mod.new()),
                adapter = fake_adapter(),
                on_revert = function() end,
            }
        end

        assert.is_table(reconcile.new(complete_options()))
        assert.is_nil((reconcile.new(nil)))

        local function rejects(options, reason)
            local ok, err = reconcile.new(options)
            assert.is_nil(ok)
            assert.equal(reason, err)
        end

        local options
        options = complete_options(); options.registry = nil
        rejects(options, "registry required")
        options = complete_options(); options.registry = "nope"
        rejects(options, "registry required")
        options = complete_options(); options.registry = { entity_for = "x" }
        rejects(options, "registry required")
        options = complete_options(); options.guard = nil
        rejects(options, "guard required")
        options = complete_options(); options.guard = {}
        rejects(options, "guard required")
        options = complete_options(); options.guard = { is_suppressed = 7 }
        rejects(options, "guard required")
        options = complete_options(); options.state = nil
        rejects(options, "state required")
        options = complete_options(); options.state = { transact = function() end }
        rejects(options, "state required")
        options = complete_options(); options.state = { revision = function() end }
        rejects(options, "state required")
        -- Issue #64: the adapter and each of its functions are optional, so a
        -- missing adapter or a partial one is accepted; only wrong types fail.
        options = complete_options(); options.adapter = nil
        assert.is_table((reconcile.new(options)))
        options = complete_options(); options.adapter = { interpret = function() end }
        assert.is_table((reconcile.new(options)))
        options = complete_options(); options.adapter = "nope"
        rejects(options, "adapter must be a table or nil")
        options = complete_options()
        options.adapter = {
            interpret = function() end, validate = function() end, apply = "x",
        }
        rejects(options, "adapter apply must be a function or absent")
        options = complete_options(); options.adapter = { validate = 1 }
        rejects(options, "adapter validate must be a function or absent")
        options = complete_options(); options.on_revert = nil
        rejects(options, "on_revert must be a function")
        options = complete_options(); options.on_revert = "nope"
        rejects(options, "on_revert must be a function")
    end)

    it("keeps event data out of every reason string", function()
        local env = new_env()
        -- validate() refuses: the adapter's reason must not smuggle data in
        local outcome, reason = env.rc:handle(move_event({ data = { to = "illegal", note = SECRET } }))
        assert.equal("rejected", outcome)
        assert.equal("illegal destination", reason)
        assert.is_nil((reason):find(SECRET, 1, true))

        -- a cyclic payload cannot be copied: fixed reason, no data inside
        local cyclic = { to = "field", secret = SECRET }
        cyclic.self = cyclic
        local o2, r2 = env.rc:handle(move_event({ data = cyclic }))
        assert.equal("rejected", o2)
        assert.equal("bad data", r2)
        assert.is_nil((r2):find(SECRET, 1, true))

        -- neither reason handed to on_revert carries the data
        assert.equal(2, #env.reverts)
        for _, revert in ipairs(env.reverts) do
            assert.is_nil((revert.reason):find(SECRET, 1, true))
        end
    end)

    it("stats() returns a fresh table counting every outcome", function()
        local env = new_env()
        assert.equal("accepted", env.rc:handle(move_event()))
        env.guard:mark(GUID)
        assert.equal("scripted", env.rc:handle(move_event()))
        env.guard:clear(GUID)
        assert.equal("unmapped", env.rc:handle(move_event({ guid = "guid9999" })))
        assert.equal("no_player", env.rc:handle(move_event({ player = "" })))
        assert.equal("invalid", env.rc:handle(nil))
        assert.equal("rejected", env.rc:handle(move_event({ data = { to = "illegal" } })))

        local stats = env.rc:stats()
        assert.same({ accepted = 1, rejected = 1, adjudicate = 0, scripted = 1,
            unmapped = 1, no_player = 1, invalid = 1 }, stats)
        stats.accepted = 99 -- a fresh table every call: mutating never counts
        local again = env.rc:stats()
        assert.is_not_equal(stats, again)
        assert.equal(1, again.accepted)
    end)

    -- Host adjudication (issue #9): with an adjudicator wired in, a move
    -- validate() refuses is queued for the host instead of being reverted.
    -- Same real objects as new_env, plus a real sdk/board/adjudicate queue
    -- sharing the state and the revert log.
    local function new_adjudicating_env(overrides)
        overrides = overrides or {}
        local clock_now = 0
        local guard = assert(suppress_mod.new({ clock = function() return clock_now end }))
        local registry = assert(registry_mod.new())
        local state = assert(state_mod.new())
        local reverts = {}
        local adapter = overrides.adapter or fake_adapter()
        local q = assert(adjudicate_mod.new({
            state = state,
            adapter = adapter,
            on_revert = function(guid, entity, reason)
                reverts[#reverts + 1] = { guid = guid, entity = entity, reason = reason }
            end,
            max_pending = overrides.max_pending,
        }))
        local rc = assert(reconcile.new({
            registry = registry,
            guard = guard,
            state = state,
            adapter = adapter,
            on_revert = function(guid, entity, reason)
                reverts[#reverts + 1] = { guid = guid, entity = entity, reason = reason }
            end,
            adjudicator = q,
        }))
        assert(state:transact(function(tx)
            tx:create(ENTITY, "piece", { at = "home" })
        end))
        assert(registry:bind(GUID, ENTITY))
        return { rc = rc, state = state, q = q, reverts = reverts }
    end

    it("routes a validation-rejected move to the adjudicator", function()
        local env = new_adjudicating_env()
        local rev_before = env.state:revision()
        local outcome, id = env.rc:handle(move_event({ data = { to = "illegal" } }))
        assert.equal("adjudicate", outcome)
        assert.equal("a1", id)
        assert.equal(0, #env.reverts) -- no automatic revert
        assert.equal(1, env.q:count())
        local pending = env.q:pending()
        assert.equal(1, #pending)
        assert.equal("a1", pending[1].id)
        assert.equal(GUID, pending[1].guid)
        assert.equal(ENTITY, pending[1].entity)
        assert.equal(PLAYER, pending[1].seat)
        assert.equal("move", pending[1].kind)
        assert.equal("illegal destination", pending[1].reason)
        assert.equal("move", pending[1].action_type)
        assert.same({ at = "home" }, env.state:get(ENTITY)) -- nothing committed
        assert.equal(rev_before, env.state:revision())
        local stats = env.rc:stats()
        assert.equal(1, stats.adjudicate)
        assert.equal(0, stats.rejected)
    end)

    it("reverts and rejects when the adjudication queue is full", function()
        local env = new_adjudicating_env({ max_pending = 1 })
        -- the one slot is taken by an earlier dispute
        assert.equal("a1", env.q:submit({
            guid = "guid9999", entity = "piece-9", seat = PLAYER, kind = "move",
            reason = "earlier dispute",
            action = { type = "move", entity = "piece-9", to = "elsewhere" },
        }))
        local rev_before = env.state:revision()
        local outcome, reason = env.rc:handle(move_event({ data = { to = "illegal" } }))
        assert.equal("rejected", outcome)
        assert.equal("illegal destination", reason)
        assert.equal(1, #env.reverts) -- the normal rejection ran
        assert.equal(GUID, env.reverts[1].guid)
        assert.equal("illegal destination", env.reverts[1].reason)
        assert.same({ at = "home" }, env.state:get(ENTITY))
        assert.equal(rev_before, env.state:revision())
        assert.equal(1, env.rc:stats().rejected)
        assert.equal(0, env.rc:stats().adjudicate)
        assert.equal(1, env.q:count()) -- only the earlier item is queued
        assert.equal("a1", env.q:pending()[1].id)
    end)

    it("still rejects when validate() raises: never adjudicated", function()
        local env = new_adjudicating_env({ adapter = fake_adapter({
            validate = function() error("validate exploded", 0) end,
        }) })
        local rev_before = env.state:revision()
        local outcome, reason = env.rc:handle(move_event())
        assert.equal("rejected", outcome)
        assert.equal("adapter error", reason)
        assert.equal(1, #env.reverts)
        assert.equal("adapter error", env.reverts[1].reason)
        assert.equal(0, env.q:count()) -- the queue was never touched
        assert.equal(0, env.rc:stats().adjudicate)
        assert.same({ at = "home" }, env.state:get(ENTITY))
        assert.equal(rev_before, env.state:revision())
    end)

    it("requires an adjudicator, when given, to have submit", function()
        local clock_now = 0
        local function complete_options()
            return {
                registry = assert(registry_mod.new()),
                guard = assert(suppress_mod.new({ clock = function() return clock_now end })),
                state = assert(state_mod.new()),
                adapter = fake_adapter(),
                on_revert = function() end,
            }
        end

        -- absent: current behaviour, unchanged
        assert.is_table(reconcile.new(complete_options()))

        local function rejects(options, reason)
            local ok, err = reconcile.new(options)
            assert.is_nil(ok)
            assert.equal(reason, err)
        end

        local options
        options = complete_options(); options.adjudicator = "nope"
        rejects(options, "adjudicator must have submit")
        options = complete_options(); options.adjudicator = {}
        rejects(options, "adjudicator must have submit")
        options = complete_options(); options.adjudicator = { submit = "x" }
        rejects(options, "adjudicator must have submit")

        -- a real queue is accepted
        options = complete_options()
        options.adjudicator = assert(adjudicate_mod.new({
            state = assert(state_mod.new()),
            adapter = fake_adapter(),
            on_revert = function() end,
        }))
        assert.is_table(reconcile.new(options))
    end)

    describe("generic mode (no interpret/validate, issue #64)", function()
        local function event(data)
            return { kind = "onObjectDrop", guid = GUID, player = PLAYER, data = data }
        end

        it("records a human move as an accepted fact through one transaction", function()
            local env = new_env({ adapter = {} })
            local rev = env.state:revision()
            local count = env.state:log():count()
            assert.equal("accepted", env.rc:handle(event({ to = "illegal", secret = SECRET })))
            assert.equal(rev + 1, env.state:revision())
            assert.same({}, env.reverts)
            assert.equal(count + 1, env.state:log():count())
            local last = env.state:log():last(1)[1]
            assert.equal("human_move", last.type)
            assert.equal("onObjectDrop", last.action)
            assert.equal(PLAYER, last.actor)
            assert.equal(ENTITY, last.entity)
            -- Event data never reaches the event log.
            for _, e in ipairs(env.state:log():entries()) do
                for _, v in pairs(e) do
                    assert.is_nil(string.find(tostring(v), SECRET, 1, true))
                end
            end
            assert.same({ at = "home" }, env.state:get(ENTITY)) -- no apply: state untouched
            assert.equal(1, env.rc:stats().accepted)
        end)

        it("still ignores scripted, unmapped and playerless events", function()
            local env = new_env({ adapter = {} })
            env.guard:mark(GUID, 5)
            assert.equal("scripted", env.rc:handle(event()))
            assert.equal("unmapped", env.rc:handle({ kind = "onObjectDrop", guid = "other1", player = PLAYER }))
            env.guard:clear(GUID)
            assert.equal("no_player", env.rc:handle({ kind = "onObjectDrop", guid = GUID }))
            assert.equal(0, env.rc:stats().accepted)
        end)

        it("uses apply when the adapter has only apply, with the default action", function()
            local seen
            local env = new_env({ adapter = { apply = function(tx, action)
                seen = action
                tx:update(action.entity, { at = action.data.to })
            end } })
            assert.equal("accepted", env.rc:handle(event({ to = "anywhere" })))
            assert.same({ type = "onObjectDrop", entity = ENTITY, guid = GUID, data = { to = "anywhere" } }, seen)
            assert.same({ at = "anywhere" }, env.state:get(ENTITY))
        end)

        it("never reverts in generic mode", function()
            local env = new_env({ adapter = {} })
            for _ = 1, 3 do assert.equal("accepted", env.rc:handle(event())) end
            assert.same({}, env.reverts)
            assert.equal(3, env.rc:stats().accepted)
        end)
    end)
end)
