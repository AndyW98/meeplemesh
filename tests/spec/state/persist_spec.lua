-- Save-file envelope: secret scan, size budget, legacy load (issue #8).
-- Pure Lua; no TTS stubs needed. The JSON encoder/decoder are faked with a
-- deterministic serializer plus a lookup table, per the module's injection design.
local persist = require("sdk.state.persist")

local SECRET = "hunter2-host-secret"

-- Fake JSON: serialize() sorts keys and grows with content (so the byte-budget
-- tests are meaningful); encode() records the table so decode() can hand it back.
local store = {}
local serial = 0

local function serialize(value)
    local t = type(value)
    if t == "string" then return string.format("%q", value) end
    if t == "number" or t == "boolean" then return tostring(value) end
    if t == "table" then
        local keys = {}
        for k in pairs(value) do keys[#keys + 1] = tostring(k) end
        table.sort(keys)
        local parts = {}
        for _, k in ipairs(keys) do parts[#parts + 1] = k .. "=" .. serialize(value[k]) end
        return "{" .. table.concat(parts, ",") .. "}"
    end
    return "?"
end

local function encode(t)
    serial = serial + 1
    -- Fixed-width id: identical content must yield identical length, or the
    -- byte-budget tests would measure the counter instead of the payload.
    local s = string.format("doc%08d:", serial) .. serialize(t)
    store[s] = t
    return s
end

local function decode(s)
    return store[s]
end

--- Flatten anything so a raw secret can be hunted in a report (leak detector).
local function dump(value)
    if type(value) ~= "table" then return tostring(value) end
    local parts = {}
    for k, v in pairs(value) do parts[#parts + 1] = tostring(k) .. "=" .. dump(v) end
    return "{" .. table.concat(parts, ",") .. "}"
end

describe("sdk/state/persist", function()
    it("exposes the envelope constants", function()
        assert.equal("meeplemesh", persist.FORMAT)
        assert.equal(1, persist.VERSION)
        assert.equal(60000, persist.DEFAULT_MAX_BYTES)
        assert.equal(1048576, persist.MAX_BYTES_CAP)
    end)

    it("round-trips sections through the envelope", function()
        local sections = {
            connector = { mode = "connector", port = 36096 },
            host_config = { name = "Table", model = "meeple" },
        }
        local text, report = assert(persist.encode(sections, { encode = encode }))
        assert.is_string(text)
        assert.equal(#text, report.bytes)
        assert.same({ "connector", "host_config" }, report.kept) -- kept is sorted
        assert.same({}, report.dropped)

        local decoded, dreport = assert(persist.decode(text, { decode = decode }))
        assert.same(sections.connector, decoded.connector)
        assert.same(sections.host_config, decoded.host_config)
        assert.same({ version = persist.VERSION }, dreport)
    end)

    it("drops a section whose value holds a secret, leaving no trace", function()
        local sections = {
            host_config = { note = "key is " .. SECRET .. " now", name = "Host" },
            connector = { mode = "connector" },
        }
        local text, report = assert(persist.encode(sections, { encode = encode, secrets = { SECRET } }))
        assert.same({ "connector" }, report.kept)
        assert.same({ host_config = "secret" }, report.dropped)
        assert.is_nil(text:find(SECRET, 1, true))
        assert.is_nil(dump(report):find(SECRET, 1, true)) -- never in the report either
    end)

    it("drops a section whose KEY holds a secret", function()
        local sections = { host_config = { [SECRET] = 1, name = "Host" } }
        local _, report = assert(persist.encode(sections, { encode = encode, secrets = { SECRET } }))
        assert.same({ host_config = "secret" }, report.dropped)
        assert.same({}, report.kept)
    end)

    it("drops bearer tokens and sk- key shapes without a secrets list", function()
        local sections = {
            a_sec = { auth = "Bearer abc.def" },
            b_sec = { key = "sk-abc123" },
            c_sec = { plain = "hello world" },
        }
        local _, report = assert(persist.encode(sections, { encode = encode }))
        assert.same({ a_sec = "secret", b_sec = "secret" }, report.dropped)
        assert.same({ "c_sec" }, report.kept)
    end)

    it("applies the is_secret detector and tolerates one that raises", function()
        local sections = {
            host_config = { name = "panel" },
            connector = { mode = "connector" },
        }
        local _, report = assert(persist.encode(sections, {
            encode = encode,
            is_secret = function(s) return s == "panel" end,
        }))
        assert.same({ host_config = "secret" }, report.dropped)
        assert.same({ "connector" }, report.kept)

        local _, report2 = assert(persist.encode(sections, {
            encode = encode,
            is_secret = function() error("detector broken") end,
        }))
        assert.same({}, report2.dropped) -- an error counts as "not a secret"
        assert.same({ "connector", "host_config" }, report2.kept)
    end)

    it("drops invalid values and bad names; skips nil values", function()
        local sections = { ok_sec = { a = 1 } }
        sections.bad_fn = { fn = function() end } -- a function is not plain data
        sections["bad name!"] = { a = 1 }         -- space and ! are not [%w_]
        sections.gone = nil                       -- nil/absent: skipped, no report entry
        local _, report = assert(persist.encode(sections, { encode = encode }))
        assert.same({ bad_fn = "invalid", ["bad name!"] = "bad name" }, report.dropped)
        assert.same({ "ok_sec" }, report.kept)
        assert.is_nil(report.dropped.gone)
    end)

    it("drops by drop_order to fit the byte budget", function()
        local sections = {
            big = { data = string.rep("x", 500) },
            small = { a = 1 },
        }
        local full_text = assert(persist.encode(sections, { encode = encode }))
        local small_only = assert(persist.encode({ small = sections.small }, { encode = encode }))

        -- A budget that fits the envelope without "big" but not with it.
        local text, report = assert(persist.encode(sections, {
            encode = encode, drop_order = { "big" }, max_bytes = #small_only,
        }))
        assert.same({ "small" }, report.kept)
        assert.same({ big = "size" }, report.dropped)
        assert.equal(#text, report.bytes)
        assert.is_true(#text <= #small_only)

        -- drop_order is respected in order: "small" listed first goes first.
        local _, report2 = assert(persist.encode(sections, {
            encode = encode, drop_order = { "small", "big" }, max_bytes = #full_text - 1,
        }))
        assert.same({ "big" }, report2.kept)
        assert.same({ small = "size" }, report2.dropped)
    end)

    it("fails with 'too large' when nothing is droppable", function()
        local sections = { big = { data = string.rep("y", 500) } }
        local text, reason, report = persist.encode(sections, {
            encode = encode, max_bytes = 10, drop_order = {},
        })
        assert.is_nil(text)
        assert.equal("too large", reason)
        assert.is_table(report)
        assert.same({ "big" }, report.kept)
        assert.same({}, report.dropped)
        assert.is_nil(report.bytes)

        local text2, reason2 = persist.encode(sections, { encode = encode, max_bytes = 10 })
        assert.is_nil(text2)
        assert.equal("too large", reason2)
    end)

    it("validates the encode options", function()
        local sections = { a_sec = { b = 1 } }
        local text, reason = persist.encode(sections, {})
        assert.is_nil(text)
        assert.equal("encode must be a function", reason)

        for _, bad in ipairs({ 0, 2.5, -1, "big", persist.MAX_BYTES_CAP + 1 }) do
            local _, r = persist.encode(sections, { encode = encode, max_bytes = bad })
            assert.equal("bad max_bytes", r)
        end

        local _, r2 = persist.encode("nope", { encode = encode })
        assert.equal("sections must be a table", r2)
        local _, r3 = persist.encode(7, { encode = encode })
        assert.equal("sections must be a table", r3)

        local _, r4 = persist.encode(sections, { encode = function() error("boom") end })
        assert.equal("encode failed", r4)
        local _, r5 = persist.encode(sections, { encode = function() return 42 end })
        assert.equal("encode failed", r5)
    end)

    it("treats nil and empty text as a fresh game", function()
        local sections, report = assert(persist.decode("", { decode = decode }))
        assert.same({}, sections)
        assert.same({ fresh = true }, report)
        sections, report = assert(persist.decode(nil, { decode = decode }))
        assert.same({}, sections)
        assert.is_true(report.fresh)
    end)

    it("requires a decode function", function()
        local sections, reason = persist.decode("x", {})
        assert.is_nil(sections)
        assert.equal("decode must be a function", reason)
    end)

    it("rejects garbage and non-table decode results", function()
        local sections, reason = persist.decode("garbage", {
            decode = function() error("bad json") end,
        })
        assert.is_nil(sections)
        assert.equal("corrupt save", reason)
        assert.equal("corrupt save", select(2, persist.decode("g", { decode = function() return "s" end })))
        assert.equal("corrupt save", select(2, persist.decode("g", { decode = function() return 42 end })))
        assert.equal("corrupt save", select(2, persist.decode("g", { decode = function() return nil end })))
        assert.equal("corrupt save", select(2, persist.decode(42, { decode = decode }))) -- non-string text
    end)

    it("checks the envelope version and structure", function()
        local newer, reason = persist.decode("x", { decode = function()
            return { format = persist.FORMAT, version = 2, sections = {} }
        end })
        assert.is_nil(newer)
        assert.equal("newer save version", reason)
        assert.equal("corrupt save", select(2, persist.decode("x", { decode = function()
            return { format = persist.FORMAT, version = "x", sections = {} }
        end })))
        assert.equal("corrupt save", select(2, persist.decode("x", { decode = function()
            return { format = persist.FORMAT, version = 1.5, sections = {} }
        end })))
        assert.equal("corrupt save", select(2, persist.decode("x", { decode = function()
            return { format = persist.FORMAT, sections = {} } -- no version
        end })))
        assert.equal("corrupt save", select(2, persist.decode("x", { decode = function()
            return { format = persist.FORMAT, version = 1 } -- no sections
        end })))
    end)

    it("keeps only valid names and table values on decode", function()
        local fake = {
            format = persist.FORMAT,
            version = 1,
            sections = {
                host_config = { api = "host" },
                [string.rep("a", 33)] = { a = 1 },   -- 33 chars: too long
                [string.rep("b", 32)] = { a = 2 },   -- 32 chars: the boundary, kept
                ["bad name!"] = { a = 3 },           -- space and !
                [7] = { a = 4 },                     -- non-string key
                scalar = 5,                          -- non-table value
                nested = { deep = { ok = true } },
            },
        }
        local sections, report = assert(persist.decode("x", { decode = function() return fake end }))
        assert.same({
            host_config = { api = "host" },
            [string.rep("b", 32)] = { a = 2 },
            nested = { deep = { ok = true } },
        }, sections)
        assert.same({ version = 1 }, report)
    end)

    it("loads the earlier save format as legacy", function()
        local sections, report = assert(persist.decode("legacy", { decode = function()
            return { host_config = { api = "k" }, connector = { mode = "connector" } }
        end }))
        assert.same({ host_config = { api = "k" }, connector = { mode = "connector" } }, sections)
        assert.same({ legacy = true }, report)

        -- Only one of the two tables present still loads.
        local only = assert(persist.decode("legacy2", { decode = function()
            return { connector = { mode = "connector" } }
        end }))
        assert.same({ connector = { mode = "connector" } }, only)
    end)

    it("rejects anything else as unrecognized", function()
        assert.equal("unrecognized save", select(2, persist.decode("x", { decode = function()
            return { other = 1 }
        end })))
        assert.equal("unrecognized save", select(2, persist.decode("x", { decode = function()
            return { format = "other", version = 1, sections = {} }
        end })))
        assert.equal("unrecognized save", select(2, persist.decode("x", { decode = function()
            return { host_config = true } -- not a table: not the legacy shape either
        end })))
    end)
end)
