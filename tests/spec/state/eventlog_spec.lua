-- Bounded, redacted event log (issue #6). Pure Lua; no TTS stubs needed.
local eventlog = require("sdk.state.eventlog")

local FAKE_KEY = "sk-" .. "proj-" .. "Ab1Cd2Ef" .. "3456789012" -- key shape, built at runtime
local HOST_SECRET = "hunter2-under-the-table"

local function dump(value)
    if type(value) ~= "table" then return tostring(value) end
    local parts = {}
    for k, v in pairs(value) do parts[#parts + 1] = tostring(k) .. "=" .. dump(v) end
    return "{" .. table.concat(parts, ",") .. "}"
end

--- Every place a raw secret could hide in an entry (leak detector).
local function find_secret(entry, secret)
    return dump(entry):find(secret, 1, true) ~= nil
end

describe("sdk/state/eventlog", function()
    it("records ordered, numbered metadata events", function()
        local now = 100
        local log = eventlog.new({ clock = function() return now end })
        log:append("transaction", { actor = "Red", revision = 1, changes = 2 })
        now = 200
        log:append("turn", { actor = "Blue" })
        local entries = log:entries()
        assert.equal(2, #entries)
        assert.equal(1, entries[1].seq)
        assert.equal(100, entries[1].t)
        assert.equal("transaction", entries[1].type)
        assert.equal("Red", entries[1].actor)
        assert.equal(200, entries[2].t)
        assert.equal(2, log:count())
    end)

    it("trims to max_entries, keeping the newest and the sequence numbers", function()
        local log = eventlog.new({ max_entries = 3 })
        for i = 1, 7 do log:append("e" .. i, { i = i }) end
        local entries = log:entries()
        assert.equal(3, #entries)
        assert.equal(5, entries[1].seq)
        assert.equal(7, entries[3].seq)
        log:append("e8") -- the counter keeps counting while old entries are trimmed
        entries = log:entries()
        assert.equal(3, #entries)
        assert.equal(8, entries[3].seq)
    end)

    it("last() returns the recent tail", function()
        local log = eventlog.new()
        for i = 1, 10 do log:append("e" .. i, { i = i }) end
        local tail = log:last(3)
        assert.equal(3, #tail)
        assert.equal(8, tail[1].i)
        assert.equal(10, tail[3].i)
        assert.same({}, log:last(0))
    end)

    it("clear() empties the log", function()
        local log = eventlog.new()
        log:append("x")
        log:clear()
        assert.equal(0, log:count())
    end)

    it("keeps scalars, drops tables and non-conforming keys, bounds field count", function()
        local log = eventlog.new()
        local entry = log:append("t", {
            n = 5, b = true, s = "ok",
            table_field = { "smuggled", hand = { "card" } },
            func_field = function() end,
            ["bad key!"] = 1,
        })
        assert.equal(5, entry.n)
        assert.equal(true, entry.b)
        assert.equal("ok", entry.s)
        assert.is_nil(entry.table_field)
        assert.is_nil(entry.func_field)
        assert.is_nil(entry["bad key!"])

        local many = {}
        for i = 1, 40 do many["f" .. i] = i end
        local entry2 = log:append("t", many)
        local count = 0
        for _ in pairs(entry2) do count = count + 1 end
        -- seq + type + at most MAX_FIELDS payload fields
        assert.True(count <= 2 + eventlog.MAX_FIELDS)
    end)

    it("redacts key shapes, bearer tokens, control characters and truncates", function()
        local log = eventlog.new({ secrets = { HOST_SECRET } })
        local entry = log:append("t", {
            key = "used " .. FAKE_KEY .. " now",
            token = "Bearer abcDEF012345",
            secret = "the password is " .. HOST_SECRET,
            noisy = "line1\nline2\ttab",
            long = string.rep("x", 500),
        })
        assert.is_nil(entry.key:find("proj", 1, true))
        assert.True(entry.key:find("[REDACTED]", 1, true) ~= nil)
        assert.True(entry.token:find("[REDACTED]", 1, true) ~= nil)
        assert.is_nil(entry.secret:find(HOST_SECRET, 1, true))
        assert.True(entry.secret:find("[REDACTED]", 1, true) ~= nil)
        assert.is_nil(entry.noisy:find("\n", 1, true))
        assert.is_nil(entry.noisy:find("\t", 1, true))
        assert.True(#entry.long <= eventlog.MAX_FIELD_TEXT + 3)
    end)

    it("serialize/restore round-trips the tail and continues numbering", function()
        local log = eventlog.new({ max_entries = 10, max_saved = 4 })
        for i = 1, 6 do log:append("e" .. i, { i = i, note = "n" .. i }) end
        local saved = log:serialize()
        assert.is_true(saved.truncated)
        assert.equal(4, #saved.entries)

        local restored = assert(eventlog.restore(saved))
        assert.equal(4, restored:count())
        assert.equal(3, restored:entries()[1].seq)
        local next_entry = restored:append("after")
        assert.equal(7, next_entry.seq)
    end)

    it("restore re-sanitizes a hand-edited save (no unbounded data smuggled in)", function()
        local hand_edited = {
            version = 1, seq = 2,
            entries = {
                { seq = 1, type = "t", bad = { "table" }, key = FAKE_KEY, t = 42 },
                { seq = 2, type = "t2" },
            },
        }
        local restored = assert(eventlog.restore(hand_edited))
        local entry = restored:entries()[1]
        assert.is_nil(entry.bad)
        assert.is_nil(entry.key:find("proj", 1, true))
        assert.equal(42, entry.t)
        assert.equal(3, restored:append("x").seq)
    end)

    it("restore re-applies runtime options (secrets are never saved)", function()
        local secret = "hunter2-host-secret"
        local log = eventlog.new({ secrets = { secret } })
        log:append("t", { note = "the password is " .. secret })
        local saved = log:serialize()
        assert.is_false(find_secret(saved, secret)) -- the snapshot never holds it

        local restored = assert(eventlog.restore(saved, { secrets = { secret } }))
        local entry = restored:append("t2", { note = "again " .. secret })
        assert.is_nil(entry.note:find(secret, 1, true))

        local bounded = assert(eventlog.restore(saved, { max_entries = 2 }))
        for i = 1, 3 do bounded:append("e" .. i, { i = i }) end
        assert.equal(2, bounded:count())
    end)

    it("rejects malformed log data", function()
        assert.is_nil((eventlog.restore(nil)))
        assert.is_nil((eventlog.restore({ version = 2, entries = {} })))
        assert.is_nil((eventlog.restore({ version = 1, entries = "nope" })))
        assert.is_nil((eventlog.restore({ version = 1, entries = { { seq = 1 } } }))) -- no type
        assert.has_error(function() eventlog.new({ max_entries = 0 }) end)
        assert.has_error(function() eventlog.new({ max_entries = 1.5 }) end)
        assert.has_error(function() eventlog.new({ max_saved = -1 }) end)
    end)

    it("PRIVACY negative control: the leak detector catches a raw copy", function()
        -- The real log must not carry the secret ...
        local log = eventlog.new({ secrets = { HOST_SECRET } })
        log:append("transaction", { actor = "Red", key = FAKE_KEY, secret = HOST_SECRET })
        for _, entry in ipairs(log:entries()) do
            assert.is_false(find_secret(entry, FAKE_KEY), "key leaked: " .. dump(entry))
            assert.is_false(find_secret(entry, HOST_SECRET), "secret leaked: " .. dump(entry))
        end
        -- ... and the detector is proven by running it against a naive log
        -- that stores fields unredacted (the leak it must never become).
        local naive = { seq = 1, type = "transaction", actor = "Red", key = FAKE_KEY, secret = HOST_SECRET }
        assert.is_true(find_secret(naive, FAKE_KEY))
        assert.is_true(find_secret(naive, HOST_SECRET))
    end)
end)
