-- MOCK: headless tic-tac-toe harness (issue #10). NOT a real model and NOT TTS.
--
-- Plays complete AI vs AI games through the real Global script
-- (mod/global.lua): the host panel, the agent queue, the providers with
-- their request/response handling, the adapter, the board driver and the
-- save/load path. Only the outside world is mocked: TTS globals come from
-- tests/stubs/tts.lua + tests/stubs/tts_ui.lua + tests/harness/tts_world.lua,
-- and the "model" is a scripted, seeded transport that reads the legal
-- actions out of the prompt and answers in the OpenAI tool-call format.
-- The answer is data: it goes through the provider's schema check and the
-- adapter's validate like any real model output.
--
--   local harness = require("tests.harness.tictactoe")
--   local report = harness.play({ seed = 7, games = 5, mistakes = 10, save_load_at = 3 })
--   report.games[i] = { status = "won"|"draw", winner = "X"|"O"|nil, moves = n, board = {...} }
--
-- Run from the repository root: `make harness`, or
-- lua5.2 tests/harness/run_tictactoe.lua --seed 1 --games 20

local tts = require("tts")
local tts_ui = require("tts_ui")
local tts_world = require("tests.harness.tts_world")
local rng_mod = require("sdk.state.rng")

local M = { MOCK = true }

M.HANDLERS = { "onLoad", "onSave", "onPlayerConnect", "onPlayerDisconnect", "onPlayerChangeColor",
    "mmUiClick", "mmUiEndEdit", "mmUiKeyEndEdit", "onObjectDrop" }

local LINES = { { 1, 2, 3 }, { 4, 5, 6 }, { 7, 8, 9 }, { 1, 4, 7 }, { 2, 5, 8 }, { 3, 6, 9 }, { 1, 5, 9 }, { 3, 5, 7 } }

-- Find "<label>(JSON): <json>" in a prompt and decode it.
local function json_after(text, label)
    local start = text:find(label, 1, true)
    if not start then return nil end
    local line = text:sub(start + #label):match("^([^\n]*)")
    local ok, value = pcall(JSON.decode, line)
    if ok then return value end
    return nil
end

-- A cell that wins for `mark` (or blocks the other mark), or nil.
local function line_cell(cells, mark)
    for _, line in ipairs(LINES) do
        local own, empty = 0, nil
        for _, c in ipairs(line) do
            if cells[c] == mark then own = own + 1 elseif cells[c] == "." then empty = c end
        end
        if own == 2 and empty then return empty end
    end
    return nil
end

local function tool_reply(arguments)
    return {
        status = 200,
        body = JSON.encode({
            model = "harness-model",
            choices = { {
                index = 0,
                message = { role = "assistant", tool_calls = { {
                    id = "call_1", type = "function",
                    ["function"] = { name = "submit_action", arguments = arguments },
                } } },
                finish_reason = "tool_calls",
            } },
        }),
    }
end

M.tool_reply = tool_reply
M.json_after = json_after

--- MOCK scripted model as a provider transport (sdk/providers/webrequest_transport
-- interface). options: seed, mistakes (percent of answers that are wrong:
-- an occupied cell, an out-of-range cell or no JSON), delay (seconds through
-- Wait.time; nil = answer at once), smart (percent of moves that take a
-- win or block), hold (keep answers until model:release()).
function M.scripted_model(options)
    options = options or {}
    local rng = assert(rng_mod.new(options.seed or 1))
    local model = { requests = 0, answers = 0, mistakes_made = 0, held = {}, handles = {}, MOCK = true }

    local function answer(request)
        local ok, body = pcall(JSON.decode, request.body or "")
        if not ok or type(body) ~= "table" then return { status = 400, body = "{}" } end
        local prompt = ""
        for _, m in ipairs(body.messages or {}) do
            if m.role == "user" and m.content:find("Legal actions (JSON):", 1, true) then prompt = m.content end
        end
        local legal = json_after(prompt, "Legal actions (JSON): ") or {}
        local observed = json_after(prompt, "Observation (JSON): ") or {}
        if #legal == 0 then return tool_reply('{"cell": 1}') end
        if (options.mistakes or 0) > 0 and rng:int(1, 100) <= options.mistakes then
            model.mistakes_made = model.mistakes_made + 1
            local kind = rng:int(1, 3)
            if kind == 1 then
                for c = 1, 9 do
                    if observed.cells and observed.cells[c] ~= "." then return tool_reply('{"cell": ' .. c .. '}') end
                end
                return tool_reply('{"cell": 0}')
            elseif kind == 2 then
                return tool_reply('{"cell": 12}')
            end
            return { status = 200, body = JSON.encode({ model = "harness-model", choices = { {
                index = 0, message = { role = "assistant", content = "I think the centre is nice." },
                finish_reason = "stop" } } }) }
        end
        local cell
        if observed.cells and rng:int(1, 100) <= (options.smart or 60) then
            cell = line_cell(observed.cells, observed.you) or line_cell(observed.cells, observed.you == "X" and "O" or "X")
        end
        cell = cell or legal[rng:int(1, #legal)].cell
        return tool_reply('{"cell": ' .. tostring(cell) .. '}')
    end

    function model.send(request, on_response)
        model.requests = model.requests + 1
        local handle = { cancelled = false }
        model.handles[#model.handles + 1] = handle
        function handle.cancel()
            local was = not handle.cancelled
            handle.cancelled = true
            return was
        end
        local reply = answer(request)
        local function deliver(force)
            if handle.cancelled and not force then return end
            model.answers = model.answers + 1
            on_response(reply)
        end
        if options.hold then
            model.held[#model.held + 1] = deliver
        elseif options.delay then
            Wait.time(function() deliver(false) end, options.delay)
        else
            deliver(false)
        end
        return handle
    end

    --- Deliver every held answer, even to cancelled requests (a late reply).
    function model.release()
        local held = model.held
        model.held = {}
        for _, deliver in ipairs(held) do deliver(true) end
        return #held
    end

    return model
end

local function reset_modules()
    for name in pairs(package.loaded) do
        if name:find("^sdk%.") or name:find("^adapters%.") then package.loaded[name] = nil end
    end
end

--- Install the mocks and load mod/global.lua. Returns a session table:
-- { env, ui, world, host, model, providers, click(id), edit(id, value) }.
function M.boot(options)
    options = options or {}
    local session = {}
    session.env = tts.install()
    session.ui = tts_ui.install()
    session.world = tts_world.install(session.env, { instant_callbacks = options.instant_callbacks })
    session.host = tts_ui.player("White", "Host", true)
    session.ui.players = options.players or {}
    reset_modules()
    for _, h in ipairs(M.HANDLERS) do _G[h] = nil end
    dofile("mod/global.lua")
    session.providers = require("sdk.providers")
    session.model = options.model or M.scripted_model(options)
    session.providers.set_transport(session.model)
    function session.click(id) _G.mmUiClick(session.host, "-1", id) end
    function session.edit(id, value) _G.mmUiEndEdit(session.host, value, id) end
    function session.advance(seconds)
        session.env.wait:advance(seconds or 0)
    end
    function session.shutdown()
        session.providers.set_transport(nil)
        for _, h in ipairs(M.HANDLERS) do _G[h] = nil end
        session.world:uninstall()
        tts_ui.uninstall()
        tts.uninstall()
        reset_modules()
    end
    return session
end

--- Make a seat AI (Empty -> Human -> AI, or Human -> AI).
function M.make_ai(session, seat)
    for _ = 1, 3 do
        if (session.ui.attributes["mm_seat_" .. seat .. "_kind"] or {}).text == "AI" then return end
        session.click("mm_seat_" .. seat .. "_kind")
    end
    assert((session.ui.attributes["mm_seat_" .. seat .. "_kind"] or {}).text == "AI", "could not make " .. seat .. " an AI seat")
end

--- The board as the world shows it: for each cell, the mark of the piece
-- object sitting on it (by position), "" if none. Lets the harness check
-- that the table matches the state.
function M.table_board(session)
    local layout = require("adapters.tictactoe.board")
    local out = {}
    for c = 1, 9 do out[c] = "" end
    for _, obj in ipairs(session.world:list()) do
        local key = layout.key_from_memo(obj.memo)
        local mark = key and layout.parse_piece(key)
        if mark then
            local cell = layout.cell_at(obj.position.x, obj.position.z)
            if cell then out[cell] = mark end
        end
    end
    return out
end

local function state_of(_session)
    local data = JSON.decode(_G.onSave())
    local game = data.sections.game
    local fields = {}
    for _, e in ipairs(game.state.entities) do fields[e.id] = e.fields end
    local board = {}
    for c = 1, 9 do board[c] = "" end
    for id, f in pairs(fields) do
        if id ~= "game" and f.cell > 0 then board[f.cell] = f.mark end
    end
    return fields.game, board, game.state.revision, data
end
M.state_of = state_of

--- Play `games` complete AI vs AI games. options: seed, games (default 3),
-- mistakes, smart, delay (default 1 s of fake clock per answer),
-- save_load_at (save and reload after this many moves of every game),
-- max_steps (fake-clock steps per game, default 400), model (a transport
-- to use instead of the scripted model, e.g. tests/harness/faults.lua).
-- Returns { games = { { status, winner, moves, board, table_matches } },
-- requests, answers, mistakes, reloads }.
function M.play(options)
    options = options or {}
    local delay = options.delay == nil and 1 or options.delay
    local session = M.boot({ seed = options.seed, mistakes = options.mistakes, smart = options.smart,
        delay = delay ~= false and delay or nil, instant_callbacks = options.instant_callbacks,
        model = options.model })
    local report = { games = {}, reloads = 0 }
    local ok, err = pcall(function()
        _G.onLoad("")
        session.advance(0) -- spawn callbacks
        session.edit("mm_model", "harness-model")
        M.make_ai(session, "White")
        M.make_ai(session, "Red")
        session.click("mm_ttt_ai") -- Start AI
        for g = 1, options.games or 3 do
            if g > 1 then session.click("mm_ttt_new") end
            local reloaded = false
            for _ = 1, options.max_steps or 400 do
                local info, board = state_of(session)
                if info.status ~= "playing" then break end
                local placed = 0
                for c = 1, 9 do if board[c] ~= "" then placed = placed + 1 end end
                if options.save_load_at and not reloaded and placed >= options.save_load_at then
                    reloaded = true
                    report.reloads = report.reloads + 1
                    local text = _G.onSave()
                    _G.onLoad(text) -- what a rewind or reload does: the queue comes back paused
                    session.advance(0)
                    session.click("mm_ttt_ai") -- the host starts the AI again
                end
                if session.ui.attributes.mm_ttt_retry and session.ui.attributes.mm_ttt_retry.active == "true" then
                    session.click("mm_ttt_retry") -- the model gave up on a move: ask again
                end
                session.advance(delay ~= false and delay or 0.1)
            end
            session.advance(0)
            local info, board = state_of(session)
            local moves = 0
            for c = 1, 9 do if board[c] ~= "" then moves = moves + 1 end end
            local tb = M.table_board(session)
            local matches = true
            for c = 1, 9 do if tb[c] ~= board[c] then matches = false end end
            report.games[g] = {
                status = info.status,
                winner = info.winner ~= "" and info.winner or nil,
                moves = moves,
                board = board,
                table_matches = matches,
                status_text = session.ui.values.mm_ttt_status,
            }
        end
    end)
    report.requests = session.model.requests
    report.answers = session.model.answers
    report.mistakes = session.model.mistakes_made
    session.shutdown()
    if not ok then error(err, 0) end
    return report
end

return M
