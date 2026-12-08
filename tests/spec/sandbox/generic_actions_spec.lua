-- Generic AI actions end to end (issue #16): the sandbox adapter through the
-- agent queue, with fault injection in the #12 style (scripted bad, partial
-- and malformed replies), the ask flow, objections through the real
-- sdk/board/adjudicate queue, save/restore, and privacy sinks. Mocked: TTS
-- stubs, the mock transport, the fake table fixture and its execution api.
-- Nothing here has run in TTS.
local h = require("tests.spec.agents.helpers")
local ph = require("tests.spec.providers.helpers")
local fake_table = require("tests.fixtures.fake_table")
local actions = require("sdk.sandbox.actions")
local sandbox = require("sdk.sandbox.adapter")

describe("generic AI actions through the agent queue (#16)", function()
    local w, t, adapter, state, adj, announced, questions, now

    local function H(guid) return (assert(adapter.handles:handle(guid), "no handle for " .. guid)) end
    local function spec(guid) return t.get(guid)._spec end
    local function contains(s, needle) return string.find(s, needle, 1, true) ~= nil end

    local function make_adapter(extra)
        local options = {
            api = t.api, exec = t.exec, private_areas = t.private_areas,
            guard = assert(require("sdk.board.suppress").new({ clock = function() return now end })),
            event_log = state:log(),
            on_announce = function(text, info) announced[#announced + 1] = { text = text, info = info } end,
            on_question = function(q) questions[#questions + 1] = q end,
        }
        for k, v in pairs(extra or {}) do options[k] = v end
        return assert(sandbox.new(options))
    end

    local function setup(extra, seat_config)
        w = h.world({ no_seats = true })
        t = fake_table.new()
        now = 0
        state = assert(require("sdk.state.state").new())
        announced, questions = {}, {}
        adapter = make_adapter(extra)
        local hooks = adapter.dispute_hooks()
        adj = assert(require("sdk.board.adjudicate").new({ state = state, adapter = hooks.adapter,
            on_revert = hooks.on_revert }))
        adapter.set_adjudicator(adj)
        local agent_log = require("sdk.agents.log")
        w.log = agent_log.new({ clock = function() return w.env.wait.now end,
            sink = agent_log.color_sink(function(seat) return seat end) })
        w.queue = require("sdk.agents.queue").new({
            adapter = adapter,
            revision = state:counter(),
            log = w.log,
            clock = function() return w.env.wait.now end,
            on_event = function(e) w.events[#w.events + 1] = e end,
        })
        for _, seat in ipairs({ "Red", "Blue" }) do
            local config = { provider = w.provider, schema = actions.SCHEMA, color = seat, timeout_s = 30,
                system_prompt = actions.system_prompt() }
            for k, v in pairs(seat_config or {}) do config[k] = v end
            assert(w.queue:add_seat(seat, config))
        end
        adapter.observe("Red") -- bind handles as the model would see them
    end

    after_each(function() h.teardown(w) end)

    describe("happy path", function()
        before_each(function() setup() end)

        it("a model move is carried out, recorded, announced and suppressed", function()
            w.mock:queue(h.action_reply({ verb = "move", objects = { H("w00001") }, target = "Region 2" }))
            w.queue:enqueue({ seat = "Red", kind = "turn" })
            assert.equal(1, #w.events_of("applied"))
            assert.same({ "Region 2" }, spec("w00001").zones)
            assert.equal(1, state:revision())
            assert.is_true(adapter.guard:is_suppressed("w00001"))
            assert.equal("Red moved Soldier (" .. H("w00001") .. ") to Region 2.", announced[1].text)
            assert.same({ move_id = "m1", seat = "Red", verb = "move", audience = "all" }, announced[1].info)
            local entry = state:log():entries()[1]
            assert.equal("ai_move", entry.type)
            assert.equal("Red", entry.actor)
            assert.equal("move", entry.action)
            assert.same({ { id = "m1", seat = "Red", verb = "move", text = announced[1].text, state = "done" } },
                adapter.recent_moves())
        end)

        it("the prompt lists the generic action set and the action schema", function()
            w.mock:queue(h.action_reply({ verb = "pass" }))
            w.queue:enqueue({ seat = "Red", kind = "turn" })
            local body = w.request_body(1)
            assert.is_truthy(contains(body.messages[1].content, "press a button the host allows"))
            assert.same(actions.VERBS, body.tools[1]["function"].parameters.properties.verb.enum)
            assert.equal("Red passes.", announced[1].text)
        end)

        it("drawing announces the deck and count, never the cards", function()
            w.mock:queue(h.action_reply({ verb = "draw", source = H("d00001"), count = 2 }))
            w.queue:enqueue({ seat = "Red", kind = "turn" })
            assert.equal("Red drew 2 cards from Shared Deck (" .. H("d00001") .. ").", announced[1].text)
            assert.equal(4, #t.hands.Red)
            for _, s in ipairs(t.secrets.deck) do assert.is_false(contains(announced[1].text, s)) end
        end)

        it("playing a hand card does not name it", function()
            w.mock:queue(h.action_reply({ verb = "play", objects = { H("h00002") }, target = "Region 1" }))
            w.queue:enqueue({ seat = "Red", kind = "turn" })
            assert.equal("Red played a card from its hand to Region 1.", announced[1].text)
        end)

        it("a human decision goes through the same structural checks", function()
            local id = w.queue:enqueue({ seat = "Red", kind = "turn" }) -- the mock has no reply queued
            w.queue:cancel(id)
            local id2 = assert(w.queue:enqueue({ seat = "Blue", kind = "turn" }))
            w.queue:pause()
            local ok1, why1, detail = w.queue:submit_human(id2, { verb = "flip", objects = { H("h00002") } })
            assert.same({ false, "invalid" }, { ok1, why1 })
            assert.is_truthy(contains(detail, "unknown handle")) -- Red's hand card, seen from Blue
            local ok = w.queue:submit_human(id2, { verb = "flip", objects = { H("w00003") } })
            assert.is_true(ok)
            assert.is_true(spec("w00003").face_down)
        end)
    end)

    describe("fault injection (#12 approach: scripted bad replies)", function()
        before_each(function() setup() end)

        it("malformed JSON and schema violations go back to the model with feedback", function()
            w.mock:queue(ph.tool_reply('{"verb": "mo'),
                h.action_reply({ verb = "teleport", objects = { H("w00001") } }),
                h.action_reply({ verb = "flip", objects = { H("w00001") } }))
            w.queue:enqueue({ seat = "Red", kind = "turn" })
            assert.equal(3, w.mock:count())
            assert.is_truthy(contains(w.prompt(2), "rejected"))
            assert.is_truthy(contains(w.prompt(3), "rejected"))
            assert.equal(1, #w.events_of("applied"))
            assert.is_true(spec("w00001").face_down)
        end)

        it("structurally broken actions get feedback that never confirms a hidden object", function()
            w.mock:queue(h.action_reply({ verb = "move", objects = { "soldier_999" }, target = "Region 1" }),
                h.action_reply({ verb = "move", objects = { H("h00003") }, target = "Region 1" }),
                h.action_reply({ verb = "move", objects = { H("w00001") } }))
            local id = w.queue:enqueue({ seat = "Red", kind = "turn" })
            assert.equal(3, w.mock:count())
            local function feedback(i)
                local msgs = w.request_body(i).messages
                return msgs[#msgs].content
            end
            assert.is_truthy(contains(feedback(2), "unknown handle soldier_999"))
            -- Another seat's hand card: word for word the same answer as a made-up handle.
            assert.equal((string.gsub(feedback(2), "soldier_999", "X")),
                (string.gsub(feedback(3), H("h00003"), "X")))
            -- Third failure exhausts the retries: a human decides, nothing moved.
            assert.equal("awaiting_human", w.queue:decision_state(id))
            assert.equal("invalid_exhausted", w.events_of("awaiting_human")[1].reason)
            assert.equal(0, state:revision())
            assert.equal(0, #announced)
        end)

        it("a partial action (second object fails) rolls back and waits for the host", function()
            t.fail_on("set_transform", "w00002")
            w.mock:queue(h.action_reply({ verb = "move", objects = { H("w00001"), H("w00002") }, target = "Region 2" }))
            local id = w.queue:enqueue({ seat = "Red", kind = "turn" })
            assert.equal("awaiting_human", w.queue:decision_state(id))
            assert.equal("apply_failed", w.events_of("awaiting_human")[1].reason)
            assert.same({ x = 1.23, y = 2.5, z = -7.89 }, spec("w00001").position)
            assert.is_false(contains(table.concat(spec("w00001").zones or {}, ","), "Region 2"))
            assert.equal(0, state:revision())
            assert.equal(0, #announced)
            assert.is_truthy(contains(adapter.last_error(), "step 2"))
        end)

        it("an object that vanished between check and apply fails cleanly", function()
            local handle = H("w00003")
            adapter.validate("Red", { params = { verb = "flip", objects = { handle } } })
            t.remove("w00003")
            assert.same({ false }, { (adapter.apply({ actor = "Red", params = { verb = "flip", objects = { handle } } })) })
            assert.is_false((adapter.apply("junk")))
        end)

        it("without an exec api only pass, end_turn and ask can be applied", function()
            local a = assert(sandbox.new({ api = t.api }))
            a.observe("Red")
            assert.is_true(a.apply({ actor = "Red", params = { verb = "pass" } }))
            assert.same({ false, sandbox.NO_EXEC },
                { a.apply({ actor = "Red", params = { verb = "flip", objects = { a.handles:handle("w00001") } } }) })
        end)
    end)

    describe("buttons", function()
        it("only host-allowed buttons can be pressed; a direct one is pressed by MeepleMesh", function()
            setup()
            w.mock:queue(h.action_reply({ verb = "press", target = H("t00001"), button = "+1" }),
                h.action_reply({ verb = "pass" }))
            w.queue:enqueue({ seat = "Red", kind = "turn" })
            assert.is_truthy(contains(w.prompt(2), "not allowed"))
            assert.same({}, t.presses)
            -- #89: direct only when the host says so (the default is a hand-off, below)
            assert.is_true(adapter.allow_button("t00001", "+1", "direct"))
            w.mock:queue(h.action_reply({ verb = "press", target = H("t00001"), button = "+1" }))
            w.queue:enqueue({ seat = "Red", kind = "turn" })
            assert.same({ { guid = "t00001", index = 0, seat = "Red" } }, t.presses)
            assert.equal("Red pressed the \"+1\" button on Score Track (" .. H("t00001") .. ").", announced[2].text)
            assert.same({ { guid = "t00001", button = "+1", direct = true } }, adapter.allowed_buttons())
            assert.equal("direct", adapter.button_mode("t00001", "+1"))
            adapter.disallow_button("t00001", "+1")
            assert.same({}, adapter.allowed_buttons())
            assert.is_nil((adapter.allow_button("bad guid!", 0)))
            assert.is_nil((adapter.allow_button("t00001", 1.5)))
        end)

        it("accepts a host function or a set from the options and follows a state change", function()
            setup({ allowed_buttons = { t00001 = { [1] = true } } })
            assert.is_true(adapter.validate("Red", { params = { verb = "press", target = H("t00001"), button = 1 } }))
            assert.is_false((adapter.validate("Red", { params = { verb = "press", target = H("t00001"), button = 0 } })))
            t.change_guid("t00001", "t99999")
            adapter.on_state_change("t00001", "t99999")
            assert.same({ { guid = "t99999", button = 1 } }, adapter.allowed_buttons())
            setup({ allowed_buttons = function(info) return info.index == 0 end })
            assert.is_true(adapter.validate("Red", { params = { verb = "press", target = H("t00001"), button = 0 } }))
            assert.is_nil((sandbox.new({ api = t.api, allowed_buttons = "all" })))
        end)
    end)

    describe("press hand-off (#89)", function()
        -- A mod board whose buttons have no labels (#90), told apart by their
        -- tooltips and click-function names.
        local function add_board()
            t.add({ guid = "f00001", type = "Board", name = "Faction Board", buttons = {
                { tooltip = "Choose Alpha", click_function = "pickAlpha" },
                { click_function = "pickBeta" },
                { label = "Done" },
            } })
            adapter.observe("Red")
        end

        it("by default hands the press to a person: nothing is executed, chat names button, object, seat", function()
            setup()
            add_board()
            assert.is_true(adapter.allow_button("f00001"))
            assert.same({ { guid = "f00001" } }, adapter.allowed_buttons())
            assert.equal("handoff", adapter.button_mode("f00001", 0))
            w.mock:queue(h.action_reply({ verb = "press", target = H("f00001"), button = "Choose Alpha" }))
            local id = w.queue:enqueue({ seat = "Red", kind = "turn" })
            assert.same({}, t.presses)
            assert.equal("awaiting_human", w.queue:decision_state(id))
            assert.equal(1, w.mock:count())
            assert.equal("Red asks someone to press the \"Choose Alpha\" button on Faction Board ("
                .. H("f00001") .. ") for Red.", announced[1].text)
            assert.equal("all", announced[1].info.audience)
            assert.equal("press_handoff", announced[1].info.verb)
            local q = adapter.pending_question("Red")
            assert.equal("press", q.kind)
            assert.equal("players", q.to)
            assert.equal(id, q.decision_id)
            assert.same(q, questions[1])
            assert.same({}, adapter.recent_moves()) -- not an AI move: nothing to object to or revert
            assert.equal(0, state:revision())
            assert.is_truthy(contains(table.concat(adapter.observe("Red").notes, " "),
                "not confirmed yet: it may not have happened"))
            assert.is_nil(adapter.observe("Blue").notes[3]) -- only the seat's own notes
            -- A person confirms it happened; the next prompt says so.
            assert.same({ nil, "no press waiting" }, { adapter.press_done("Blue", "White") })
            local ok, decision = adapter.press_done("Red", "White")
            assert.is_true(ok)
            assert.equal(id, decision)
            assert.same({ nil, "no press waiting" }, { adapter.press_done("Red", "White") })
            w.mock:queue(h.action_reply({ verb = "pass" }))
            assert.is_true(w.queue:retry(decision))
            -- (the prompt is JSON: the quotes around the button name are escaped)
            assert.is_truthy(contains(w.prompt(2), "Choose Alpha\\\" button on Faction Board ("
                .. H("f00001") .. ") for Red. Reply (White): done, it was pressed"))
        end)

        it("a skipped hand-off tells the AI it was not pressed", function()
            setup()
            add_board()
            adapter.allow_button("f00001", 1)
            w.mock:queue(h.action_reply({ verb = "press", target = H("f00001"), button = "#1" }))
            local id = w.queue:enqueue({ seat = "Red", kind = "turn" })
            assert.equal("Red asks someone to press the \"#1 (pickBeta)\" button on Faction Board ("
                .. H("f00001") .. ") for Red.", announced[1].text)
            assert.same({ true, id }, { adapter.skip_question("Red") })
            w.mock:queue(h.action_reply({ verb = "pass" }))
            w.queue:retry(id)
            assert.is_truthy(contains(w.prompt(2), "Nobody confirmed it (the host skipped it): assume it was NOT pressed."))
        end)

        it("a direct button is pressed; mode survives save and restore; old saves default to hand-off", function()
            setup()
            add_board()
            assert.is_true(adapter.allow_button("f00001", 2, "direct"))
            assert.is_true(adapter.allow_button("f00001", 0))
            assert.same({ nil, "how must be \"handoff\" or \"direct\"" }, { adapter.allow_button("f00001", 1, "x") })
            w.mock:queue(h.action_reply({ verb = "press", target = H("f00001"), button = "Done" }))
            w.queue:enqueue({ seat = "Red", kind = "turn" })
            assert.same({ { guid = "f00001", index = 2, seat = "Red" } }, t.presses)
            local data = JSON.decode(JSON.encode(adapter.serialize()))
            local a2 = make_adapter()
            assert.is_true(a2.restore(data))
            assert.same({ { guid = "f00001", button = 0 }, { guid = "f00001", button = 2, direct = true } },
                a2.allowed_buttons())
            -- switching the mode of an allowed button
            assert.is_true(a2.allow_button("f00001", 2, "handoff"))
            assert.equal("handoff", a2.button_mode("f00001", 2))
            data.allowed_buttons = { { guid = "f00001", button = 2 } } -- a 1.5.0 save: no mode
            assert.is_true(a2.restore(data))
            assert.equal("handoff", a2.button_mode("f00001", 2))
            data.allowed_buttons = { { guid = "f00001", button = 2, direct = "yes" } }
            assert.is_nil((a2.restore(data)))
        end)

        it("an open hand-off survives save and restore", function()
            setup()
            add_board()
            adapter.allow_button("f00001")
            adapter.apply({ id = "d1", actor = "Red", params = { verb = "press", target = H("f00001"), button = 0 } })
            local a2 = make_adapter()
            assert.is_true(a2.restore(JSON.decode(JSON.encode(adapter.serialize()))))
            assert.same(adapter.pending_question("Red"), a2.pending_question("Red"))
            assert.same({ true, "d1" }, { a2.press_done("Red", "Blue") })
            local d = adapter.serialize()
            d.questions[1].kind = "other"
            assert.is_nil((adapter.restore(d)))
        end)

        it("host options: \"direct\" in the set or from the function", function()
            setup({ allowed_buttons = { t00001 = { [0] = "direct", [1] = true } } })
            adapter.apply({ actor = "Red", params = { verb = "press", target = H("t00001"), button = 0 } })
            assert.equal(1, #t.presses)
            assert.same({ false, sandbox.PRESS_PENDING },
                { adapter.apply({ actor = "Red", params = { verb = "press", target = H("t00001"), button = 1 } }) })
            assert.equal(1, #t.presses)
            setup({ allowed_buttons = function(info) return info.index == 0 and "direct" or true end })
            adapter.apply({ actor = "Red", params = { verb = "press", target = H("t00001"), button = 0 } })
            assert.equal(1, #t.presses)
            assert.same({ false, sandbox.PRESS_PENDING },
                { adapter.apply({ actor = "Red", params = { verb = "press", target = H("t00001"), button = "-1" } }) })
        end)

        it("a hand-off on an object in the seat's own private area names no private button words", function()
            setup()
            t.add({ guid = "p00001", type = "Generic", name = t.secrets.red_area[1] .. " Box", zones = { "Red Reserve" },
                buttons = { { tooltip = "Secret Tip " .. t.token, click_function = "secretFn" .. t.token } } })
            adapter.observe("Red")
            adapter.allow_button("p00001")
            local handle = adapter.handles:handle("p00001")
            adapter.apply({ actor = "Red", params = { verb = "press", target = handle, button = 0 } })
            local text = announced[1].text .. JSON.encode(adapter.serialize()) .. adapter.pending_question("Red").question
            assert.is_false(contains(text, "Secret Tip"))
            assert.is_false(contains(text, "secretFn"))
            assert.is_false(contains(text, t.secrets.red_area[1]))
            assert.is_truthy(contains(announced[1].text, "\"#0\""))
        end)
    end)

    describe("ask", function()
        before_each(function() setup() end)

        it("waits for the host without another model call, then feeds the answer back", function()
            w.mock:queue(h.action_reply({ verb = "ask", question = "Which area is the start?" }))
            local id = w.queue:enqueue({ seat = "Red", kind = "turn" })
            assert.equal("awaiting_human", w.queue:decision_state(id))
            assert.equal(1, w.mock:count())
            assert.equal("Red asks the host: Which area is the start?", announced[1].text)
            assert.equal("host", announced[1].info.audience)
            local q = adapter.pending_question("Red")
            assert.same({ id = "q1", seat = "Red", question = "Which area is the start?", to = "host",
                decision_id = id }, q)
            assert.same(q, questions[1])
            assert.equal(0, state:revision())
            -- Time passes; still no new request.
            w.env.wait:advance(120)
            assert.equal(1, w.mock:count())
            assert.is_true(contains(table.concat(adapter.observe("Red").notes, " "), "still waiting"))

            local ok, decision = adapter.answer("Red", "Region 1.", "White")
            assert.is_true(ok)
            assert.equal(id, decision)
            assert.is_nil(adapter.pending_question("Red"))
            w.mock:queue(h.action_reply({ verb = "pass" }))
            assert.is_true(w.queue:retry(decision))
            assert.equal(2, w.mock:count())
            assert.is_truthy(contains(w.prompt(2), "You asked: Which area is the start? Answer (White): Region 1."))
            assert.equal(1, #w.events_of("applied"))
        end)

        it("the host can skip; the next prompt says so", function()
            w.mock:queue(h.action_reply({ verb = "ask", question = "Rules?", to = "players" }))
            local id = w.queue:enqueue({ seat = "Red", kind = "turn" })
            assert.equal("all", announced[1].info.audience)
            assert.same({ true, id }, { adapter.skip_question("Red") })
            assert.same({ nil, "no open question" }, { adapter.skip_question("Red") })
            assert.same({ nil, "empty answer" }, { adapter.answer("Red", "  ") })
            w.mock:queue(h.action_reply({ verb = "pass" }))
            w.queue:retry(id)
            assert.is_truthy(contains(w.prompt(2), "skipped the question"))
        end)

        it("a question naming hidden information is redacted before anyone sees it (SA-11)", function()
            local blue, own = t.secrets.blue_hand[1], t.secrets.red_hand[1]
            w.mock:queue(h.action_reply({ verb = "ask", question = "Is " .. blue .. " better than " .. own .. "?",
                to = "players" }))
            w.queue:enqueue({ seat = "Red", kind = "turn" })
            for _, text in ipairs({ announced[1].text, questions[1].question, adapter.pending_question("Red").question,
                JSON.encode(adapter.serialize()) }) do
                assert.is_false(contains(text, blue))
                assert.is_false(contains(text, own))
            end
            assert.is_truthy(contains(announced[1].text, "[hidden]"))
        end)
    end)

    describe("objections (#9 disputed moves)", function()
        before_each(function() setup() end)

        local function ai_moves_soldier()
            w.mock:queue(h.action_reply({ verb = "move", objects = { H("w00001") }, target = "Region 2" }))
            w.queue:enqueue({ seat = "Red", kind = "turn" })
        end

        it("any player can object; Revert restores the position", function()
            ai_moves_soldier()
            local did = assert(adapter.object("m1", "Blue"))
            assert.equal(did, adapter.object("m1", "Green")) -- same dispute
            local p = adj:pending()[1]
            assert.equal("objection", p.kind)
            assert.equal("Red", p.seat)
            assert.equal("ai_move_m1", p.entity)
            assert.equal("ai_move", p.action_type)
            assert.is_truthy(contains(p.reason, "Blue objects: Red moved Soldier"))
            assert.equal("Blue objected to Red's move; the host will decide.", announced[2].text)
            assert.is_true(adj:revert(did))
            assert.same({ x = 1.23, y = 2.5, z = -7.89 }, spec("w00001").position)
            assert.equal("reverted", adapter.recent_moves()[1].state)
            assert.is_truthy(contains(announced[3].text, "The host reverted Red's move"))
            assert.same({ nil, "move already reverted" }, { adapter.object("m1", "Blue") })
            local types = {}
            for _, e in ipairs(state:log():entries()) do types[#types + 1] = e.type end
            assert.same({ "ai_move", "ai_move_objection", "ai_move_reverted" }, types)
        end)

        it("Accept keeps the move through one state transaction", function()
            ai_moves_soldier()
            local did = assert(adapter.object("m1", "Blue"))
            local before = state:revision()
            assert.is_true(adj:accept(did))
            assert.equal(before + 1, state:revision())
            assert.equal("accepted", adapter.recent_moves()[1].state)
            assert.same({ "Region 2" }, spec("w00001").zones)
            assert.equal("The host accepted Red's move.", announced[3].text)
        end)

        it("reverting a draw puts the cards back; a press says it cannot be undone", function()
            w.mock:queue(h.action_reply({ verb = "draw", source = H("d00001"), count = 1 }))
            w.queue:enqueue({ seat = "Red", kind = "turn" })
            adj:revert(assert(adapter.object("m1", "Blue")))
            assert.equal(3, t.get("d00001").getQuantity())
            assert.equal(2, #t.hands.Red)
            adapter.allow_button("t00001", nil, "direct")
            w.mock:queue(h.action_reply({ verb = "press", target = H("t00001"), button = 1 }))
            w.queue:enqueue({ seat = "Red", kind = "turn" })
            local report = adapter.revert_move("m2")
            assert.same({ restored = 0, failed = 1, total = 1 }, report)
            assert.is_truthy(contains(announced[#announced].text, "fix the rest by hand"))
        end)

        it("rejects unknown moves, bad players and a missing disputes queue; ignores human disputes", function()
            ai_moves_soldier()
            assert.same({ nil, "unknown move" }, { adapter.object("m9", "Blue") })
            assert.same({ nil, "bad player" }, { adapter.object("m1", "") })
            assert.is_nil(adapter.move_of_entity("soldier_3"))
            adapter.dispute_hooks().on_revert("w00001", "soldier_3", "host reverted")
            assert.same({ "Region 2" }, spec("w00001").zones)
            adapter.set_adjudicator(nil)
            assert.same({ nil, "no disputes queue" }, { adapter.object("m1", "Blue") })
            assert.has_error(function() adapter.dispute_hooks().adapter.apply(nil, { move = "m9" }) end)
        end)

        it("keeps only the most recent moves for objections", function()
            for _ = 1, sandbox.MAX_MOVES + 2 do
                assert.is_true(adapter.apply({ actor = "Red", params = { verb = "pass" } }))
            end
            assert.equal(sandbox.MAX_MOVES, #adapter.recent_moves())
            assert.same({ nil, "unknown move" }, { adapter.object("m1", "Blue") })
        end)
    end)

    describe("save and restore", function()
        before_each(function() setup() end)

        it("keeps open questions, answers, allowed buttons and counters; drops moves", function()
            adapter.allow_button("t00001", 0)
            adapter.apply({ actor = "Red", params = { verb = "pass" } })
            adapter.apply({ id = "d7", actor = "Red", params = { verb = "ask", question = "Q one?" } })
            adapter.answer("Red", "A one", "Blue")
            adapter.apply({ id = "d8", actor = "Red", params = { verb = "ask", question = "Q two?" } })
            local data = adapter.serialize()
            local a2 = make_adapter()
            assert.is_true(a2.restore(JSON.decode(JSON.encode(data))))
            assert.same(adapter.pending_question("Red"), a2.pending_question("Red"))
            assert.same({ { guid = "t00001", button = 0 } }, a2.allowed_buttons())
            assert.is_truthy(contains(table.concat(a2.observe("Red").notes, " "), "Answer (Blue): A one"))
            assert.same({}, a2.recent_moves())
            assert.is_true(a2.apply({ actor = "Red", params = { verb = "pass" } }))
            assert.equal("m2", a2.recent_moves()[1].id)
            -- #14 saves (version 1) still load.
            assert.is_true(a2.restore({ version = 1, handles = adapter.handles:serialize() }))
            assert.is_nil(a2.pending_question("Red"))
        end)

        it("rejects malformed extras without changing anything", function()
            adapter.apply({ id = "d7", actor = "Red", params = { verb = "ask", question = "Q?" } })
            local data = adapter.serialize()
            data.questions[1].to = "everyone"
            assert.is_nil((adapter.restore(data)))
            assert.is_not_nil(adapter.pending_question("Red"))
            for _, bad in ipairs({
                { answered = { { seat = "Red", question = 5, from = "host" } } },
                { allowed_buttons = { { guid = "!!" } } },
                { questions = { "x" } },
            }) do
                local d = adapter.serialize()
                for k, v in pairs(bad) do d[k] = v end
                assert.is_nil((adapter.restore(d)))
            end
            assert.is_nil((adapter.restore({ version = 3 })))
        end)
    end)

    describe("privacy sinks", function()
        it("no private name reaches announcements, the event log, the agent log, events or the save", function()
            setup()
            adapter.allow_button("t00001", nil, "direct")
            local script = {
                { verb = "draw", source = H("d00001"), count = 2 },
                { verb = "play", objects = { H("h00001") }, target = "Region 1", face_down = true },
                { verb = "put", objects = { H("h00002") }, target = H("g00001") },
                { verb = "take", source = H("g00001"), count = 2 },
                { verb = "flip", objects = { adapter.handles:opaque("c00002") } },
                { verb = "press", target = H("t00001"), button = 0 },
                { verb = "ask", question = "Should I keep " .. t.secrets.red_hand[2] .. "?" },
            }
            for _, a in ipairs(script) do
                w.mock:queue(h.action_reply(a))
                w.queue:enqueue({ seat = "Red", kind = "turn" })
            end
            assert.equal(#script - 1, #w.events_of("applied"))
            adj:revert(assert(adapter.object("m1", "Blue")))
            local texts = {}
            for _, a in ipairs(announced) do texts[#texts + 1] = a.text end
            local sinks = {
                table.concat(texts, "\n"),
                JSON.encode(adapter.serialize()),
                JSON.encode(state:serialize()),
                JSON.encode(w.log:all()),
                JSON.encode(adj:pending()),
                JSON.encode(adapter.recent_moves()),
                JSON.encode(w.queue:serialize()),
                JSON.encode(w.env.broadcast),
                JSON.encode(w.env.printed),
            }
            -- The played face-down card and the cards that went through the
            -- bag were Red's own hidden cards; the flipped card is public now
            -- on the table, but the announcement was made before the flip.
            for i, text in ipairs(sinks) do
                for _, s in ipairs(t.all_secrets()) do
                    assert.is_false(contains(text, s), "sink " .. i .. " leaked " .. s)
                end
            end
        end)
    end)
end)
