-- GUID <-> entity registry of the board (issue #7).
-- Pure Lua; no TTS stubs needed (the module touches no TTS API).
local registry = require("sdk.board.registry")

local function new_registry(options)
    return assert(registry.new(options))
end

describe("sdk/board/registry", function()
    it("binds and looks up in both directions", function()
        local reg = new_registry()
        assert.is_true(reg:bind("abc123", "piece-1"))
        assert.equal("piece-1", reg:entity_for("abc123"))
        assert.equal("abc123", reg:guid_for("piece-1"))
        assert.is_nil(reg:entity_for("zzzzzz"))
        assert.is_nil(reg:guid_for("ghost"))
        assert.equal(1, reg:count())
        -- entity ids follow the sdk/state id rule (letters, digits, _ - .)
        assert.is_true(reg:bind("def456", "e_x-y.z"))
        assert.equal("e_x-y.z", reg:entity_for("def456"))
    end)

    it("is idempotent for the same guid and entity", function()
        local reg = new_registry()
        assert.is_true(reg:bind("abc123", "p1"))
        assert.is_true(reg:bind("abc123", "p1"))
        assert.equal(1, reg:count())
        assert.equal("p1", reg:entity_for("abc123"))
    end)

    it("rejects bad guids and bad entity ids", function()
        local reg = new_registry()
        local ok, err
        ok, err = reg:bind(nil, "p1")
        assert.is_nil(ok)
        assert.equal("bad guid", err)
        ok, err = reg:bind("", "p1")
        assert.is_nil(ok)
        assert.equal("bad guid", err)
        ok, err = reg:bind(123, "p1")
        assert.is_nil(ok)
        assert.equal("bad guid", err)
        ok, err = reg:bind("has space", "p1")
        assert.is_nil(ok)
        assert.equal("bad guid", err)
        ok, err = reg:bind("dash-bang!", "p1")
        assert.is_nil(ok)
        assert.equal("bad guid", err)
        ok, err = reg:bind(string.rep("a", 33), "p1")
        assert.is_nil(ok)
        assert.equal("bad guid", err)
        assert.is_true(reg:bind(string.rep("a", 32), "p1"))

        ok, err = reg:bind("xyz789", "")
        assert.is_nil(ok)
        assert.equal("bad entity id", err)
        ok, err = reg:bind("xyz789", "has space")
        assert.is_nil(ok)
        assert.equal("bad entity id", err)
        ok, err = reg:bind("xyz789", "bad/slash")
        assert.is_nil(ok)
        assert.equal("bad entity id", err)
        ok, err = reg:bind("xyz789", string.rep("a", 65))
        assert.is_nil(ok)
        assert.equal("bad entity id", err)
        assert.equal(1, reg:count()) -- only the one valid 32-char bind landed
    end)

    it("reports exact duplicate reasons without changing anything", function()
        local reg = new_registry()
        reg:bind("g1", "e1")
        local ok, err = reg:bind("g1", "e2")
        assert.is_nil(ok)
        assert.equal("guid already bound", err)
        local ok2, err2 = reg:bind("g2", "e1")
        assert.is_nil(ok2)
        assert.equal("entity already bound", err2)
        assert.equal(1, reg:count())
        assert.equal("e1", reg:entity_for("g1"))
        assert.is_nil(reg:entity_for("g2"))
    end)

    it("enforces the binding limit", function()
        local reg = new_registry({ max_bindings = 2 })
        assert.is_true(reg:bind("g1", "e1"))
        assert.is_true(reg:bind("g2", "e2"))
        local ok, err = reg:bind("g3", "e3")
        assert.is_nil(ok)
        assert.equal("binding limit reached", err)
        -- an idempotent re-bind still succeeds at the limit
        assert.is_true(reg:bind("g1", "e1"))
        -- unbinding frees a slot again
        assert.is_true(reg:unbind_entity("e1"))
        assert.is_true(reg:bind("g3", "e3"))
        assert.equal(2, reg:count())
    end)

    it("validates max_bindings", function()
        assert.is_nil((registry.new({ max_bindings = 0 })))
        assert.is_nil((registry.new({ max_bindings = 100001 })))
        assert.is_nil((registry.new({ max_bindings = 1.5 })))
        assert.is_nil((registry.new({ max_bindings = "2" })))
        assert.is_nil((registry.new({ max_bindings = -1 })))
        assert(registry.new())
        assert(registry.new({ max_bindings = 1 }))
        assert(registry.new({ max_bindings = 100000 }))
    end)

    it("unbinds by guid or by entity, and reports misses with false", function()
        local reg = new_registry()
        reg:bind("g1", "e1")
        reg:bind("g2", "e2")
        assert.is_true(reg:unbind_guid("g1"))
        assert.is_false(reg:unbind_guid("g1")) -- gone already
        assert.is_nil(reg:entity_for("g1"))
        assert.is_nil(reg:guid_for("e1"))
        assert.equal("g2", reg:guid_for("e2"))
        assert.equal(1, reg:count())
        assert.is_true(reg:unbind_entity("e2"))
        assert.is_false(reg:unbind_entity("e2"))
        assert.is_false(reg:unbind_guid("g2"))
        assert.is_false(reg:unbind_entity("ghost"))
        assert.equal(0, reg:count())
    end)

    it("rebinds an entity to a new guid and releases the old one", function()
        local reg = new_registry()
        reg:bind("oldguid1", "e1")
        assert.is_true(reg:rebind("e1", "newguid1"))
        assert.equal("newguid1", reg:guid_for("e1"))
        assert.equal("e1", reg:entity_for("newguid1"))
        assert.is_nil(reg:entity_for("oldguid1"))
        assert.equal(1, reg:count())
        -- rebinding to the current guid is a no-op success
        assert.is_true(reg:rebind("e1", "newguid1"))

        local ok, err = reg:rebind("ghost", "whatever")
        assert.is_nil(ok)
        assert.equal("unknown entity", err)
        local ok2, err2 = reg:rebind("e1", "bad guid!")
        assert.is_nil(ok2)
        assert.equal("bad guid", err2)

        -- a guid owned by a DIFFERENT entity is rejected
        reg:bind("taken", "e2")
        local ok3, err3 = reg:rebind("e1", "taken")
        assert.is_nil(ok3)
        assert.equal("guid already bound", err3)
        assert.equal("newguid1", reg:guid_for("e1"))
        assert.equal("taken", reg:guid_for("e2"))
    end)

    it("hands out bindings sorted by entity id, as a copy", function()
        local reg = new_registry()
        reg:bind("g2", "e-b")
        reg:bind("g1", "e-a")
        local expected = { { guid = "g1", entity = "e-a" }, { guid = "g2", entity = "e-b" } }
        local list = reg:bindings()
        assert.same(expected, list)
        -- mutating the result must not reach the registry
        list[1].guid = "hacked"
        list[1].entity = "hacked"
        list[2] = nil
        list[3] = { guid = "g3", entity = "e-c" }
        assert.same(expected, reg:bindings())
        -- and every call returns a NEW table, never the same one twice
        local first_call = reg:bindings()
        local second_call = reg:bindings()
        assert.is_true(first_call ~= second_call)
        assert.same(first_call, second_call)
    end)

    it("round-trips through serialize/restore", function()
        local reg = new_registry()
        reg:bind("g1", "e-a")
        reg:bind("g2", "e-b")
        local snap = reg:serialize()
        assert.equal(1, snap.version)
        assert.same(reg:bindings(), snap.bindings)
        local copy = assert(registry.restore(snap))
        assert.same(reg:bindings(), copy:bindings())
        assert.equal(copy:count(), copy:count())
        assert.equal(reg:count(), copy:count())
        assert.equal("e-a", copy:entity_for("g1"))
        -- the snapshot is detached from the live registry
        snap.bindings[1].guid = "hacked"
        assert.equal("g1", reg:guid_for("e-a"))
    end)

    it("restore rejects malformed data and builds nothing", function()
        assert.is_nil((registry.restore(nil)))
        assert.is_nil((registry.restore("nope")))
        assert.is_nil((registry.restore(42)))
        assert.is_nil((registry.restore({})))                       -- no version
        assert.is_nil((registry.restore({ version = 2, bindings = {} })))
        assert.is_nil((registry.restore({ version = 1 })))           -- no bindings
        assert.is_nil((registry.restore({ version = 1, bindings = "nope" })))
        -- invalid item (not a table) and invalid fields
        assert.is_nil((registry.restore({
            version = 1,
            bindings = { { guid = "g", entity = "e" }, "junk" },
        })))
        assert.is_nil((registry.restore({ version = 1, bindings = { { guid = "g!", entity = "e" } } })))
        assert.is_nil((registry.restore({ version = 1, bindings = { { guid = "g", entity = "bad id!" } } })))
        assert.is_nil((registry.restore({ version = 1, bindings = { { entity = "e" } } })))
        -- duplicate guid and duplicate entity
        assert.is_nil((registry.restore({ version = 1, bindings = {
            { guid = "g1", entity = "e1" },
            { guid = "g1", entity = "e2" },
        } })))
        assert.is_nil((registry.restore({ version = 1, bindings = {
            { guid = "g1", entity = "e" },
            { guid = "g2", entity = "e" },
        } })))
        -- a well-formed empty snapshot restores to an empty registry
        local empty = assert(registry.restore({ version = 1, bindings = {} }))
        assert.equal(0, empty:count())
        assert.same({}, empty:bindings())
    end)

    it("restore honours options.max_bindings", function()
        local reg = new_registry()
        reg:bind("g1", "e1")
        reg:bind("g2", "e2")
        local snap = reg:serialize()
        assert.is_nil((registry.restore(snap, { max_bindings = 1 })))
        local one = assert(registry.restore(snap, { max_bindings = 2 }))
        assert.equal(2, one:count())
        local big = assert(registry.restore(snap, { max_bindings = 100 }))
        assert.equal(2, big:count())
        assert.is_nil((registry.restore(snap, { max_bindings = 0 })))
    end)
end)
