-- Canonical state: entities, transactions, RNG, snapshots (issue #6).
-- Pure Lua; no TTS stubs needed (the module touches no TTS API).
local state_mod = require("sdk.state.state")
local eventlog = require("sdk.state.eventlog")

local FAKE_KEY = "sk-" .. "proj-" .. "Ab1Cd2Ef" .. "3456789012"

local function dump(value)
    if type(value) ~= "table" then return tostring(value) end
    local parts = {}
    for k, v in pairs(value) do parts[#parts + 1] = tostring(k) .. "=" .. dump(v) end
    return "{" .. table.concat(parts, ",") .. "}"
end

local function new_state(options)
    local st = assert(state_mod.new(options))
    return st
end

describe("sdk/state/state entities", function()
    it("creates, reads, updates and deletes through transactions", function()
        local st = new_state()
        local ok = assert(st:transact(function(tx)
            tx:create("p1", "piece", { hp = 3, pos = { 1, 2 } })
            tx:create("c1", "card", { face_down = true })
        end))
        assert.is_true(ok)
        assert.equal(2, st:count())
        assert.same({ hp = 3, pos = { 1, 2 } }, st:get("p1"))
        assert.equal("piece", st:kind("p1"))
        assert.is_true(st:has("c1"))
        assert.is_nil(st:get("nope"))

        assert(st:transact(function(tx)
            tx:update("p1", { hp = 1 })
            tx:delete("c1")
        end))
        assert.same({ hp = 1, pos = { 1, 2 } }, st:get("p1"))
        assert.is_false(st:has("c1"))
        assert.equal(1, st:count())
        assert.same({ "p1" }, st:ids())
    end)

    it("hands out copies: mutating a read never changes the state", function()
        local st = new_state()
        st:transact(function(tx) tx:create("e", "x", { list = { 1, 2 }, nested = { a = 1 } }) end)
        local view = st:get("e")
        view.list[1] = 99
        view.nested.a = 99
        view.injected = true
        assert.same({ list = { 1, 2 }, nested = { a = 1 } }, st:get("e"))
        local entity = st:entity("e")
        entity.fields.nested.a = 7
        assert.equal(1, st:get("e").nested.a)
    end)

    it("rejects bad ids, kinds and non-plain field data without mutating", function()
        local st = new_state()
        st:transact(function(tx) tx:create("base", "x", { hp = 1 }) end)
        local rev_before, count_before = st:revision(), st:count()

        local function try(fn)
            local ok, err = st:transact(fn)
            assert.is_false(ok)
            assert.is_string(err)
            assert.equal(rev_before, st:revision())
            assert.equal(count_before, st:count())
            assert.same({ hp = 1 }, st:get("base"))
            return err
        end
        try(function(tx) tx:create("", "x") end)
        try(function(tx) tx:create("bad id!", "x") end)
        try(function(tx) tx:create("base", "x") end) -- duplicate id
        try(function(tx) tx:create("k", string.rep("k", 33)) end)
        try(function(tx) tx:update("base", { hp = function() end }) end)
        try(function(tx) tx:update("base", { hp = 0 / 0 }) end)
        local cyclic = {}
        cyclic.self = cyclic
        try(function(tx) tx:create("cyc", "x", { loop = cyclic }) end)
        try(function(tx) tx:update("base", "not a table") end)
        try(function(tx) tx:update("ghost", { v = 1 }) end) -- unknown entity
    end)

    it("enforces the entity limit", function()
        local st = new_state({ max_entities = 2 })
        st:transact(function(tx)
            tx:create("a", "x")
            tx:create("b", "x")
        end)
        local ok, err = st:transact(function(tx) tx:create("c", "x") end)
        assert.is_false(ok)
        assert.True(tostring(err):find("limit") ~= nil)
        assert.equal(2, st:count())
    end)
end)

describe("sdk/state/state transactions", function()
    it("commits as ONE authoritative mutation: one bump, one event", function()
        local st = new_state()
        assert.equal(0, st:revision())
        local ok, result = st:transact(function(tx)
            tx:create("a", "x", { v = 1 })
            tx:create("b", "x", { v = 2 })
            return "done"
        end, { actor = "Red", action = "setup", event_type = "phase" })
        assert.is_true(ok)
        assert.equal("done", result)
        assert.equal(1, st:revision())

        local entries = st:log():entries()
        assert.equal(1, #entries)
        local entry = entries[1]
        assert.equal("phase", entry.type)
        assert.equal("Red", entry.actor)
        assert.equal("setup", entry.action)
        assert.equal(1, entry.revision)
        assert.equal(2, entry.changes)
    end)

    it("rolls everything back when the body raises (all-or-nothing)", function()
        local st = new_state()
        st:transact(function(tx)
            tx:create("keep", "x", { v = "original" })
            tx:create("doomed", "x", { v = 1 })
        end)
        local rev_before = st:revision()
        local log_before = st:log():count()

        local ok, err = st:transact(function(tx)
            tx:update("keep", { v = "changed" })
            tx:create("mid", "x", {})
            tx:delete("doomed")
            tx:create("late", "x", {})
            error("boom")
        end)
        assert.is_false(ok)
        assert.True(tostring(err):find("boom", 1, true) ~= nil)
        assert.equal(rev_before, st:revision())          -- no bump
        assert.equal(log_before, st:log():count())       -- no event
        assert.equal(2, st:count())                      -- doomed + keep
        assert.is_true(st:has("doomed"))
        assert.is_false(st:has("mid"))
        assert.is_false(st:has("late"))
        assert.equal("original", st:get("keep").v)       -- update undone
    end)

    it("rejects a stale expected revision WITHOUT running the body", function()
        local st = new_state()
        st:transact(function(tx) tx:create("a", "x") end)
        local ran = false
        local ok, why = st:transact(function(tx)
            ran = true
            tx:create("b", "x")
        end, { expected_revision = 99 })
        assert.is_false(ok)
        assert.equal("stale", why)
        assert.is_false(ran)
        assert.equal(1, st:revision())
        assert.is_false(st:has("b"))

        -- the current revision commits
        assert(st:transact(function(tx) tx:create("b", "x") end, { expected_revision = 1 }))
        assert.equal(2, st:revision())
    end)

    it("rejects duplicate idempotency keys WITHOUT mutating, but not after a failure", function()
        local st = new_state()
        local first = st:transact(function(tx) tx:create("a", "x", { v = 1 }) end,
            { idempotency_key = "Red:d1:r0" })
        assert.is_true(first)
        local ran = false
        local ok, why = st:transact(function(tx)
            ran = true
            tx:update("a", { v = 2 })
        end, { idempotency_key = "Red:d1:r0" })
        assert.is_false(ok)
        assert.equal("duplicate", why)
        assert.is_false(ran)
        assert.equal(1, st:get("a").v)
        assert.equal(1, st:revision())

        -- a FAILED transaction does not consume its key (retry is allowed)
        local ok2, err = st:transact(function(tx)
            tx:create("temp", "x")
            error("retry me")
        end, { idempotency_key = "Red:d2:r1" })
        assert.is_false(ok2)
        assert.True(tostring(err):find("retry me", 1, true) ~= nil)
        assert(st:transact(function(tx) tx:create("temp", "x") end, { idempotency_key = "Red:d2:r1" }))
        assert.is_true(st:has("temp"))
    end)

    it("forbids nested transactions", function()
        local st = new_state()
        local inner_ok, inner_why
        local ok = st:transact(function(tx)
            tx:create("a", "x")
            inner_ok, inner_why = st:transact(function(tx2) tx2:create("b", "x") end)
        end)
        assert.is_true(ok)
        assert.is_false(inner_ok)
        assert.equal("nested transaction", inner_why)
        assert.is_false(st:has("b"))
    end)

    it("rejects malformed options and non-function bodies", function()
        local st = new_state()
        assert.has_error(function() st:transact(function() end, { bogus = 1 }) end)
        assert.has_error(function() st:transact(function() end, { actor = 5 }) end)
        assert.has_error(function() st:transact(function() end, { expected_revision = -1 }) end)
        assert.has_error(function() st:transact(function() end, { idempotency_key = string.rep("k", 200) }) end)
        assert.is_false((st:transact("not a function")))
    end)

    it("exposes the revision counter for the agent queue contract", function()
        local st = new_state()
        local counter = st:counter()
        assert.equal(0, counter:get())
        assert.equal(1, counter:bump())
        assert.equal(1, st:revision())
    end)
end)

describe("sdk/state/state rng", function()
    it("is seeded and deterministic across states", function()
        local a, b = new_state({ seed = 777 }), new_state({ seed = 777 })
        for _ = 1, 50 do assert.equal(a:rng():int(1, 100), b:rng():int(1, 100)) end
        local c = new_state({ seed = 778 })
        assert.is_not_equal(a:rng():int(1, 2 ^ 30), c:rng():int(1, 2 ^ 30))
    end)

    it("passes the seed through state.new validation", function()
        assert.is_nil((state_mod.new({ seed = -3 })))
        assert.is_nil((state_mod.new({ seed = "x" })))
    end)
end)

describe("sdk/state/state snapshots", function()
    it("round-trips entities, revision, RNG position, log tail and idempotency keys", function()
        local st = new_state({ seed = 4242, max_entries = 5 })
        st:transact(function(tx)
            tx:create("p1", "piece", { hp = 3, tags = { "a", "b" } })
            tx:create("p2", "piece", { hp = 1 })
        end, { actor = "Red", action = "setup", idempotency_key = "k-setup" })
        for i = 3, 9 do
            st:transact(function(tx) tx:update("p1", { hp = i }) end, { action = "tick" })
        end
        for _ = 1, 5 do st:rng():int(1, 100) end -- advance the generator past the transactions

        local snapshot = st:serialize()
        assert.equal(1, snapshot.version)
        assert.equal(st:revision(), snapshot.revision)
        assert.equal(2, #snapshot.entities)
        assert.equal("p1", snapshot.entities[1].id) -- sorted by id
        assert.same({ hp = 9, tags = { "a", "b" } }, snapshot.entities[1].fields)

        local restored = assert(state_mod.restore(snapshot))
        assert.equal(st:revision(), restored:revision())
        assert.equal(2, restored:count())
        assert.same(st:get("p1"), restored:get("p1"))
        assert.same(st:get("p2"), restored:get("p2"))
        -- the RNG continues the exact same sequence
        local continued = {}
        for _ = 1, 20 do continued[#continued + 1] = restored:rng():int(1, 100) end
        local original = new_state({ seed = 4242 })
        for _ = 1, 5 do original:rng():int(1, 100) end
        for _, expected in ipairs(continued) do assert.equal(expected, original:rng():int(1, 100)) end
        -- the log tail survived, bounded
        assert.True(restored:log():count() <= 5)
        assert.is_true(restored:log():count() > 0)
        -- the idempotency key still rejects its replay
        local ok, why = restored:transact(function(tx) tx:create("x", "x") end,
            { idempotency_key = "k-setup" })
        assert.is_false(ok)
        assert.equal("duplicate", why)
    end)

    it("restore passes runtime options to the state and its log", function()
        local secret = "hunter2-host-secret"
        local st = new_state({ secrets = { secret } })
        st:transact(function(tx) tx:create("p1", "piece", { hp = 3 }) end,
            { event_fields = { note = "pre-load " .. secret } })
        local snapshot = st:serialize()
        assert.is_nil(dump(snapshot):find(secret, 1, true))

        local restored = assert(state_mod.restore(snapshot, {
            secrets = { secret },
            max_entities = 1,
        }))
        assert(restored:transact(function() end,
            { event_fields = { note = "x " .. secret .. " y" } }))
        local entries = restored:log():entries()
        local newest = entries[#entries]
        assert.is_nil(newest.note:find(secret, 1, true))

        local ok, err = restored:transact(function(tx) tx:create("p2", "piece") end)
        assert.is_false(ok)
        assert.True(tostring(err):find("limit") ~= nil)
        assert.equal(1, restored:count())
    end)

    it("rejects malformed snapshots without applying anything", function()
        local good = new_state()
        good:transact(function(tx) tx:create("a", "x", { v = 1 }) end)
        local snapshot = good:serialize()

        local function mutate(fn)
            local copy = { version = snapshot.version, revision = snapshot.revision, rng = snapshot.rng,
                entities = {}, log = snapshot.log, applied = {} }
            for _, e in ipairs(snapshot.entities) do copy.entities[#copy.entities + 1] = { id = e.id, kind = e.kind, fields = e.fields } end
            fn(copy)
            return state_mod.restore(copy)
        end
        assert.is_nil((state_mod.restore(nil)))
        assert.is_nil((state_mod.restore({ version = 2, revision = 0 })))
        assert.is_nil((state_mod.restore({ version = 1, revision = -1 })))
        assert.is_nil((state_mod.restore({ version = 1, revision = "0" })))
        assert.is_nil(mutate(function(c) c.rng = { rng = 0 } end))
        assert.is_nil(mutate(function(c) c.entities[1].id = "bad id!" end))
        assert.is_nil(mutate(function(c) c.entities[1].kind = 5 end))
        assert.is_nil(mutate(function(c) c.entities[2] = { id = "a", kind = "x", fields = {} } end)) -- duplicate
        local cyclic = {}
        cyclic.self = cyclic
        assert.is_nil(mutate(function(c) c.entities[1].fields = cyclic end))
        assert.is_nil(mutate(function(c) c.log = { version = 99, entries = {} } end))
    end)

    it("shares a caller-built event log when asked", function()
        local log = eventlog.new()
        local st = assert(state_mod.new({ event_log = log }))
        assert.equal(log, st:log())
        st:transact(function(tx) tx:create("a", "x") end, { actor = "Blue" })
        assert.equal(1, log:count())
        assert.equal("Blue", log:entries()[1].actor)
        assert.is_nil((state_mod.new({ event_log = "nope" })))
    end)
end)

describe("sdk/state/state privacy", function()
    it("never lets secrets or tables reach the event log (negative control included)", function()
        local st = new_state()
        -- Entities may hold game data; event fields may not smuggle secrets.
        st:transact(function(tx)
            tx:create("deck", "deck", { cards = { "card-a", "card-b" } })
        end, {
            actor = "Red",
            action = "shuffle",
            event_fields = {
                note = "used " .. FAKE_KEY .. " while shuffling",
                count = 2,
                hidden = { "must be dropped" },
                revision = "must not override the transaction fact",
            },
        })
        local entry = st:log():entries()[1]
        assert.is_nil(entry.note:find("proj", 1, true))
        assert.True(entry.note:find("[REDACTED]", 1, true) ~= nil)
        assert.equal(2, entry.count)
        assert.is_nil(entry.hidden)
        assert.equal(st:revision(), entry.revision) -- reserved key kept

        -- The snapshot's log section is redacted the same way ...
        local snap_text = dump(st:serialize().log)
        assert.is_nil(snap_text:find("proj", 1, true))
        -- ... and entity data stays out of the log entirely.
        for _, e in ipairs(st:log():entries()) do
            assert.is_nil(dump(e):find("card%-a", 1))
        end

        -- Negative control: the detector catches the very same secret in a
        -- naive recorder that stores fields unredacted.
        local naive = { note = "used " .. FAKE_KEY .. " while shuffling" }
        assert.is_true(dump(naive):find("proj", 1, true) ~= nil)
    end)
end)
