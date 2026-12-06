-- MOCK: fault-injecting "model" transport for the tic-tac-toe harness (issue #12).
-- NOT a real model and NOT TTS.
--
-- Implements the provider transport interface (see
-- sdk/providers/webrequest_transport.lua). Each request takes the next step
-- of a script; a step names a fault (or "good": a correct answer from the
-- seeded scripted model in tests/harness/tictactoe.lua). With `chaos`, steps
-- the script does not cover are picked by a seeded RNG instead, so a run is
-- reproducible for a seed.
--
--   local faults = require("tests.harness.faults")
--   local model = faults.model({ seed = 3, script = { "malformed", { kind = "http", status = 429, retry_after = 3 }, "good" } })
--   local s = harness.boot({ model = model, players = { host } })
--
-- Steps (a string, or a table with `kind` and options):
--   good                   a legal move (the scripted model's answer)
--   malformed              a tool call whose arguments are not JSON
--   wrong_schema           a tool call with a field the schema does not allow
--   out_of_range           { cell = 12 } (fails the schema's 1..9 range)
--   illegal                an occupied cell (falls back to out_of_range on an empty board)
--   prose                  plain text, no tool call and no JSON
--   empty                  a reply with neither content nor a tool call
--   refusal                the model refuses (refusal field)
--   filtered               finish_reason "content_filter"
--   http                   { status = 401|403|429|500|503..., retry_after = s, body = text }
--   network                the request did not complete (connection refused)
--   silent                 never answers on its own (a timeout); model.release() delivers a good move late
--   hold                   the same as silent, named for tests that release the answer on purpose
-- Table options for any step: delay (seconds through Wait.time), duplicate
-- (deliver twice), ignore_cancel (deliver even after cancel, audit WR-11).
--
-- model.requests / answers / log (kinds in order) / prompts (the user messages of
-- each request, for checking validation feedback) / handles (cancel state).
-- model.down = true makes every request fail as "network" until set back
-- (the Connector stopped); model.release() delivers held/silent answers.

local harness = require("tests.harness.tictactoe")
local rng_mod = require("sdk.state.rng")

local M = { MOCK = true }

-- Faults chaos mode picks from (no timeouts: they need a minute of fake clock).
M.CHAOS_KINDS = {
    "malformed", "wrong_schema", "out_of_range", "illegal", "prose", "empty", "refusal", "filtered",
    { kind = "http", status = 401 }, { kind = "http", status = 403 },
    { kind = "http", status = 429, retry_after = 2 }, { kind = "http", status = 500 },
    { kind = "http", status = 503 }, "network",
    { kind = "good", duplicate = true }, { kind = "good", delay = 2 },
}

local function chat_reply(message, finish_reason)
    return {
        status = 200,
        body = JSON.encode({
            model = "harness-model",
            choices = { { index = 0, message = message, finish_reason = finish_reason or "stop" } },
        }),
    }
end

local function prompt_of(request)
    local ok, body = pcall(JSON.decode, request.body or "")
    if not ok or type(body) ~= "table" then return "" end
    local parts = {}
    for _, m in ipairs(body.messages or {}) do
        if m.role == "user" and type(m.content) == "string" then parts[#parts + 1] = m.content end
    end
    return table.concat(parts, "\n")
end

local function occupied_cell(prompt)
    local observed = harness.json_after(prompt, "Observation (JSON): ") or {}
    for c = 1, 9 do
        if observed.cells and observed.cells[c] and observed.cells[c] ~= "." then return c end
    end
    return nil
end

--- The fault model. options: seed, smart (percent, as the scripted model),
-- script (list of steps), chaos (percent of unscripted requests that get a
-- random fault from CHAOS_KINDS; 0 = always good).
function M.model(options)
    options = options or {}
    local good = harness.scripted_model({ seed = options.seed or 1, smart = options.smart })
    local rng = assert(rng_mod.new((options.seed or 1) + 7919))
    local script = {}
    for i, step in ipairs(options.script or {}) do script[i] = step end
    local model = { MOCK = true, requests = 0, answers = 0, mistakes_made = 0, log = {}, prompts = {},
        handles = {}, held = {}, down = false }

    local function next_step()
        local step = table.remove(script, 1)
        if step == nil and (options.chaos or 0) > 0 and rng:int(1, 100) <= options.chaos then
            step = M.CHAOS_KINDS[rng:int(1, #M.CHAOS_KINDS)]
        end
        step = step or "good"
        if type(step) == "string" then step = { kind = step } end
        return step
    end

    local function respond(step, request)
        local kind = step.kind
        if kind == "good" or kind == "hold" or kind == "silent" then
            local reply
            good.send(request, function(r) reply = r end)
            return reply
        end
        model.mistakes_made = model.mistakes_made + 1
        if kind == "malformed" then return harness.tool_reply('{"cell": five') end
        if kind == "wrong_schema" then return harness.tool_reply('{"square": 5}') end
        if kind == "out_of_range" then return harness.tool_reply('{"cell": 12}') end
        if kind == "illegal" then
            local c = occupied_cell(prompt_of(request))
            return harness.tool_reply('{"cell": ' .. tostring(c or 12) .. '}')
        end
        if kind == "prose" then return chat_reply({ role = "assistant", content = "The centre looks nice." }) end
        if kind == "empty" then return chat_reply({ role = "assistant", content = "" }) end
        if kind == "refusal" then
            return chat_reply({ role = "assistant", content = nil, refusal = "I would rather not play." })
        end
        if kind == "filtered" then return chat_reply({ role = "assistant", content = "" }, "content_filter") end
        if kind == "http" then
            return { status = step.status, body = step.body or JSON.encode({ error = { message = "scripted " .. step.status } }),
                retry_after = step.retry_after }
        end
        if kind == "network" then return { error = "connection refused", status = 0 } end
        error("unknown fault step " .. tostring(kind))
    end

    function model.send(request, on_response)
        model.requests = model.requests + 1
        local step = next_step()
        if model.down then step = { kind = "network" } end
        model.log[#model.log + 1] = step.kind == "http" and ("http " .. step.status) or step.kind
        model.prompts[#model.prompts + 1] = prompt_of(request)
        local handle = { cancelled = false, kind = step.kind }
        model.handles[#model.handles + 1] = handle
        function handle.cancel()
            local was = not handle.cancelled
            handle.cancelled = true
            return was
        end
        local reply = respond(step, request)
        local function deliver(force)
            if handle.cancelled and not force and not step.ignore_cancel then return end
            model.answers = model.answers + 1
            on_response(reply)
        end
        if step.kind == "silent" or step.kind == "hold" then
            model.held[#model.held + 1] = deliver
            return handle
        end
        for _ = 1, step.duplicate and 2 or 1 do
            if step.delay then
                Wait.time(function() deliver(false) end, step.delay)
            else
                deliver(false)
            end
        end
        return handle
    end

    --- Deliver every held or silent answer now, even to cancelled requests
    -- (a late reply). Returns how many were delivered.
    function model.release()
        local held = model.held
        model.held = {}
        for _, deliver in ipairs(held) do deliver(true) end
        return #held
    end

    --- Steps still scripted.
    function model.remaining() return #script end

    return model
end

return M
