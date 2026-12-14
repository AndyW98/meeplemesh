-- Unit tests for sdk/sandbox/memory.lua (#19). Pure Lua; no TTS.

local memory = require("sdk.sandbox.memory")

describe("sdk.sandbox.memory", function()
    it("keeps notes per seat; one seat never recalls another's", function()
        local m = memory.new()
        m:add("Red", "Blue looks weak in Region 2")
        m:add("Blue", "Red bluffs")
        assert.same({ "Blue looks weak in Region 2" }, m:recall("Red", "").notes)
        assert.same({ "Red bluffs" }, m:recall("Blue", "").notes)
        assert.same({}, m:recall("Green", "").notes)
    end)

    it("is bounded: oldest unpinned notes are dropped first and counted", function()
        local m = memory.new()
        m:add("Red", "promise to Blue: no attack on Region 3", { pinned = true })
        for i = 1, memory.MAX_NOTES + 3 do m:add("Red", "fact number " .. i) end
        assert.equal(memory.MAX_NOTES, m:count("Red"))
        local r = m:recall("Red", "")
        assert.equal("(kept) promise to Blue: no attack on Region 3", r.notes[1])
        assert.equal(4, r.dropped)
        assert.equal(1 + memory.RECALL, #r.notes)
        assert.is_true(r.more > 0)
        -- pinned notes are bounded too
        for i = 1, memory.MAX_PINNED + 2 do m:add("Red", "deal " .. i, { pinned = true }) end
        local pinned = 0
        for _, n in ipairs(m:recall("Red", "").notes) do if n:find("^%(kept%)") then pinned = pinned + 1 end end
        assert.equal(memory.MAX_PINNED, pinned)
    end)

    it("recalls the notes that match what is on the table now", function()
        local m = memory.new()
        m:add("Red", "the dragon_4 token scores double")
        for i = 1, memory.RECALL + 2 do m:add("Red", "unrelated thought " .. i) end
        local r = m:recall("Red", '{"areas":[{"objects":["dragon_4: Dragon"]}]}')
        assert.truthy(table.concat(r.notes, "|"):find("dragon_4 token", 1, true))
        local without = m:recall("Red", "nothing relevant")
        assert.is_nil(table.concat(without.notes, "|"):find("dragon_4", 1, true))
    end)

    it("refreshes a repeated note instead of storing it twice, and drops notes by text", function()
        local m = memory.new()
        m:add("Red", "Watch Blue")
        m:add("Red", "watch blue", { pinned = true })
        assert.equal(1, m:count("Red"))
        assert.equal("(kept) Watch Blue", m:recall("Red", "").notes[1])
        assert.equal(1, m:drop("Red", "BLUE"))
        assert.equal(0, m:count("Red"))
        assert.is_nil(m:add("Red", "  "))
        assert.is_nil(m:add("no such seat!", "x"))
    end)

    it("survives a save with the hidden-name filter applied, and rejects bad data", function()
        local m = memory.new()
        m:add("Red", "I hold the SECRET card", { pinned = true })
        m:add("Red", "Blue owes me")
        local data = m:serialize(function(s) return (s:gsub("SECRET", "[hidden]")) end)
        local back = assert(memory.restore(data))
        local notes = back:recall("Red", "").notes
        assert.equal("(kept) I hold the [hidden] card", notes[1])
        assert.equal("Blue owes me", notes[2])
        assert.is_nil(memory.restore({ version = 2 }))
        assert.is_nil(memory.restore({ version = 1, seq = 0, seats = { { seat = "Red", notes = { { text = 1 } }, dropped = 0 } } }))
        -- model handoff: memory does not depend on the provider, so a new model sees the same notes
        assert.same(notes, back:recall("Red", "").notes)
    end)
end)
