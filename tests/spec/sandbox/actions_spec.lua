-- sdk/sandbox/actions: the generic action schema and its structural checks
-- (issue #16). Mocked: the fake table fixture (tests/fixtures/fake_table.lua),
-- no TTS. Checks are structural only: no game rule is involved anywhere.
local fake_table = require("tests.fixtures.fake_table")
local reader = require("sdk.sandbox.reader")
local observe = require("sdk.sandbox.observe")
local actions = require("sdk.sandbox.actions")
local schema = require("sdk.providers.schema")

describe("sdk/sandbox/actions", function()
    local t, handles, ctx, allowed

    local function H(guid) return (assert(handles:handle(guid), "no handle for " .. guid)) end

    local function build()
        local records = reader.read(t.api)
        handles:sync(records, function(r) return observe.is_public(r, t.private_areas) end)
        ctx = actions.context({ records = records, handles = handles, zones = t.exec.zones(),
            private_areas = t.private_areas, button_allowed = function(info) return allowed(info) end })
    end

    before_each(function()
        require("tts").install()
        t = fake_table.new()
        handles = assert(require("sdk.sandbox.handles").new())
        allowed = function() return false end
        build()
    end)
    after_each(function() require("tts").uninstall() end)

    local function ok(seat, params)
        local plan, why = actions.check(seat, params, ctx)
        assert.is_table(plan, tostring(why))
        return plan
    end
    local function bad(seat, params, pattern)
        local plan, why = actions.check(seat, params, ctx)
        assert.is_nil(plan)
        assert.is_string(why)
        if pattern then assert.is_truthy(string.find(why, pattern, 1, true), why) end
        return why
    end

    describe("schema", function()
        it("is a flat object within the supported JSON Schema subset", function()
            assert.equal("object", actions.SCHEMA.type)
            assert.is_false(actions.SCHEMA.additionalProperties)
            assert.same({ "verb" }, actions.SCHEMA.required)
            for _, v in ipairs(actions.VERBS) do
                assert.is_true(schema.validate(actions.SCHEMA, { verb = v }))
            end
            assert.is_false((schema.validate(actions.SCHEMA, { verb = "cast_spell" })))
            assert.is_false((schema.validate(actions.SCHEMA, { verb = "move", lua = "os.exit()" })))
            assert.is_false((schema.validate(actions.SCHEMA, { verb = "draw", count = 11 })))
            assert.is_false((schema.validate(actions.SCHEMA, { verb = "move", objects = {} })))
        end)

        it("has no game words in the verbs or the prompt help", function()
            local help = actions.system_prompt()
            assert.is_truthy(string.find(help, "ask", 1, true))
            for _, word in ipairs({ "chess", "tic", "Root", "faction", "victory point" }) do
                assert.is_nil(string.find(help, word, 1, true))
            end
        end)
    end)

    describe("every verb", function()
        it("move: objects to an area, onto or next to an object", function()
            local p = ok("Red", { verb = "move", objects = { H("w00001"), H("w00002") }, target = "Region 2" })
            assert.equal("area", p.target.kind)
            assert.same({ x = 10, y = 1, z = 0 }, p.target.position)
            assert.equal(2, #p.objects)
            p = ok("Red", { verb = "move", objects = { H("w00003") }, target = H("b00001"), placement = "near" })
            assert.equal("object", p.target.kind)
            assert.equal("b00001", p.target.guid)
            assert.equal("near", p.placement)
            assert.equal("on", ok("Red", { verb = "move", objects = { H("w00003") }, target = H("b00001") }).placement)
        end)

        it("move: a face-down card by its name-free handle, and the seat's own private area", function()
            local fd = handles:opaque("c00002")
            ok("Red", { verb = "move", objects = { fd }, target = "Region 1" })
            ok("Red", { verb = "move", objects = { H("w00001") }, target = "Red Reserve" })
        end)

        it("flip and rotate", function()
            ok("Red", { verb = "flip", objects = { H("w00001") } })
            local p = ok("Red", { verb = "rotate", objects = { H("w00001") }, degrees = 90 })
            assert.equal(90, p.degrees)
            bad("Red", { verb = "rotate", objects = { H("w00001") } }, "degrees")
            bad("Red", { verb = "rotate", objects = { H("w00001") }, degrees = 0 }, "degrees")
            bad("Red", { verb = "flip", objects = { H("h00002") } }, "in your hand")
        end)

        it("draw: from a deck into the seat's own hand, count sane", function()
            local p = ok("Red", { verb = "draw", source = H("d00001"), count = 2 })
            assert.equal(2, p.count)
            assert.equal("hand", p.target.kind)
            assert.equal(1, ok("Red", { verb = "draw", source = H("d00001") }).count)
            bad("Red", { verb = "draw", source = H("d00001"), count = 4 }, "holds only 3")
            bad("Red", { verb = "draw", source = H("w00001") }, "not a deck")
            bad("Red", { verb = "draw" }, "source")
        end)

        it("play: only a card in the seat's own hand", function()
            local p = ok("Red", { verb = "play", objects = { H("h00002") }, target = "Region 1", face_down = true })
            assert.is_true(p.face_down)
            bad("Red", { verb = "play", objects = { H("w00001") }, target = "Region 1" }, "not in your hand")
            bad("Red", { verb = "play", objects = { H("h00002") } }, "target")
        end)

        it("take and put: containers only", function()
            local p = ok("Red", { verb = "take", source = H("g00001") })
            assert.equal("hand", p.target.kind)
            p = ok("Red", { verb = "take", source = H("g00001"), target = "Region 1" })
            assert.equal("area", p.target.kind)
            bad("Red", { verb = "take", source = H("g00001"), count = 2 }, "holds only 1")
            p = ok("Red", { verb = "put", objects = { H("w00001") }, target = H("g00001") })
            assert.equal("g00001", p.target.guid)
            bad("Red", { verb = "put", objects = { H("w00001") }, target = H("b00001") }, "not a deck")
            bad("Red", { verb = "put", objects = { H("g00001") }, target = H("g00001") })
            bad("Red", { verb = "put", objects = { H("w00001") } }, "target")
        end)

        it("press: a blank button by #number, tooltip or function name; direct only when allowed so (#89, #90)",
            function()
            t.add({ guid = "f00001", type = "Board", name = "Faction Board", buttons = {
                { tooltip = "Choose Alpha", click_function = "pickAlpha" },
                { click_function = "pickBeta" },
                { click_function = "pickBeta" },
                { label = "Done" },
            } })
            build()
            local seen = {}
            allowed = function(info)
                seen[#seen + 1] = info
                return info.index == 3 and "direct" or true
            end
            local p = ok("Red", { verb = "press", target = H("f00001"), button = "Choose Alpha" })
            assert.same({ index = 0, tooltip = "Choose Alpha", click_function = "pickAlpha", direct = false }, p.button)
            assert.same({ seat = "Red", guid = "f00001", handle = H("f00001"), index = 0, tooltip = "Choose Alpha",
                click_function = "pickAlpha" }, seen[1])
            assert.equal(0, ok("Red", { verb = "press", target = H("f00001"), button = "pickAlpha" }).button.index)
            assert.equal(1, ok("Red", { verb = "press", target = H("f00001"), button = "#1" }).button.index)
            assert.equal(2, ok("Red", { verb = "press", target = H("f00001"), button = 2 }).button.index)
            bad("Red", { verb = "press", target = H("f00001"), button = "pickBeta" }, "several buttons")
            bad("Red", { verb = "press", target = H("f00001"), button = "#9" }, "no button 9")
            bad("Red", { verb = "press", target = H("f00001"), button = "" }, "button")
            assert.is_true(ok("Red", { verb = "press", target = H("f00001"), button = "Done" }).button.direct)
            allowed = function() return "yes" end -- anything but true / "direct" / "handoff" is a no
            bad("Red", { verb = "press", target = H("f00001"), button = 0 }, "not allowed")
        end)

        it("press: only a button the host allowed, by label or index", function()
            bad("Red", { verb = "press", target = H("t00001"), button = "+1" }, "not allowed")
            local seen
            allowed = function(info) seen = info return info.label == "+1" end
            local p = ok("Red", { verb = "press", target = H("t00001"), button = "+1" })
            assert.same({ index = 0, label = "+1", direct = false }, p.button)
            assert.same({ seat = "Red", guid = "t00001", handle = H("t00001"), index = 0, label = "+1" }, seen)
            ok("Red", { verb = "press", target = H("t00001"), button = 0 })
            bad("Red", { verb = "press", target = H("t00001"), button = 1 }, "not allowed")
            bad("Red", { verb = "press", target = H("t00001"), button = 5 }, "no button")
            bad("Red", { verb = "press", target = H("t00001"), button = "x" }, "no button")
            bad("Red", { verb = "press", target = H("t00001") }, "button")
            allowed = function() error("host hook failed") end
            bad("Red", { verb = "press", target = H("t00001"), button = 0 }, "not allowed")
        end)

        it("pass, end_turn and ask", function()
            ok("Red", { verb = "pass" })
            ok("Red", { verb = "end_turn" })
            local p = ok("Red", { verb = "ask", question = "Which area is the start?" })
            assert.equal("host", p.to)
            assert.equal("players", ok("Red", { verb = "ask", question = "Ready?", to = "players" }).to)
            bad("Red", { verb = "ask" }, "question")
            bad("Red", { verb = "ask", question = "   " }, "question")
        end)
    end)

    describe("structural checks", function()
        it("an unknown handle and another seat's hand card get the same answer", function()
            local a = bad("Red", { verb = "move", objects = { "nothing_99" }, target = "Region 1" })
            local b = bad("Red", { verb = "move", objects = { H("h00003") }, target = "Region 1" })
            assert.equal(string.gsub(a, "nothing_99", "X"), (string.gsub(b, H("h00003"), "X")))
        end)

        it("objects in a hidden zone or another seat's private area cannot be used or targeted", function()
            local vault = assert(handles:opaque("v00001"))
            bad("Red", { verb = "flip", objects = { vault } }, "unknown handle")
            bad("Red", { verb = "move", objects = { H("s00001") }, target = "Region 1" }, "unknown handle")
            bad("Red", { verb = "move", objects = { H("w00001") }, target = vault }, "unknown target")
            bad("Red", { verb = "move", objects = { H("w00001") }, target = "Blue Vault" }, "unknown target")
            -- Blue sees its own private area.
            ok("Blue", { verb = "move", objects = { H("s00001") }, target = "Region 1" })
        end)

        it("an object held by another player cannot be moved; the holder can", function()
            bad("Red", { verb = "flip", objects = { H("x00001") } }, "held by another player")
            ok("Blue", { verb = "flip", objects = { H("x00001") } })
        end)

        it("targets must exist, and an object cannot target itself or a hand card", function()
            bad("Red", { verb = "move", objects = { H("w00001") }, target = "Nowhere" }, "unknown target")
            bad("Red", { verb = "move", objects = { H("w00001") }, target = H("w00001") }, "own target")
            bad("Red", { verb = "move", objects = { H("w00001") }, target = H("h00002") }, "in a hand")
            bad("Red", { verb = "move", objects = { H("w00001") } }, "target")
        end)

        it("rejects duplicates, too many objects and malformed data without echoing it", function()
            bad("Red", { verb = "flip", objects = { H("w00001"), H("w00001") } }, "twice")
            local many = {}
            for i = 1, 11 do many[i] = "x" .. i end
            bad("Red", { verb = "flip", objects = many }, "action schema")
            bad("Red", nil, "action schema")
            bad("Red", "move", "action schema")
            bad("Red", { verb = "move", objects = "soldier" }, "action schema")
            bad("Red", { verb = "draw", source = H("d00001"), count = 1.5 }, "action schema")
            bad("", { verb = "pass" }, "seat")
            local long = string.rep("z", 500)
            local why = bad("Red", { verb = "move", objects = { H("w00001") }, target = string.rep("q", 100) })
            assert.is_true(#why < 300)
            assert.is_nil(string.find(bad("Red", { verb = "move", target = long }), long, 1, true))
        end)

        it("an object that left the table since the read is unknown", function()
            local h = H("w00003")
            t.remove("w00003")
            build()
            bad("Red", { verb = "flip", objects = { h } }, "unknown handle")
        end)
    end)
end)

describe("sdk.sandbox.actions say/note and off-turn replies (#93, #18, #19)", function()
    local ctx = actions.context({ records = {}, seats = { "Red", "Blue", "Green" } })

    it("checks say: everyone by default, or one seat at the table, never itself", function()
        local plan = assert(actions.check("Red", { verb = "say", message = "hello" }, ctx))
        assert.equal("all", plan.to)
        plan = assert(actions.check("Red", { verb = "say", message = "deal?", to = "blue" }, ctx))
        assert.equal("Blue", plan.to)
        assert.matches("a seat colour", select(2, actions.check("Red", { verb = "say", message = "x", to = "Pink" }, ctx)))
        assert.matches("yourself", select(2, actions.check("Red", { verb = "say", message = "x", to = "Red" }, ctx)))
        assert.matches("message", select(2, actions.check("Red", { verb = "say", message = "  " }, ctx)))
        assert.is_nil(actions.check("Red", { verb = "say", message = string.rep("x", actions.MAX_MESSAGE + 1) }, ctx))
    end)

    it("checks note and ask's own recipients", function()
        local plan = assert(actions.check("Red", { verb = "note", note = "Blue owes me", keep = true }, ctx))
        assert.is_true(plan.keep)
        assert.matches("note", select(2, actions.check("Red", { verb = "note" }, ctx)))
        assert.matches("host", select(2, actions.check("Red", { verb = "ask", question = "?", to = "Blue" }, ctx)))
    end)

    it("off the seat's turn accepts only say, note and pass (structural, not a rule)", function()
        local reply = actions.context({ records = {}, seats = { "Red", "Blue" }, reaction = true })
        assert.truthy(actions.check("Red", { verb = "say", message = "ok" }, reply))
        assert.truthy(actions.check("Red", { verb = "note", note = "ok" }, reply))
        assert.truthy(actions.check("Red", { verb = "pass" }, reply))
        for _, verb in ipairs({ "end_turn", "ask", "move", "draw" }) do
            local plan, why = actions.check("Red", { verb = verb, question = "?" }, reply)
            assert.is_nil(plan)
            assert.matches("not your turn", why)
        end
    end)
end)
