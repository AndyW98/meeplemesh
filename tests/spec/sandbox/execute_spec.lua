-- sdk/sandbox/execute: generic actions as physical moves, revert snapshots
-- and partial-failure rollback (issue #16). Mocked: the fake table fixture's
-- execution api (tests/fixtures/fake_table.lua t.exec) and a hand-driven
-- clock for the suppression guard; no TTS.
local fake_table = require("tests.fixtures.fake_table")
local reader = require("sdk.sandbox.reader")
local observe = require("sdk.sandbox.observe")
local actions = require("sdk.sandbox.actions")
local execute = require("sdk.sandbox.execute")
local suppress = require("sdk.board.suppress")

describe("sdk/sandbox/execute", function()
    local t, handles, guard, now

    local function H(guid) return (assert(handles:handle(guid), "no handle for " .. guid)) end

    local function plan_of(seat, params)
        local records = reader.read(t.api)
        handles:sync(records, function(r) return observe.is_public(r, t.private_areas) end)
        local ctx = actions.context({ records = records, handles = handles, zones = t.exec.zones(),
            private_areas = t.private_areas, button_allowed = function() return true end })
        return assert(actions.check(seat, params, ctx))
    end

    local function run(seat, params)
        return execute.perform(plan_of(seat, params), { exec = t.exec, guard = guard, seat = seat })
    end

    local function spec(guid) return t.get(guid)._spec end
    local function in_hand(color, guid)
        for _, g in ipairs(t.hands[color] or {}) do if g == guid then return true end end
        return false
    end

    before_each(function()
        require("tts").install()
        t = fake_table.new()
        handles = assert(require("sdk.sandbox.handles").new())
        now = 0
        guard = assert(suppress.new({ clock = function() return now end }))
        plan_of("Red", { verb = "pass" }) -- bind handles
    end)
    after_each(function() require("tts").uninstall() end)

    it("move: objects go to the area, spread out, inside the suppression guard", function()
        local entries = assert(run("Red", { verb = "move", objects = { H("w00001"), H("w00002") }, target = "Region 2" }))
        assert.same({ "Region 2" }, spec("w00001").zones)
        assert.same({ "Region 2" }, spec("w00002").zones)
        assert.are_not.equal(spec("w00001").position.x, spec("w00002").position.x)
        assert.is_true(guard:is_suppressed("w00001"))
        assert.is_true(guard:is_suppressed("w00002"))
        assert.equal(2, #entries)
        assert.same({ x = 1.23, y = 2.5, z = -7.89 }, entries[1].position)
    end)

    it("move onto and next to an object", function()
        spec("b00001").position = { x = 10, y = 1, z = 0 }
        run("Red", { verb = "move", objects = { H("w00003") }, target = H("b00001") })
        assert.same({ x = 10, y = 2, z = 0 }, spec("w00003").position)
        run("Red", { verb = "move", objects = { H("w00001") }, target = H("b00001"), placement = "near" })
        assert.same({ x = 12.5, y = 1.5, z = 0 }, spec("w00001").position)
    end)

    it("flip turns the object over; rotate turns it about the vertical axis", function()
        run("Red", { verb = "flip", objects = { H("w00001") } })
        assert.is_true(spec("w00001").face_down)
        run("Red", { verb = "rotate", objects = { H("w00003") }, degrees = -90 })
        assert.equal(90, spec("w00003").rotation.y)
    end)

    it("draw moves cards from the deck into the seat's hand, by GUID", function()
        local entries = assert(run("Red", { verb = "draw", source = H("d00001"), count = 2 }))
        assert.equal(2, #entries)
        assert.equal(1, t.get("d00001").getQuantity())
        for _, e in ipairs(entries) do
            assert.equal("d00001", e.created_from)
            assert.is_true(in_hand("Red", e.guid))
            assert.is_true(guard:is_suppressed(e.guid))
        end
        assert.is_true(guard:is_suppressed("d00001"))
    end)

    it("play puts a hand card on the table, face up or face down", function()
        run("Red", { verb = "play", objects = { H("h00002") }, target = "Region 1", face_down = true })
        assert.is_false(in_hand("Red", "h00002"))
        assert.same({ "Region 1" }, spec("h00002").zones)
        assert.is_true(spec("h00002").face_down)
    end)

    it("take into the hand or onto an area; put into a container", function()
        local e = assert(run("Red", { verb = "take", source = H("g00001"), target = "Region 1" }))
        assert.same({ "Region 1" }, spec(e[1].guid).zones)
        assert.equal(0, t.get("g00001").getQuantity())
        e = assert(run("Red", { verb = "put", objects = { H("w00003") }, target = H("g00001") }))
        assert.is_nil(t.get("w00003"))
        assert.equal(1, t.get("g00001").getQuantity())
        assert.equal("g00001", e[1].inserted_into)
    end)

    it("press calls the button by its index for the seat", function()
        local e = assert(run("Red", { verb = "press", target = H("t00001"), button = "-1" }))
        assert.same({ { guid = "t00001", index = 1, seat = "Red" } }, t.presses)
        assert.same({ { pressed = "t00001" } }, e)
    end)

    it("pass, end_turn and ask change nothing on the table", function()
        for _, v in ipairs({ "pass", "end_turn" }) do
            local e, info = run("Red", { verb = v })
            assert.same({}, e)
            assert.equal(0, info.count)
        end
        assert.same({}, (run("Red", { verb = "ask", question = "?" })))
        assert.equal(0, guard:active())
    end)

    describe("revert", function()
        it("restores positions, rotations and hands", function()
            local e = run("Red", { verb = "move", objects = { H("w00001"), H("w00002") }, target = "Region 2" })
            local report = execute.revert(e, { exec = t.exec, guard = guard })
            assert.same({ restored = 2, failed = 0, total = 2 }, report)
            assert.same({ x = 1.23, y = 2.5, z = -7.89 }, spec("w00001").position)
            e = run("Red", { verb = "play", objects = { H("h00002") }, target = "Region 1" })
            execute.revert(e, { exec = t.exec, guard = guard })
            assert.is_true(in_hand("Red", "h00002"))
            e = run("Red", { verb = "flip", objects = { H("w00003") } })
            execute.revert(e, { exec = t.exec, guard = guard })
            assert.is_false(spec("w00003").face_down)
        end)

        it("puts drawn cards back into the deck and takes put objects back out", function()
            local e = run("Red", { verb = "draw", source = H("d00001"), count = 2 })
            assert.same({ restored = 2, failed = 0, total = 2 }, execute.revert(e, { exec = t.exec, guard = guard }))
            assert.equal(3, t.get("d00001").getQuantity())
            assert.equal(2, #t.hands.Red)
            e = run("Red", { verb = "put", objects = { H("h00002") }, target = H("g00001") })
            execute.revert(e, { exec = t.exec, guard = guard })
            assert.is_true(in_hand("Red", "h00002"))
            assert.equal(1, t.get("g00001").getQuantity())
        end)

        it("cannot undo a button press or a take without a GUID, and says so", function()
            assert.same({ restored = 0, failed = 1, total = 1 },
                execute.revert({ { pressed = "t00001" } }, { exec = t.exec, guard = guard }))
            assert.same({ restored = 0, failed = 1, total = 1 },
                execute.revert({ { created_from = "d00001" } }, { exec = t.exec, guard = guard }))
        end)
    end)

    describe("fault injection (partial actions)", function()
        it("a failing second step rolls the first back and fails the whole action", function()
            t.fail_on("set_transform", "w00002")
            local e, why = run("Red", { verb = "move", objects = { H("w00001"), H("w00002") }, target = "Region 2" })
            assert.is_nil(e)
            assert.is_truthy(string.find(why, "step 2", 1, true))
            assert.same({ x = 1.23, y = 2.5, z = -7.89 }, spec("w00001").position)
        end)

        it("a draw that fails half-way returns the drawn cards", function()
            local calls = 0
            local take = t.exec.take
            t.exec.take = function(...)
                calls = calls + 1
                if calls == 2 then return nil, "jammed" end
                return take(...)
            end
            local e, why = run("Red", { verb = "draw", source = H("d00001"), count = 2 })
            assert.is_nil(e)
            assert.is_truthy(string.find(why, "jammed", 1, true))
            assert.equal(3, t.get("d00001").getQuantity())
            assert.equal(2, #t.hands.Red)
        end)

        it("a raising put, take or press fails cleanly", function()
            t.fail_on("put", "w00001")
            assert.is_nil((run("Red", { verb = "put", objects = { H("w00001") }, target = H("g00001") })))
            assert.is_not_nil(t.get("w00001"))
            t.fail_on("take", "g00001")
            assert.is_nil((run("Red", { verb = "take", source = H("g00001") })))
            t.fail_on("press", "t00001")
            assert.is_nil((run("Red", { verb = "press", target = H("t00001"), button = 0 })))
            assert.same({}, t.presses)
        end)

        it("an object without a position cannot be moved", function()
            local p = plan_of("Red", { verb = "move", objects = { H("w00001") }, target = H("w00002") })
            p.target.position = nil
            local e, why = execute.perform(p, { exec = t.exec, guard = guard, seat = "Red" })
            assert.is_nil(e)
            assert.is_truthy(string.find(why, "no position", 1, true))
        end)

        it("revert survives a raising exec call and counts it as failed", function()
            local e = run("Red", { verb = "move", objects = { H("w00001") }, target = "Region 2" })
            t.fail_on("set_transform", "w00001")
            assert.same({ restored = 0, failed = 1, total = 1 }, execute.revert(e, { exec = t.exec, guard = guard }))
        end)
    end)

    describe("live_exec (MOCK TTS globals)", function()
        it("calls the documented transform functions through getObjectFromGUID", function()
            local calls = {}
            -- MOCK: one TTS object with the transform methods.
            local o = {
                setPositionSmooth = function(p) calls[#calls + 1] = { "pos", p } end,
                setRotationSmooth = function(r) calls[#calls + 1] = { "rot", r } end,
                getButtons = function() return { { index = 0, click_function = "fn", function_owner = nil } } end,
            }
            local called
            _G.getObjectFromGUID = function(g) return g == "a1" and o or nil end
            _G.Global = { call = function(name, params) called = { name, params[2] } end }
            local exec = execute.live_exec()
            assert.is_true(exec.set_transform("a1", { x = 1, y = 2, z = 3 }, { x = 0, y = 90, z = 0 }))
            assert.same({ { "pos", { x = 1, y = 2, z = 3 } }, { "rot", { x = 0, y = 90, z = 0 } } }, calls)
            assert.is_nil((exec.set_transform("zz", { x = 1, y = 2, z = 3 })))
            assert.is_true(exec.press("a1", 0, "Red"))
            assert.same({ "fn", "Red" }, called)
            assert.is_nil((exec.press("a1", 3, "Red")))
            _G.getObjectFromGUID, _G.Global = nil, nil
        end)

        it("presses only through function_owner.call, never a getVar route (#89)", function()
            -- MOCK: getVar raises, as it did in MoonSharp after running part of the
            -- mod's function; any use of it fails this test.
            local owner_calls = {}
            local owner = {
                call = function(name, params) owner_calls[#owner_calls + 1] = { name, params } end,
                getVar = function() error("getVar must not be used") end,
            }
            local o = { getButtons = function()
                return { { index = 0, click_function = "pick", function_owner = owner } } end }
            _G.getObjectFromGUID = function() return o end
            _G.Global = { getVar = function() error("getVar must not be used") end,
                call = function() error("the button's own owner must be used") end }
            local exec = execute.live_exec()
            assert.is_true(exec.press("a1", 0, "Red"))
            assert.equal(1, #owner_calls)
            assert.equal("pick", owner_calls[1][1])
            assert.equal(o, owner_calls[1][2][1])
            _G.getObjectFromGUID, _G.Global = nil, nil
        end)
    end)
end)
