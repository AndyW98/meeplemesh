-- sdk/sandbox/handles (issue #14). Pure Lua; mocked records, no TTS.
local handles_mod = require("sdk.sandbox.handles")

local function rec(guid, name, kind) return { guid = guid, name = name, type = kind } end
local function public() return true end

-- Every string in a nested table, concatenated (for leak searches).
local function dump(v, out)
    out = out or {}
    if type(v) == "table" then
        for k, x in pairs(v) do dump(k, out) dump(x, out) end
    else
        out[#out + 1] = tostring(v)
    end
    return table.concat(out, "|")
end

describe("sdk/sandbox/handles", function()
    it("slugs names and falls back to the type for unnamed objects", function()
        assert.equal("red_soldier_big", handles_mod.slug("Red Soldier (big)"))
        assert.equal("bold_name", handles_mod.slug("[b]Bold[/b] Name"))
        assert.is_nil(handles_mod.slug("  42 "))
        assert.is_nil(handles_mod.slug(nil))
        assert.is_true(#handles_mod.slug(string.rep("abc ", 40)) <= handles_mod.MAX_SLUG)
        local h = handles_mod.new()
        h:sync({ rec("a1", "Soldier", "Figurine"), rec("a2", nil, "Generic"), rec("a3", "", "Card"),
            rec("a4", "Soldier", "Figurine") }, public)
        assert.equal("soldier_1", h:handle("a1"))
        assert.equal("unknown_token_2", h:handle("a2"))
        assert.equal("unknown_card_3", h:handle("a3"))
        assert.equal("soldier_4", h:handle("a4"))
        assert.same({ bound = 4, unnamed = 2 }, h:stats())
        assert.equal("a4", h:resolve("soldier_4"))
        assert.is_nil(h:resolve("soldier_9"))
        assert.is_nil(h:resolve(7))
    end)

    it("never puts a private object's name into its handle", function()
        local h = handles_mod.new()
        h:sync({ rec("p1", "Secret Plan", "Card") }, function() return false end)
        assert.equal("card_1", h:handle("p1"))
        h:sync({ rec("p2", "Secret Plan", "Card") }) -- default: not public
        assert.equal("card_2", h:handle("p2"))
        assert.equal("card_1", h:opaque("p1")) -- already name-free
        assert.is_nil(string.find(string.lower(dump(h:serialize())), "secret", 1, true))
    end)

    it("gives name-based handles a name-free opaque alias that resolves back", function()
        local h = handles_mod.new()
        h:sync({ rec("a1", "Fireball", "Card") }, public)
        assert.equal("fireball_1", h:handle("a1"))
        local alias = h:opaque("a1")
        assert.equal("card_2", alias)
        assert.equal(alias, h:opaque("a1"))
        assert.equal("a1", h:resolve(alias))
        assert.is_nil(h:opaque("zz"))
    end)

    it("keeps handles across re-reads, state changes and save/load", function()
        local h = handles_mod.new()
        local records = { rec("a1", "Soldier", "Figurine"), rec("a2", "Deck", "Deck") }
        h:sync(records, public)
        local alias = h:opaque("a1")
        -- Re-read with the name changed: the handle does not move.
        assert.equal(0, h:sync({ rec("a1", "Renamed", "Figurine"), rec("a2", "Deck", "Deck") }, public))
        assert.equal("soldier_1", h:handle("a1"))
        -- State change (audit OBJ-7): new GUID, same handle and alias.
        assert.is_true(h:rebind("a1", "b1"))
        assert.is_nil(h:handle("a1"))
        assert.equal("soldier_1", h:handle("b1"))
        assert.equal("b1", h:resolve(alias))
        assert.equal(alias, h:opaque("b1"))
        assert.is_nil((h:rebind("nope", "c1")))
        assert.is_nil((h:rebind("b1", "a2"))) -- taken by another object
        -- Save/load.
        local data = h:serialize()
        local h2 = assert(handles_mod.restore(data))
        assert.equal("soldier_1", h2:handle("b1"))
        assert.equal("deck_2", h2:handle("a2"))
        assert.equal("b1", h2:resolve(alias))
        assert.same(h:stats(), h2:stats())
        h2:sync({ rec("a9", "New", "Card") }, public)
        assert.equal("new_4", h2:handle("a9")) -- counter continues after the alias (3)
    end)

    it("prunes handles of objects that are gone", function()
        local h = handles_mod.new()
        h:sync({ rec("a1", nil, "Card"), rec("a2", "X", "Card") }, public)
        h:opaque("a2")
        assert.equal(1, h:prune({ rec("a2", "X", "Card") }))
        assert.is_nil(h:handle("a1"))
        assert.same({ bound = 1, unnamed = 0 }, h:stats())
    end)

    it("rejects malformed snapshots", function()
        for _, bad in ipairs({ nil, {}, { version = 2 }, { version = 1, counter = -1 },
            { version = 1, counter = 1, registry = "x" },
            { version = 1, counter = 1, registry = { version = 1, bindings = {} }, aliases = { { guid = "a" } } },
            { version = 1, counter = 1, registry = { version = 1, bindings = {} }, unnamed = { 5 } } }) do
            assert.is_nil((handles_mod.restore(bad)))
        end
    end)
end)
