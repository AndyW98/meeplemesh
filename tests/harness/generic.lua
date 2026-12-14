-- MOCK: headless generic-mode harness (issues #16, #17, #66). NOT a real
-- model, NOT TTS and NOT a real game or census.
--
-- Plays rounds of two AI seats (Red and Blue) on the SYNTHETIC fake table
-- (tests/fixtures/fake_table.lua) through the real controller object entry
-- script (mod/controller.lua): its merged host panel (generic-game window),
-- the agent queue, the providers' request/response handling, the generic
-- actions (structural checks, mock physical execution, announcements), chat
-- objections, the host's revert, questions and answers, and the save/load
-- path. Only the outside world is mocked: TTS globals (tests/stubs), the
-- mod's Global UI (tests/spec/ui/mock_xml_ui.lua), the table (the fake
-- table's reader and exec apis, injected into generic mode) and the "model":
-- a scripted, seeded transport that reads the handles out of the prompt's
-- observation and answers in the OpenAI tool-call format. Its answers are
-- data and go through the schema check and the adapter's validate like any
-- real model output.
--
--   local harness = require("tests.harness.generic")
--   local report = harness.play({ seed = 1, rounds = 6, mistakes = 15, object_every = 3, save_load_at = 4 })
--
-- Run from the repository root: `make harness`, or
-- lua5.2 tests/harness/run_generic.lua --seed 1 --rounds 6

local tts = require("tts")
local tts_ui = require("tts_ui")
local mock_ui = require("tests.spec.ui.mock_xml_ui")
local fake_table = require("tests.fixtures.fake_table")
local rng_mod = require("sdk.state.rng")

local M = { MOCK = true }

M.HANDLERS = { "onLoad", "onSave", "onDestroy", "onPlayerConnect", "onPlayerDisconnect", "onPlayerChangeColor",
    "onObjectDrop", "onObjectStateChange", "onChat", "mmUiClick", "mmUiEndEdit", "mmUiKeyEndEdit" }

M.DELAY = 0.5 -- seconds before a scripted answer arrives (TTS callbacks are asynchronous)
M.MAX_RECOVERIES = 8 -- host Retry/Next-seat sequences per round before the round counts as stuck

local function read(path)
    local fh = assert(io.open(path, "rb"))
    local text = fh:read("*a")
    fh:close()
    return text
end

local function json_after(text, label)
    local start = text:find(label, 1, true)
    if not start then return nil end
    local line = text:sub(start + #label):match("^([^\n]*)")
    local ok, value = pcall(JSON.decode, line)
    if ok then return value end
    return nil
end

local function tool_reply(params)
    return { status = 200, body = JSON.encode({ model = "harness-model", choices = { {
        index = 0, finish_reason = "tool_calls",
        message = { role = "assistant", tool_calls = { { id = "call_1", type = "function",
            ["function"] = { name = "submit_action", arguments = JSON.encode(params) } } } },
    } } }) }
end

-- Handles in the observation: { public = { {handle, text} }, figures = {...}, decks = {...}, cards = {...} }.
local function handles_of(observed)
    local out = { figures = {}, decks = {}, flippable = {} }
    for _, area in ipairs(observed.areas or {}) do
        local held = tostring(area.location):find("^held by") ~= nil
        for _, line in ipairs(area.objects or {}) do
            local handle = tostring(line):match("^([%w_]+):")
            if handle and not held then
                if line:find("; figure", 1, true) then out.figures[#out.figures + 1] = handle end
                if line:find("; deck", 1, true) and not line:find("holds 0", 1, true) then
                    out.decks[#out.decks + 1] = handle
                end
                if line:find("; card", 1, true) or line:find("; tile", 1, true) then
                    out.flippable[#out.flippable + 1] = handle
                end
            end
        end
    end
    return out
end

--- The scripted, seeded model. model.plan[seat] (set by the harness for a
-- round) is "normal", "pass", "object" (one figure move, then end_turn) or "ask"
-- (one question, then normal play).
function M.scripted_model(options)
    options = options or {}
    local rng = assert(rng_mod.new(options.seed or 1))
    local model = { requests = 0, mistakes_made = 0, plan = {}, acted = {}, prompts = {}, MOCK = true }

    local function answer(request)
        local ok, body = pcall(JSON.decode, request.body or "")
        if not ok or type(body) ~= "table" then return { status = 400, body = "{}" } end
        local prompt = ""
        for _, m in ipairs(body.messages or {}) do
            if m.role == "user" and tostring(m.content):find("Observation (JSON):", 1, true) then prompt = m.content end
        end
        local observed = json_after(prompt, "Observation (JSON): ") or {}
        local seat = observed.seat or "?"
        model.prompts[#model.prompts + 1] = { seat = seat, text = prompt }
        local h = handles_of(observed)
        local plan = model.plan[seat] or "normal"
        local n = model.acted[seat] or 0
        model.acted[seat] = n + 1
        if plan == "pass" then return tool_reply({ verb = "pass" }) end
        if plan == "object" then
            if n == 0 and #h.figures > 0 then
                return tool_reply({ verb = "move", objects = { h.figures[1] }, target = "Region 2" })
            end
            return tool_reply({ verb = "end_turn" })
        end
        if plan == "ask" and n == 0 then
            return tool_reply({ verb = "ask", question = "Which region may I use this turn?" })
        end
        if plan == "talk" then
            -- #93/#18/#19: a private message to the other AI seat, a note, then end the turn.
            -- An off-turn reply decision (the other seat) answers with one public say.
            if prompt:find("It is NOT your turn", 1, true) then
                model.acted[seat] = n -- an off-turn reply is not one of the turn's actions
                return tool_reply({ verb = "say", message = "Heard you." })
            end
            if n == 0 then
                return tool_reply({ verb = "say", to = seat == "Red" and "Blue" or "Red",
                    message = "PRIVATE-" .. seat .. "-" .. model.requests .. " let us share Region 2" })
            elseif n == 1 then
                return tool_reply({ verb = "note", note = "Offered a deal on Region 2", keep = true })
            end
            return tool_reply({ verb = "end_turn" })
        end
        if (options.mistakes or 0) > 0 and rng:int(1, 100) <= options.mistakes then
            model.mistakes_made = model.mistakes_made + 1
            if rng:int(1, 2) == 1 then
                return tool_reply({ verb = "move", objects = { "soldier_999" }, target = "Region 1" })
            end
            return { status = 200, body = JSON.encode({ model = "harness-model", choices = { {
                index = 0, message = { role = "assistant", content = "I would move something." },
                finish_reason = "stop" } } }) }
        end
        if n >= 3 then return tool_reply({ verb = rng:int(1, 4) == 1 and "pass" or "end_turn" }) end
        local pick = rng:int(1, 4)
        if pick == 1 and #h.figures > 0 then
            local regions = { "Region 1", "Region 2" }
            return tool_reply({ verb = "move", objects = { h.figures[rng:int(1, #h.figures)] },
                target = regions[rng:int(1, 2)] })
        elseif pick == 2 and #h.flippable > 0 then
            return tool_reply({ verb = "flip", objects = { h.flippable[rng:int(1, #h.flippable)] } })
        elseif pick == 3 and #h.decks > 0 then
            return tool_reply({ verb = "draw", source = h.decks[1], count = 1 })
        elseif #h.figures > 0 then
            return tool_reply({ verb = "rotate", objects = { h.figures[1] }, degrees = 90 })
        end
        return tool_reply({ verb = "end_turn" })
    end

    function model.send(request, on_response)
        model.requests = model.requests + 1
        local handle = { cancelled = false }
        function handle.cancel()
            local was = not handle.cancelled
            handle.cancelled = true
            return was
        end
        local reply = answer(request)
        Wait.time(function() if not handle.cancelled then on_response(reply) end end, M.DELAY)
        return handle
    end

    return model
end

local function reset_modules()
    for name in pairs(package.loaded) do
        if name:find("^sdk%.") or name:find("^adapters%.") then package.loaded[name] = nil end
    end
end

-- Boot mod/controller.lua with the fake table injected into generic mode.
local function boot(fake, model)
    local s = {}
    s.env = tts.install()
    s.ui = tts_ui.install()
    s.host = tts_ui.player("White", "Host", true)
    s.green = tts_ui.player("Green", "Player", false)
    s.ui.players = { s.host }
    s.global_ui = mock_ui.new(mock_ui.mod_ui())
    _G.UI = s.global_ui.instance
    _G.self = tts.userdata({ getGUID = function() return "c0ffee" end, UI = mock_ui.new({}).instance })
    reset_modules()
    package.preload["sdk.build_ui"] = function() return { global = read("mod/global.xml") } end
    -- MOCK: generic mode on the fake table instead of the live TTS table.
    local real = require("sdk.host.generic_mode")
    local wrapped = {}
    for k, v in pairs(real) do wrapped[k] = v end
    function wrapped.new(options)
        options = options or {}
        options.api, options.exec = fake.api, fake.exec
        return real.new(options)
    end
    package.loaded["sdk.host.generic_mode"] = wrapped
    for _, h in ipairs(M.HANDLERS) do _G[h] = nil end
    dofile("mod/controller.lua")
    s.providers = require("sdk.providers")
    s.providers.set_transport(model)
    function s.click(id) _G.mmUiClick(s.host, "-1", id) end
    function s.edit(id, value) _G.mmUiEndEdit(s.host, value, id) end
    function s.attr(id, name) return (s.global_ui.attributes[id] or {})[name] end
    function s.value(id) return s.global_ui.values[id] end
    function s.shutdown()
        s.providers.set_transport(nil)
        for _, h in ipairs(M.HANDLERS) do _G[h] = nil end
        package.preload["sdk.build_ui"] = nil
        _G.self = nil
        tts_ui.uninstall()
        tts.uninstall()
        reset_modules()
    end
    return s
end

local function make_ai(s, seat)
    for _ = 1, 3 do
        if s.attr("mm_seat_" .. seat .. "_kind", "text") == "AI" then return end
        s.click("mm_seat_" .. seat .. "_kind")
    end
    assert(s.attr("mm_seat_" .. seat .. "_kind", "text") == "AI", "could not make " .. seat .. " an AI seat")
end

local function turn_of(s)
    return tostring(s.value("mm_gen_turn")):match("^Whose turn: (%a+) %(") or "none"
end

local function settle(s)
    for _ = 1, 200 do
        s.env.wait:advance(M.DELAY)
        local t = turn_of(s)
        if t ~= "Red" and t ~= "Blue" then return true end
        if s.attr("mm_gen_q_row_1", "active") == "true" then return true end
        if s.attr("mm_gen_retry", "active") == "true" then return true end
    end
    return false
end

local function positions(fake)
    local out = {}
    for _, o in ipairs(fake.objects) do
        local p = o.getPosition()
        out[o.getGUID()] = string.format("%.2f,%.2f,%.2f", p.x, p.y, p.z)
    end
    return out
end

local function public_chat(env)
    local parts = {}
    for _, b in ipairs(env.broadcast) do if b.to == "all" then parts[#parts + 1] = b.message end end
    return parts
end

--- Reject scenario schedules that collide (#106). An objection round scripts Red's one
-- figure move; a reload round scripts Red's question. Both cannot run in one round, so
-- the objection check would fail for a reason that is not a product bug.
function M.check_schedule(options)
    if options.talk_every ~= nil and (type(options.talk_every) ~= "number" or options.talk_every < 1) then
        error("harness schedule: --talk-every must be a positive number", 0)
    end
    local every, at = options.object_every, options.save_load_at
    if every and every > 0 and at and at >= 1 and at <= (options.rounds or 6) and at % every == 0 then
        error(string.format("harness schedule: round %d is both an objection round (--object-every %d) "
            .. "and the save/load round (--save-load-at %d); choose a save/load round that is not a "
            .. "multiple of %d", at, every, at, every), 0)
    end
end

--- Play `rounds` rounds (Red's turn, then Blue's). Returns a report:
-- { rounds = { { ok, actions, objected, reverted, asked, reloaded, problems } }, requests, mistakes,
--   transcript = public chat lines, leaks = n }.
function M.play(options)
    options = options or {}
    local rounds = options.rounds or 6
    M.check_schedule(options)
    local fake = fake_table.new()
    local model = M.scripted_model(options)
    local s = boot(fake, model)
    local report = { rounds = {}, requests = 0, mistakes = 0, reloads = 0, leaks = 0 }
    _G.onLoad("")
    s.edit("mm_model", "harness-model")
    make_ai(s, "Red")
    make_ai(s, "Blue")
    s.click("mm_gen_ai") -- Start AI: nothing happens until a seat has the turn
    local before_requests = model.requests

    for r = 1, rounds do
        local round = { n = r, problems = {} }
        local function problem(text) round.problems[#round.problems + 1] = text end
        model.acted = {}
        model.plan = { Red = "normal", Blue = "normal" }
        local objecting = options.object_every and r % options.object_every == 0
        local reload = options.save_load_at == r
        local talking = options.talk_every and r % options.talk_every == 0 and not objecting and not reload
        if objecting then model.plan = { Red = "object", Blue = "pass" } end
        if reload then model.plan.Red = "ask" end
        if talking then
            model.plan = { Red = "talk", Blue = "talk" }
            -- MOCK: Green, a player, speaks to Red in public chat before Red's turn
            _G.onChat("@Red your move, please", s.green)
        end
        local prompts_before = #model.prompts
        local snapshot = positions(fake)
        local chat_before = #public_chat(s.env)
        if r == 1 and model.requests ~= before_requests then problem("the AI acted before a seat had the turn") end
        while turn_of(s) ~= "Red" do s.click("mm_gen_next") end
        if not settle(s) then problem("the round did not settle") end
        if reload then
            if s.attr("mm_gen_q_row_1", "active") ~= "true" then problem("no question shown") end
            local text = _G.onSave()
            for _, secret in ipairs(fake.all_secrets()) do
                if text:find(secret, 1, true) then report.leaks = report.leaks + 1 end
            end
            local count = model.requests
            _G.onLoad(text)
            report.reloads = report.reloads + 1
            round.reloaded = true
            s.env.wait:advance(1)
            if model.requests ~= count then problem("the AI acted after the load before Start AI") end
            if turn_of(s) ~= "Red" then problem("whose turn was not restored") end
            s.edit("mm_gen_q_answer_1", "Region 2 this turn")
            s.env.wait:advance(1)
            if model.requests ~= count then problem("the answer was sent before Start AI") end
            s.click("mm_gen_ai") -- Start AI after the load
            round.asked = true
            if not settle(s) then problem("the round did not settle after the load") end
        elseif s.attr("mm_gen_q_row_1", "active") == "true" then
            problem("unexpected question")
        end
        -- Host recovery for every blocked seat (#107): the seat that gets the turn after a
        -- Next seat may be stuck too. Retry once (it must send a new request), then pass the
        -- turn on (it must move the turn), for each blocked seat in turn, within a bound.
        for _ = 1, M.MAX_RECOVERIES do
            if s.attr("mm_gen_retry", "active") ~= "true" then break end
            local blocked, sent = turn_of(s), model.requests
            s.click("mm_gen_retry")
            if model.requests == sent then problem("Retry AI move sent no request for " .. blocked) end
            settle(s)
            if s.attr("mm_gen_retry", "active") == "true" and turn_of(s) == blocked then
                s.click("mm_gen_next")
                if turn_of(s) == blocked then problem("Next seat did not move the turn from " .. blocked) end
                round.recoveries = (round.recoveries or 0) + 1
                settle(s)
            end
        end
        if turn_of(s) == "Red" or turn_of(s) == "Blue" then settle(s) end
        if turn_of(s) ~= "White" then problem("the turn did not come back to White (" .. turn_of(s) .. ")") end
        local lines = public_chat(s.env)
        local actions = 0
        for i = chat_before + 1, #lines do if lines[i]:find("!object", 1, true) then actions = actions + 1 end end
        round.actions = actions
        if objecting then
            local n = nil
            for i = chat_before + 1, #lines do
                n = n or lines[i]:match("^%[MeepleMesh%] Red moved .- %(to object, type !object (%d+)%)$")
            end
            if not n then
                problem("no objectable Red move")
            else
                -- MOCK: Green, a player (not the host), objects in chat; the host reverts.
                _G.onChat("!object " .. n, s.green)
                if s.attr("mm_adj_root", "active") ~= "true" then problem("the objection is not in Disputed moves") end
                s.click("mm_adj_revert_1")
                round.objected = true
                local now = positions(fake)
                local moved = 0
                for guid, p in pairs(snapshot) do if now[guid] ~= p then moved = moved + 1 end end
                if moved ~= 0 then problem(moved .. " objects not back after the revert") end
                round.reverted = moved == 0
                if s.attr("mm_gen_ai", "text") ~= "Pause AI" then problem("the AI did not go on after the revert") end
            end
        end
        if talking then
            -- The private message reached Blue's prompt only; never public chat; Red saw Green's "@Red".
            local token, red_heard = nil, false
            for i = prompts_before + 1, #model.prompts do
                local p = model.prompts[i]
                if p.seat == "Red" and p.text:find("Green (to you, in public chat): your move, please", 1, true) then
                    red_heard = true
                end
            end
            for _, line in ipairs(public_chat(s.env)) do
                if line:find("PRIVATE%-") then problem("a private message reached public chat") end
            end
            for i = prompts_before + 1, #model.prompts do
                local p = model.prompts[i]
                token = token or p.text:match("(PRIVATE%-Red%-%d+)")
                if p.seat ~= "Blue" and p.seat ~= "Red" and p.text:find("PRIVATE-", 1, true) then
                    problem("a private message reached a third seat")
                end
            end
            if not red_heard then problem("Red did not see Green's @Red message") end
            if not token then problem("Red's private message did not reach Blue") end
            round.talked = true
            report.talks = (report.talks or 0) + 1
        end
        round.ok = #round.problems == 0
        report.rounds[r] = round
    end

    -- Privacy: no hidden name in chat, host chat or log; no other seat's hand in a prompt.
    local visible = {}
    for _, line in ipairs(s.env.printed) do visible[#visible + 1] = line end
    for _, b in ipairs(s.env.broadcast) do visible[#visible + 1] = tostring(b.message) end
    for _, l in ipairs(s.env.logged) do visible[#visible + 1] = tostring(l.value) end
    local all = table.concat(visible, "\n")
    for _, secret in ipairs(fake.all_secrets()) do
        if all:find(secret, 1, true) then report.leaks = report.leaks + 1 end
    end
    for _, p in ipairs(model.prompts) do
        local other = p.seat == "Red" and fake.secrets.blue_hand or fake.secrets.red_hand
        for _, secret in ipairs(other) do
            if p.text:find(secret, 1, true) then report.leaks = report.leaks + 1 end
        end
    end
    report.requests = model.requests
    report.mistakes = model.mistakes_made
    report.transcript = public_chat(s.env)
    report.final = positions(fake)
    s.shutdown()
    return report
end

return M
