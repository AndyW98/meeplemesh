-- Unit tests for sdk/ui/adjudication_section.lua (host panel section for
-- disputed moves, issue #9). Real adjudication queue: a real sdk/state state
-- with one entity, a fake adapter and a revert log (the contract fakes from
-- tests/spec/board/adjudicate_spec.lua). The fake controller is only passed
-- through: host_panel re-renders after a section click, so the section
-- itself calls no methods on it.
local state_mod = require("sdk.state.state")
local adjudicate = require("sdk.board.adjudicate")
local adjudication_section = require("sdk.ui.adjudication_section")

local M = adjudication_section
local IDS = M.IDS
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

-- A real state with one entity at "home" plus a queue with room for `count`
-- pending items. Every on_revert call is recorded in reverts.
local function new_queue(count)
    local state = assert(state_mod.new())
    local reverts = {}
    local q = assert(adjudicate.new({
        state = state,
        adapter = fake_adapter(),
        on_revert = function(guid, entity, reason)
            reverts[#reverts + 1] = { guid = guid, entity = entity, reason = reason }
        end,
        max_pending = count,
    }))
    assert(state:transact(function(tx)
        tx:create(ENTITY, "piece", { at = "home" })
    end))
    return { q = q, state = state, reverts = reverts }
end

-- A valid disputed move; `fields` override individual keys.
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

-- Submit `n` items that can all be told apart (distinct guid, reason and
-- destination) so the tests can tell the oldest from the second one.
local function fill(q, n)
    for i = 1, n do
        assert(q:submit(item({
            guid = "guid" .. i,
            reason = "reason " .. i,
            action = { type = "move", entity = ENTITY, to = "field" .. i },
        })))
    end
end

describe("sdk/ui/adjudication_section", function()
    local ctrl

    before_each(function()
        ctrl = {} -- passed through only; the section calls nothing on it
    end)

    local function new_section(queue)
        return M.new({ get_queue = function() return queue end })
    end

    local function render(section)
        local d = {}
        section.render(ctrl, d)
        return d
    end

    local function render_with(queue)
        return render(new_section(queue))
    end

    it("requires get_queue", function()
        assert.has_error(function() M.new() end)
        local ok, err = pcall(M.new, {})
        assert.is_false(ok)
        assert.is_truthy(tostring(err):find("adjudication_section needs get_queue", 1, true))
        assert.is_table(M.new({ get_queue = function() return nil end }))
    end)

    it("owns exactly the mm_adj_ ids", function()
        local section = M.new({ get_queue = function() return nil end })
        for _, id in pairs(IDS) do assert.is_true(section.owns(id)) end
        for i = 1, M.ROWS do
            for _, id in pairs(M.row_ids(i)) do assert.is_true(section.owns(id)) end
        end
        assert.is_false(section.owns("mm_upd_check"))
        assert.is_false(section.owns(nil))
    end)

    it("hides the section without a queue or with an empty one", function()
        local d = render_with(nil)
        assert.equal("false", d[IDS.root].active)
        local env = new_queue(5)
        local empty = render_with(env.q)
        assert.equal("false", empty[IDS.root].active)
    end)

    it("lists pending items oldest first, up to M.ROWS rows", function()
        local env = new_queue(5)
        fill(env.q, 2)
        local d = render_with(env.q)
        assert.equal("true", d[IDS.root].active)
        assert.equal("Disputed moves (2)", d[IDS.title].value)
        for i = 1, 2 do
            local ids = M.row_ids(i)
            assert.equal("true", d[ids.row].active)
            assert.equal("Red move piece-1: reason " .. i .. " (move)", d[ids.text].value)
        end
        assert.equal("false", d[M.row_ids(3).row].active)
        assert.equal("false", d[IDS.more].active)
        assert.equal("false", d[IDS.status].active)
    end)

    it("counts the items beyond the visible rows", function()
        local env = new_queue(5)
        fill(env.q, 5)
        local d = render_with(env.q)
        assert.equal("Disputed moves (5)", d[IDS.title].value)
        for i = 1, M.ROWS do
            assert.equal("true", d[M.row_ids(i).row].active)
        end
        assert.equal("true", d[IDS.more].active)
        assert.equal("+2 more waiting", d[IDS.more].value)
    end)

    it("accept applies the oldest item through the queue", function()
        local env = new_queue(5)
        fill(env.q, 2)
        local section = new_section(env.q)
        section.on_click(ctrl, nil, M.row_ids(1).accept)
        assert.same({ at = "field1" }, env.state:get(ENTITY))
        assert.equal(1, env.q:count())
        assert.equal(0, #env.reverts)
        local d = render(section)
        assert.equal("Disputed moves (1)", d[IDS.title].value)
        -- the remaining item is now the oldest, in row 1
        assert.equal("Red move piece-1: reason 2 (move)", d[M.row_ids(1).text].value)
    end)

    it("reports a failed accept and keeps the item", function()
        local env = new_queue(5)
        env.q:submit(item({ action = { type = "move", entity = ENTITY, to = "boom" } }))
        local section = new_section(env.q)
        section.on_click(ctrl, nil, M.row_ids(1).accept)
        assert.equal(1, env.q:count()) -- still pending: the host may Revert
        local d = render(section)
        assert.equal("true", d[IDS.status].active)
        assert.equal("Could not accept: boom", d[IDS.status].value)
    end)

    it("clears an old error after a successful accept", function()
        local env = new_queue(5)
        env.q:submit(item({ action = { type = "move", entity = ENTITY, to = "boom" } }))
        local section = new_section(env.q)
        section.on_click(ctrl, nil, M.row_ids(1).accept)
        local d = render(section)
        assert.equal("true", d[IDS.status].active)
        assert.equal("Could not accept: boom", d[IDS.status].value)
        -- a second, working dispute: accepting it clears the remembered error
        env.q:submit(item())
        section.on_click(ctrl, nil, M.row_ids(2).accept)
        assert.equal(1, env.q:count()) -- the boom item is still pending
        local after = render(section)
        assert.equal("false", after[IDS.status].active)
        assert.is_nil(after[IDS.status].value)
    end)

    it("revert asks the queue to move the item back", function()
        local env = new_queue(5)
        fill(env.q, 2)
        local section = new_section(env.q)
        section.on_click(ctrl, nil, M.row_ids(2).revert)
        assert.equal(1, #env.reverts)
        assert.equal("guid2", env.reverts[1].guid)
        assert.equal("host reverted", env.reverts[1].reason)
        assert.equal(1, env.q:count())
        assert.equal("a1", env.q:pending()[1].id) -- the first item is untouched
    end)

    it("ignores clicks on rows beyond the pending list", function()
        local env = new_queue(5)
        fill(env.q, 2)
        local section = new_section(env.q)
        section.on_click(ctrl, nil, M.row_ids(3).accept)
        section.on_click(ctrl, nil, M.row_ids(3).revert)
        assert.equal(2, env.q:count())
        assert.equal(0, #env.reverts)
        assert.same({ at = "home" }, env.state:get(ENTITY))
    end)

    it("reports a queue call that raises", function()
        local env = new_queue(5)
        fill(env.q, 1)
        env.q.accept = function() error("queue down", 0) end
        local section = new_section(env.q)
        section.on_click(ctrl, nil, M.row_ids(1).accept)
        assert.equal(1, env.q:count())
        local d = render(section)
        assert.equal("Could not apply the decision.", d[IDS.status].value)
    end)
end)
