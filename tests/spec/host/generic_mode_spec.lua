-- End-to-end tests of generic mode (issues #15, #16, #66): sdk/host/generic_mode.lua
-- running in sdk/host/runtime.lua (the controller object's core), driven
-- through the host panel and chat like a host and a player would.
--
-- MOCK: everything. TTS globals are tests/stubs (print, printToAll,
-- printToColor, Wait, JSON); the table is the synthetic fake table
-- tests/fixtures/fake_table.lua (not a real game, not a real census) with its
-- mock exec api; the model is the scripted transport
-- sdk/providers/mock_transport.lua; the Connector's rulebook search is a
-- scripted client below. Nothing here ran in TTS.

local tts = require("tts")
local tts_ui = require("tts_ui")
local fake_table = require("tests.fixtures.fake_table")
local helpers = require("tests.spec.providers.helpers")

describe("sdk/host/generic_mode in the runtime (mocked end to end)", function()
    local env, ui, host, guest, rt, mock, fake, providers, generic_mode, codec, set_ui, rules_client

    -- MOCK: the Connector client for sdk/connector/rules (get only).
    local function new_rules_client()
        local c = { calls = {}, reply = nil }
        function c.get(_, port, path, _timeout, callback)
            c.calls[#c.calls + 1] = { port = port, path = path }
            local r = c.reply or { error = "unreachable" }
            callback(r)
        end
        return c
    end

    local function build(options)
        options = options or {}
        options.api = fake.api
        options.exec = fake.exec
        options.rules_client = rules_client
        local ui_rec = {
            set_attribute = function(id, attr, value)
                set_ui[id] = set_ui[id] or {}
                set_ui[id][attr] = value
            end,
            set_value = function(id, value)
                set_ui[id] = set_ui[id] or {}
                set_ui[id].value = value
            end,
        }
        rt = require("sdk.host.runtime").new({ ui = ui_rec, mode = generic_mode.new(options) })
    end

    before_each(function()
        env = tts.install()
        ui = tts_ui.install()
        host = tts_ui.player("White", "Host", true)
        guest = tts_ui.player("Blue", "Guest", false)
        ui.players = { host, guest }
        for name in pairs(package.loaded) do
            if name:find("^sdk%.") then package.loaded[name] = nil end
        end
        providers = require("sdk.providers")
        codec = require("sdk.providers.codec")
        mock = require("sdk.providers.mock_transport").new()
        providers.set_transport(mock)
        generic_mode = require("sdk.host.generic_mode")
        fake = fake_table.new()
        set_ui = {}
        rules_client = new_rules_client()
        build()
    end)

    after_each(function()
        providers.set_transport(nil)
        tts_ui.uninstall()
        tts.uninstall()
    end)

    local function make_ai(seat)
        for _ = 1, 3 do
            if (set_ui["mm_seat_" .. seat .. "_kind"] or {}).text == "AI" then return end
            rt:ui_click(host, "-1", "mm_seat_" .. seat .. "_kind")
        end
        assert.equal("AI", set_ui["mm_seat_" .. seat .. "_kind"].text)
    end

    local function click(id, who) rt:ui_click(who or host, "-1", id) end

    local function reply(params) return helpers.tool_reply(codec.encode(params)) end

    local function H(guid)
        local g = rt:current_game()
        g.adapter.observe("Red") -- bind handles as the model sees them
        return (assert(g.adapter.handles:handle(guid), "no handle for " .. guid))
    end

    -- Load, a model, Red an AI seat, and the turn on Red (Next seat twice:
    -- White is the first non-empty seat, then Red).
    local function start(text)
        rt:on_load(text or "")
        rt:ui_end_edit(host, "m", "mm_model")
        make_ai("Red")
        local g = rt:current_game()
        while g.active_seat() ~= "Red" do click("mm_gen_next") end
        return g
    end

    local function said()
        return helpers.visible_output(env)
    end

    local function public_chat()
        local parts = {}
        for _, b in ipairs(env.broadcast) do if b.to == "all" then parts[#parts + 1] = b.message end end
        return table.concat(parts, "\n")
    end

    local function bodies()
        local parts = {}
        for _, r in ipairs(mock.requests) do parts[#parts + 1] = tostring(r.body) end
        return table.concat(parts, "\n")
    end

    -- Strings that no prompt may carry for Red: other seats' and hidden data.
    local function not_for_red()
        local out = {}
        for _, k in ipairs({ "blue_hand", "face_down", "deck", "bag", "hidden_zone", "blue_area" }) do
            for _, s in ipairs(fake.secrets[k]) do out[#out + 1] = s end
        end
        return out
    end

    it("shows the generic-game window and queues nothing until the host starts the AI", function()
        local g = start()
        assert.equal("generic", g.name)
        assert.equal(10, #g.seat_list())
        assert.equal("true", set_ui.mm_gen_root.active)
        assert.matches("Whose turn: Red %(AI%)", set_ui.mm_gen_turn.value)
        assert.equal("Start AI", set_ui.mm_gen_ai.text)
        assert.equal(0, #mock.requests) -- the turn is set, but no Start AI yet
        assert.matches("It is now Red's turn", public_chat())
        -- Hide folds the window
        click("mm_gen_min")
        assert.equal("false", set_ui.mm_gen_body.active)
        assert.equal("Show", set_ui.mm_gen_min.text)
    end)

    it("plays a move, announces it, takes a player's objection and the host's revert", function()
        local g = start()
        local soldier = H("w00001")
        local before = fake.get("w00001").getPosition()
        mock:queue(reply({ verb = "move", objects = { soldier }, target = "Region 2" }))
        mock:queue(reply({ verb = "end_turn" }))
        click("mm_gen_ai") -- Start AI
        assert.equal(2, #mock.requests)
        -- the physical move happened (mock exec) and was announced to everyone
        assert.same({ "Region 2" }, fake.get("w00001")._spec.zones)
        assert.matches("Red moved Soldier", public_chat())
        assert.matches("type !object 1", public_chat())
        assert.matches("Red ends its turn", public_chat())
        -- end_turn: the turn went to the next seat that is not Empty (Blue, a person)
        assert.equal("Blue", g.active_seat())
        assert.equal(2, #mock.requests)
        -- the panel lists the moves, newest first
        assert.matches("ends its turn", set_ui.mm_gen_mv_text_1.value)
        assert.matches("moved Soldier", set_ui.mm_gen_mv_text_2.value)
        -- Blue (not the host) objects in chat
        rt:on_chat("!object 1", guest)
        assert.equal(1, g.adjudicator:count())
        assert.matches("Blue objected to Red's move", public_chat())
        assert.is_true(rt.agents:status().paused)
        assert.equal("true", set_ui.mm_adj_root.active)
        assert.matches("Blue objects", set_ui.mm_adj_text_1.value)
        assert.matches("disputed", set_ui.mm_gen_mv_text_2.value)
        -- objecting again is harmless (same dispute)
        rt:on_chat("!object 1", guest)
        assert.equal(1, g.adjudicator:count())
        -- the host reverts in Disputed moves: the soldier is back
        click("mm_adj_revert_1")
        assert.equal(0, g.adjudicator:count())
        local after = fake.get("w00001").getPosition()
        for _, k in ipairs({ "x", "y", "z" }) do assert.is_true(math.abs(before[k] - after[k]) < 0.01, k) end
        assert.matches("The host reverted Red's move", public_chat())
        assert.is_false(rt.agents:status().paused) -- settled: the AI goes on
        -- privacy: nothing private in prompts, chat or the save
        for _, s in ipairs(not_for_red()) do assert.is_nil(bodies():find(s, 1, true), s) end
        local save = rt:on_save()
        for _, s in ipairs(fake.all_secrets()) do
            assert.is_nil(said():find(s, 1, true), s)
            assert.is_nil(save:find(s, 1, true), s)
        end
    end)

    it("lets the host object and revert from the generic window, and ignores spectators", function()
        local g = start()
        mock:queue(reply({ verb = "flip", objects = { H("w00003") } }))
        mock:queue(reply({ verb = "end_turn" }))
        click("mm_gen_ai")
        assert.matches("flipped", set_ui.mm_gen_mv_text_2.value)
        rt:on_chat("!object 1", tts_ui.player("Grey", "Spectator", false))
        assert.equal(0, g.adjudicator:count())
        click("mm_gen_mv_object_2")
        assert.equal(1, g.adjudicator:count())
        assert.matches("White objected", public_chat())
        click("mm_gen_mv_revert_2") -- revert straight from the window settles the dispute
        assert.equal(0, g.adjudicator:count())
        assert.matches("reverted", set_ui.mm_gen_mv_text_2.value)
        assert.is_false(fake.get("w00003")._spec.face_down == true)
    end)

    it("answers a player's '!object' with no move privately", function()
        start()
        assert.is_nil(rt:on_chat("!object", guest)) -- nothing returned: the message stays visible (EVT-14)
        assert.same({ to = "Blue", message = "[MeepleMesh] There is no AI move to object to.", color = nil },
            env.broadcast[#env.broadcast])
        rt:on_chat("hello", guest) -- ordinary chat: nothing
        rt:on_chat("!object x", guest)
        assert.matches("!object N", env.broadcast[#env.broadcast].message)
    end)

    it("says the connection test failed instead of 'AI ready' while paused (#103)", function()
        start()
        assert.matches("not tested yet", set_ui.mm_gen_ai_status.value)
        rt.panel.test = { state = "failed", text = "Failed (timeout)", level = "error" }
        rt.panel:render()
        click("mm_gen_next")
        while rt:current_game().active_seat() ~= "Red" do click("mm_gen_next") end
        assert.equal("The last connection test failed: fix the connection or test again before Start AI.",
            set_ui.mm_gen_ai_status.value)
        rt.panel.test = { state = "ok", text = "Connected", level = "ok" }
        click("mm_gen_next")
        while rt:current_game().active_seat() ~= "Red" do click("mm_gen_next") end
        assert.equal("AI ready: press Start AI to let the AI seats play.", set_ui.mm_gen_ai_status.value)
    end)

    it("an unanswered request says what TTS may be waiting for after a while (#105)", function()
        start()
        mock:queue({ hold = true }) -- MOCK: TTS holds the request (network prompt open)
        click("mm_gen_ai")
        assert.equal(1, #mock.requests)
        assert.equal("AI thinking (Red).", set_ui.mm_gen_ai_status.value)
        env.wait:advance(require("sdk.agents.messages").THINKING_NOTICE_S + 1)
        local line = set_ui.mm_gen_ai_status.value
        assert.truthy(line:find("No answer yet", 1, true), line)
        assert.truthy(line:find("allow 127.0.0.1:11434", 1, true), line)
    end)

    it("asks the host, waits for the answer (Start AI does not resend), then asks the model again", function()
        local g = start()
        mock:queue(reply({ verb = "ask", question = "Which area is mine?" }))
        click("mm_gen_ai")
        assert.equal(1, #mock.requests)
        assert.matches("asked a question", table.concat(env.printed, "\n"))
        assert.is_nil(table.concat(env.printed, "\n"):find("could not be carried out", 1, true))
        assert.equal("true", set_ui.mm_gen_q_row_1.active)
        assert.matches("Which area is mine%?", set_ui.mm_gen_q_text_1.value)
        assert.matches("waits for the answer", set_ui.mm_gen_ai_status.value)
        -- Pause and Start AI again: the waiting decision is not sent again
        click("mm_gen_ai")
        click("mm_gen_ai")
        assert.equal(1, #mock.requests)
        -- the host answers in the window
        mock:queue(reply({ verb = "end_turn" }))
        rt:ui_end_edit(host, "Region 2 is yours", "mm_gen_q_answer_1")
        assert.equal(2, #mock.requests)
        assert.truthy(tostring(mock.requests[2].body):find("Region 2 is yours", 1, true))
        assert.equal("false", set_ui.mm_gen_q_row_1.active)
        assert.equal("", set_ui.mm_gen_q_answer_1.text)
        assert.equal("Blue", g.active_seat())
    end)

    it("takes an answer from a player in chat for a question to the table, and Skip from the host", function()
        local g = start()
        mock:queue(reply({ verb = "ask", question = "Is it my turn?", to = "players" }))
        click("mm_gen_ai")
        assert.matches("!answer Red", public_chat())
        mock:queue(reply({ verb = "ask", question = "And now?" }))
        rt:on_chat("!answer yes it is", guest)
        assert.matches("Blue answered Red's question", public_chat())
        assert.equal(2, #mock.requests)
        assert.truthy(tostring(mock.requests[2].body):find("yes it is", 1, true))
        -- a host question cannot be answered in chat
        rt:on_chat("!answer no", guest)
        assert.matches("No AI question to the table", env.broadcast[#env.broadcast].message)
        mock:queue(reply({ verb = "pass" }))
        click("mm_gen_q_skip_1")
        assert.equal(3, #mock.requests)
        assert.truthy(tostring(mock.requests[3].body):find("skipped", 1, true))
        assert.equal("Blue", g.active_seat())
    end)

    it("saves mid-turn with an open question and resumes only after Start AI", function()
        start()
        rt:ui_click(host, "-1", "mm_gen_btn_scan")
        click("mm_gen_btn_allow_1") -- allow a button, saved with the sandbox
        assert.equal("Allowed", set_ui.mm_gen_btn_allow_1.text)
        mock:queue(reply({ verb = "ask", question = "Where do I start?" }))
        click("mm_gen_ai")
        assert.equal(1, #mock.requests)
        local text = rt:on_save()
        local data = JSON.decode(text)
        assert.equal(3, data.sections.sandbox.version)
        assert.same({ version = 1, active = "Red", actions = 0 }, data.sections.generic)
        assert.equal(1, #data.sections.sandbox.allowed_buttons)
        for _, s in ipairs(fake.all_secrets()) do assert.is_nil(text:find(s, 1, true), s) end
        -- load: same turn, same question, AI paused, nothing sent
        set_ui = {}
        rt:on_load(text)
        local g = rt:current_game()
        assert.equal("Red", g.active_seat())
        assert.is_true(rt.agents:status().paused)
        assert.matches("Where do I start%?", set_ui.mm_gen_q_text_1.value)
        assert.equal(1, #mock.requests)
        rt:ui_end_edit(host, "m", "mm_model") -- settings come back from the save; no-op edit
        rt:ui_end_edit(host, "Near the board", "mm_gen_q_answer_1")
        assert.equal(1, #mock.requests) -- still paused: no model call before Start AI
        mock:queue(reply({ verb = "end_turn" }))
        click("mm_gen_ai")
        assert.equal(2, #mock.requests)
        assert.truthy(tostring(mock.requests[2].body):find("Near the board", 1, true))
        assert.equal("Blue", g.active_seat())
    end)

    it("stops an AI turn after the per-turn action limit until the host continues", function()
        build({ max_actions_per_turn = 2 })
        local g = start()
        local scout = H("w00003")
        for _ = 1, 2 do mock:queue(reply({ verb = "rotate", objects = { scout }, degrees = 90 })) end
        click("mm_gen_ai")
        assert.equal(2, #mock.requests)
        assert.equal("true", set_ui.mm_gen_continue.active)
        assert.matches("Continue or Next seat", set_ui.mm_gen_ai_status.value)
        mock:queue(reply({ verb = "pass" }))
        click("mm_gen_continue")
        assert.equal(3, #mock.requests)
        assert.equal("Blue", g.active_seat())
    end)

    it("shows the last apply error when an action cannot be carried out", function()
        start()
        fake.fail_on("set_transform", "w00001")
        local r = reply({ verb = "move", objects = { H("w00001") }, target = "Region 2" })
        r.delay = 1 -- answered after Start AI returned, as in TTS
        mock:queue(r)
        click("mm_gen_ai")
        env.wait:advance(1)
        assert.equal("true", set_ui.mm_gen_error.active)
        assert.matches("Last AI action failed", set_ui.mm_gen_error.value)
        assert.matches("could not be carried out", table.concat(env.printed, "\n"))
        assert.equal("true", set_ui.mm_gen_retry.active)
        fake.clear_faults()
        mock:queue(reply({ verb = "end_turn" }))
        click("mm_gen_retry")
        assert.equal(2, #mock.requests)
    end)

    it("lists the mod's buttons and lets the AI press only allowed ones", function()
        local g = start()
        assert.matches("Find buttons", set_ui.mm_gen_btn_info.value)
        click("mm_gen_btn_scan")
        assert.matches("2 buttons found", set_ui.mm_gen_btn_info.value)
        assert.matches("score_track_%d+: #0 %+1", set_ui.mm_gen_btn_text_1.value)
        local track = H("t00001")
        assert.equal("Allow", set_ui.mm_gen_btn_allow_1.text)
        -- not allowed: the queue sends it back to the model as feedback, no press
        mock:queue(reply({ verb = "press", target = track, button = "+1" }))
        mock:queue(reply({ verb = "pass" }))
        click("mm_gen_ai")
        assert.equal(0, #fake.presses)
        assert.equal("Blue", g.active_seat())
        click("mm_gen_btn_allow_1")
        assert.equal("Allowed", set_ui.mm_gen_btn_allow_1.text)
        -- #89: allowed means "a person presses it" by default: nothing is executed
        mock:queue(reply({ verb = "press", target = track, button = "+1" }))
        while g.active_seat() ~= "Red" do click("mm_gen_next") end -- the AI runs: Red acts at once
        assert.equal(0, #fake.presses)
        assert.equal(3, #mock.requests)
        local chat = public_chat()
        assert.truthy(chat:find("Red asks someone to press the \"+1\" button on Score Track (" .. track
            .. ") for Red.", 1, true))
        assert.truthy(chat:find("press it as Red if you can", 1, true))
        assert.truthy(chat:find("type !done Red", 1, true))
        assert.matches("press the \"%+1\" button", set_ui.mm_gen_q_text_1.value) -- in the panel's questions
        -- A spectator cannot confirm; a player can, and the AI gets the result.
        rt:on_chat("!done Red", tts_ui.player("Grey", "Spectator", false))
        assert.equal(3, #mock.requests)
        rt:on_chat("!done Blue", guest)
        assert.matches("No AI seat waits", env.broadcast[#env.broadcast].message)
        mock:queue(reply({ verb = "end_turn" }))
        rt:on_chat("!done", guest)
        assert.equal(4, #mock.requests)
        assert.truthy(public_chat():find("Blue pressed the button for Red.", 1, true))
        assert.truthy(tostring(mock.requests[4].body):find("done, it was pressed", 1, true))
        assert.equal("Blue", g.active_seat())
        -- The host may let the AI press a button directly (only for buttons that do
        -- not check who pressed them); the panel control is toggle_button_direct.
        assert.is_true(g.controls.toggle_button_direct(1))
        assert.is_true(g.controls.buttons().rows[1].direct)
        mock:queue(reply({ verb = "press", target = track, button = "+1" }))
        mock:queue(reply({ verb = "end_turn" }))
        while g.active_seat() ~= "Red" do click("mm_gen_next") end
        assert.equal(1, #fake.presses)
        assert.same({ guid = "t00001", index = 0, seat = "Red" }, fake.presses[1])
        assert.matches("pressed the \"%+1\" button", public_chat())
        assert.is_true(g.controls.toggle_button_direct(1))
        assert.is_false(g.controls.buttons().rows[1].direct)
        click("mm_gen_btn_allow_1") -- withdraw
        assert.equal("Allow", set_ui.mm_gen_btn_allow_1.text)
    end)

    it("lists blank-label buttons by #index with tooltip and function, keyed by index (#90)", function()
        fake.add({ guid = "f00001", type = "Board", name = "Faction Board", buttons = {
            { tooltip = "Choose Alpha", click_function = "pickAlpha" }, { click_function = "pickBeta" } } })
        start()
        click("mm_gen_btn_scan")
        assert.matches("4 buttons found", set_ui.mm_gen_btn_info.value)
        assert.matches("^faction_board_%d+: #0 %(no label; tooltip: Choose Alpha; function: pickAlpha%)$",
            set_ui.mm_gen_btn_text_1.value)
        click("mm_gen_btn_allow_2")
        assert.same({ { guid = "f00001", button = 1 } }, rt:current_game().adapter.allowed_buttons())
    end)

    describe("rulebook excerpts (#9, #15)", function()
        local function connector_mode()
            local panel = rt.panel
            panel:update_connection({ mode = "connector",
                base_url = require("sdk.connector.client").base_url(47330) })
            panel:render()
        end

        it("attaches excerpts from the Connector's rulebook on a generic topic", function()
            start()
            connector_mode()
            rules_client.reply = { status = 200, body = codec.encode({ sections = {
                { heading = "Turn order", text = "EXCERPT-T1 each player takes one turn" } } }) }
            mock:queue(reply({ verb = "flip", objects = { H("w00003") } }))
            mock:queue(reply({ verb = "end_turn" }))
            click("mm_gen_ai")
            assert.equal(2, #mock.requests)
            assert.equal(47330, rules_client.calls[1].port)
            assert.matches("q=turn$", rules_client.calls[1].path)
            -- first prompt: cache miss (search started), second: the excerpt
            assert.is_nil(tostring(mock.requests[1].body):find("EXCERPT-T1", 1, true))
            assert.truthy(tostring(mock.requests[2].body):find("EXCERPT-T1", 1, true))
        end)

        it("uses the seat's question as the topic", function()
            start()
            connector_mode()
            mock:queue(reply({ verb = "ask", question = "May I trade cards?" }))
            click("mm_gen_ai")
            mock:queue(reply({ verb = "end_turn" }))
            rt:ui_end_edit(host, "yes", "mm_gen_q_answer_1")
            local last = rules_client.calls[#rules_client.calls].path
            assert.matches("May%+I%+trade%+cards", last)
        end)

        it("works with no rulebook: no excerpts, no error", function()
            start()
            connector_mode()
            rules_client.reply = { status = 404, body = codec.encode({ error = { type = "meeplemesh_connector",
                code = "no_rulebook", message = "no rulebook loaded" } }) }
            mock:queue(reply({ verb = "flip", objects = { H("w00003") } }))
            mock:queue(reply({ verb = "end_turn" }))
            click("mm_gen_ai")
            assert.equal(2, #mock.requests)
            assert.equal("Blue", rt:current_game().active_seat())
        end)

        it("does not ask the Connector outside Connector mode", function()
            start()
            mock:queue(reply({ verb = "end_turn" }))
            click("mm_gen_ai")
            assert.equal(1, #mock.requests)
            assert.equal(0, #rules_client.calls)
        end)
    end)

    it("rebinds a handle when an object changes state", function()
        rt:on_load("")
        local g = rt:current_game()
        g.adapter.observe("Red")
        local before = g.adapter.serialize()
        local object = { getGUID = function() return "zz9999" end }
        rt:on_object_event("onObjectStateChange", nil, object, "notmapped")
        assert.same(before, g.adapter.serialize())
        rt:on_object_event("onObjectDrop", "Red", object) -- ignored in generic mode
        assert.same(before, g.adapter.serialize())
        rt:on_object_event("onObjectStateChange", nil, object, "c00002")
        local after = g.adapter.serialize()
        assert.not_same(before, after)
        assert.is_truthy(JSON.encode(after):find("zz9999", 1, true))
    end)

    it("parses chat commands", function()
        local parse = generic_mode.parse_chat
        assert.same({ cmd = "object" }, parse("  !object "))
        assert.same({ cmd = "object", move = "m3" }, parse("!Object 3"))
        assert.same({ cmd = "object", move = "m12" }, parse("!object m12"))
        assert.same({ cmd = "object", bad = true }, parse("!object the dice"))
        assert.same({ cmd = "answer", words = "Red go left" }, parse("!answer Red go left"))
        assert.same({ cmd = "done" }, parse("!done"))
        assert.same({ cmd = "done", seat = "Red" }, parse("!Done Red "))
        assert.same({ cmd = "done", bad = true }, parse("!done it was pressed"))
        assert.is_nil(parse("object 3"))
        assert.is_nil(parse("!help"))
        assert.is_nil(parse(nil))
    end)
end)
