-- Scripted-move suppression guard (issue #7).
-- Pure Lua; the clock is injected, so tests advance time by hand.
local suppress = require("sdk.board.suppress")

describe("sdk/board/suppress", function()
    local now, clock

    before_each(function()
        now = 0
        clock = function() return now end
    end)

    it("requires a clock function and a sane window", function()
        local guard, err = suppress.new({})
        assert.is_nil(guard)
        assert.equal("clock must be a function", err)
        guard, err = suppress.new()
        assert.is_nil(guard)
        assert.equal("clock must be a function", err)
        guard, err = suppress.new({ clock = "not a function" })
        assert.is_nil(guard)
        assert.equal("clock must be a function", err)

        guard, err = suppress.new({ clock = clock, window = 0 })
        assert.is_nil(guard)
        assert.equal("bad window", err)
        guard, err = suppress.new({ clock = clock, window = -1 })
        assert.is_nil(guard)
        assert.equal("bad window", err)
        guard, err = suppress.new({ clock = clock, window = 61 })
        assert.is_nil(guard)
        assert.equal("bad window", err)
        guard, err = suppress.new({ clock = clock, window = "1" })
        assert.is_nil(guard)
        assert.equal("bad window", err)

        -- boundaries are fine, and the default window is 1.0 second
        assert(suppress.new({ clock = clock, window = 60 }))
        local g = assert(suppress.new({ clock = clock }))
        g:mark("g")
        assert.is_true(g:is_suppressed("g"))
        now = 0.999
        assert.is_true(g:is_suppressed("g"))
        now = 1
        assert.is_false(g:is_suppressed("g"))
    end)

    it("suppresses a guid until the window passes", function()
        local guard = assert(suppress.new({ clock = clock }))
        assert.is_true(guard:mark("abc123"))
        assert.is_true(guard:is_suppressed("abc123"))
        now = 0.5
        assert.is_true(guard:is_suppressed("abc123"))
        now = 1 -- exactly at the expiry: clock() < expiry is false
        assert.is_false(guard:is_suppressed("abc123"))
        assert.is_false(guard:is_suppressed("never-marked"))
        now = 100
        assert.is_false(guard:is_suppressed("abc123"))
    end)

    it("extends the window with extra_seconds", function()
        local guard = assert(suppress.new({ clock = clock }))
        assert.is_true(guard:mark("g", 5))
        now = 3
        assert.is_true(guard:is_suppressed("g"))
        now = 5.999
        assert.is_true(guard:is_suppressed("g"))
        now = 6 -- expiry was 0 + 1 + 5
        assert.is_false(guard:is_suppressed("g"))
    end)

    it("rejects bad guids and bad durations without marking", function()
        local guard = assert(suppress.new({ clock = clock }))
        local ok, err
        ok, err = guard:mark(nil)
        assert.is_nil(ok)
        assert.equal("bad guid", err)
        ok, err = guard:mark("")
        assert.is_nil(ok)
        assert.equal("bad guid", err)
        ok, err = guard:mark("has space")
        assert.is_nil(ok)
        assert.equal("bad guid", err)
        ok, err = guard:mark("dash-bang!")
        assert.is_nil(ok)
        assert.equal("bad guid", err)
        ok, err = guard:mark(string.rep("a", 33))
        assert.is_nil(ok)
        assert.equal("bad guid", err)
        ok, err = guard:mark("g", -0.1)
        assert.is_nil(ok)
        assert.equal("bad duration", err)
        ok, err = guard:mark("g", 61)
        assert.is_nil(ok)
        assert.equal("bad duration", err)
        ok, err = guard:mark("g", "5")
        assert.is_nil(ok)
        assert.equal("bad duration", err)
        ok, err = guard:mark("g", true)
        assert.is_nil(ok)
        assert.equal("bad duration", err)
        assert.equal(0, guard:active())
        -- the 32-character guid boundary is valid
        assert.is_true(guard:mark(string.rep("a", 32)))
        assert.equal(1, guard:active())
    end)

    it("re-marking keeps the later expiry and never shortens it", function()
        local guard = assert(suppress.new({ clock = clock, window = 5 }))
        assert.is_true(guard:mark("g", 10)) -- expiry 15 at t=0
        now = 2
        assert.is_true(guard:mark("g")) -- would be 2+5=7 < 15: the later one wins
        now = 10
        assert.is_true(guard:is_suppressed("g"))
        now = 15
        assert.is_false(guard:is_suppressed("g"))

        -- the other direction: a later mark CAN extend an existing one
        assert.is_true(guard:mark("h")) -- expiry 15+1=16 at t=15
        now = 16
        assert.is_true(guard:mark("h", 10)) -- 16+5+10=31 > 16: extended
        now = 20
        assert.is_true(guard:is_suppressed("h"))
        now = 31
        assert.is_false(guard:is_suppressed("h"))
    end)

    it("clears a mark and never errors on an absent guid", function()
        local guard = assert(suppress.new({ clock = clock }))
        guard:mark("g")
        assert.is_true(guard:is_suppressed("g"))
        guard:clear("g")
        assert.is_false(guard:is_suppressed("g"))
        guard:clear("g") -- already gone: no error
        guard:clear("never-marked")
        assert.equal(0, guard:active())
    end)

    it("counts active marks and drops expired ones", function()
        local guard = assert(suppress.new({ clock = clock }))
        guard:mark("g1") -- expiry 1
        now = 0.5
        guard:mark("g2", 10) -- expiry 11.5
        assert.equal(2, guard:active())
        now = 1.5 -- g1 expired (1 < 1.5), g2 still up
        assert.equal(1, guard:active())
        assert.is_false(guard:is_suppressed("g1"))
        assert.is_true(guard:is_suppressed("g2"))
        now = 100
        assert.equal(0, guard:active())
    end)

    it("run() marks the guid, returns fn's results and keeps the mark", function()
        local guard = assert(suppress.new({ clock = clock }))
        local seen_suppressed
        local ok, a, b = guard:run("g", function()
            seen_suppressed = guard:is_suppressed("g")
            return "x", "y"
        end)
        assert.is_true(ok)
        assert.equal("x", a)
        assert.equal("y", b)
        assert.is_true(seen_suppressed) -- marked BEFORE fn ran
        -- the mark stays after fn returns: the event may arrive later
        assert.is_true(guard:is_suppressed("g"))

        -- extra_seconds passes through to mark()
        local ok2 = guard:run("h", function() end, 5)
        assert.is_true(ok2)
        now = 5
        assert.is_true(guard:is_suppressed("h")) -- expiry 0+1+5=6
    end)

    it("run() returns false + error when fn raises, and the mark remains", function()
        local guard = assert(suppress.new({ clock = clock }))
        local ok, err = guard:run("g", function() error("boom", 0) end)
        assert.is_false(ok)
        assert.equal("boom", err)
        assert.is_true(guard:is_suppressed("g"))
    end)

    it("run() rejects a bad guid or duration without calling fn", function()
        local guard = assert(suppress.new({ clock = clock }))
        local called = false
        local function body() called = true end
        local ok, err = guard:run("bad guid!", body)
        assert.is_nil(ok)
        assert.equal("bad guid", err)
        ok, err = guard:run("g", body, 99)
        assert.is_nil(ok)
        assert.equal("bad duration", err)
        assert.is_false(called)
        assert.equal(0, guard:active())
    end)
end)
