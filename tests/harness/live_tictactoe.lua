-- OWNER-RUN ONLY live-model harness (issue #11). Never run by CI or `make check`.
--
-- Plays complete tic-tac-toe AI vs AI games through the same headless harness
-- as `make harness` (tests/harness/tictactoe.lua: the real mod/global.lua,
-- adapter, queue and providers; TTS globals mocked) but replaces the scripted
-- model with a REAL OpenAI-compatible endpoint. HTTP happens outside TTS: the
-- transport hands each request to tools/live/http_post.py (standard library
-- Python). The API key is never seen by this Lua process: the helper reads it
-- from the environment variable NAMED by --key-env, so it is on no command
-- line, in no file and in no output.
--
-- This is NOT TTS and NOT an in-game result. It only shows how a model
-- behaves on the prompts the adapter sends. See docs/testing/iteration-3-in-game.md.
--
--   lua5.2 tests/harness/run_live_tictactoe.lua --endpoint URL --model NAME --endpoint-type local|connector|cloud
--          [--key-env NAME] [--games N] [--max-requests N] [--timeout S]
--          [--out build/live/<name>.json] [--model-version TEXT]
--
-- Testable offline: every network call goes through `runner(spec)`, which the
-- specs replace with a mock.

local M = { LIVE = true }

M.ENDPOINT_TYPES = { local_ = "local", connector = "connector", cloud = "cloud" }
M.DEFAULTS = { games = 1, max_requests = 120, timeout = 60 }
M.MAX_GAMES = 50
M.HELPER = "tools/live/http_post.py"

local USAGE = "usage: run_live_tictactoe.lua --endpoint URL --model NAME --endpoint-type local|connector|cloud "
    .. "[--key-env NAME] [--games N] [--max-requests N] [--timeout S] "
    .. "[--out PATH] [--model-version TEXT]"
M.USAGE = USAGE

-- Anything shaped like a key or a bearer header.
local function redact(text)
    text = tostring(text == nil and "" or text)
    text = text:gsub("[Bb]earer%s+[%w%._~%+/=%-]+", "Bearer [redacted]")
    text = text:gsub("sk%-[%w_%-]+", "[redacted]")
    return text
end
M.redact = redact

local function key_shaped(text)
    return text:find("sk%-[%w_%-][%w_%-][%w_%-][%w_%-][%w_%-][%w_%-][%w_%-][%w_%-]") ~= nil
        or text:find("[Bb]earer%s+[%w%._~%+/=%-][%w%._~%+/=%-][%w%._~%+/=%-][%w%._~%+/=%-]"
            .. "[%w%._~%+/=%-][%w%._~%+/=%-][%w%._~%+/=%-][%w%._~%+/=%-]") ~= nil
end
M.key_shaped = key_shaped

--- Parse the command line. Returns (options) or (nil, message).
-- Refuses to run without an explicit endpoint, model and endpoint type.
function M.parse_args(argv, env_get)
    env_get = env_get or os.getenv
    local o = { games = M.DEFAULTS.games, max_requests = M.DEFAULTS.max_requests, timeout = M.DEFAULTS.timeout }
    local numeric = { ["--games"] = "games", ["--max-requests"] = "max_requests", ["--timeout"] = "timeout" }
    local text = { ["--endpoint"] = "endpoint", ["--model"] = "model", ["--endpoint-type"] = "endpoint_type",
        ["--key-env"] = "key_env", ["--out"] = "out", ["--model-version"] = "model_version" }
    local i = 1
    while i <= #argv do
        local name, value = argv[i], argv[i + 1]
        if value == nil then return nil, "missing value for " .. redact(name) end
        if numeric[name] then
            local n = tonumber(value)
            if not n or n ~= math.floor(n) or n < 1 then return nil, name .. " needs a whole number >= 1" end
            o[numeric[name]] = n
        elseif text[name] then
            o[text[name]] = value ~= "" and value or nil -- an empty make variable counts as missing
        else
            return nil, "unknown option " .. redact(name)
        end
        i = i + 2
    end
    if not o.endpoint then return nil, "--endpoint is required (no default endpoint exists)" end
    if not o.model then return nil, "--model is required (no default model exists)" end
    if not o.endpoint_type then return nil, "--endpoint-type is required (local, connector or cloud)" end
    if o.endpoint_type ~= "local" and o.endpoint_type ~= "connector" and o.endpoint_type ~= "cloud" then
        return nil, "--endpoint-type must be local, connector or cloud"
    end
    if not o.endpoint:match("^https?://[%w%.%-%[%]:/_]+$") then
        return nil, "--endpoint must be an http(s) URL without credentials, query or spaces"
    end
    if o.endpoint:match("^https?://[^/]*@") or key_shaped(o.endpoint) then
        return nil, "--endpoint must not contain credentials"
    end
    if not o.model:match("^[%w%._:/%-]+$") or #o.model > 120 then
        return nil, "--model may only contain letters, digits and . _ : / -"
    end
    if o.model_version and (not o.model_version:match("^[%w%._:/ %-]+$") or #o.model_version > 120) then
        return nil, "--model-version may only contain letters, digits, spaces and . _ : / -"
    end
    if key_shaped(o.model) or (o.model_version and key_shaped(o.model_version)) then
        return nil, "a key-shaped value was passed as text; keys go in an environment variable (--key-env NAME)"
    end
    if o.key_env then
        if not o.key_env:match("^[%a_][%w_]*$") then
            return nil, "--key-env takes the NAME of an environment variable, never the key itself"
        end
        local v = env_get(o.key_env)
        if v == nil or v == "" then return nil, "environment variable " .. o.key_env .. " is not set" end
    elseif o.endpoint_type == "cloud" then
        return nil, "--endpoint-type cloud needs --key-env NAME (the key is read from that environment variable)"
    end
    if o.games > M.MAX_GAMES then return nil, "--games is capped at " .. M.MAX_GAMES end
    if o.out and (o.out:find("[\"`$%%&|<>;\n]") or o.out:find("%.%.")) then
        return nil, "--out has characters that are not allowed"
    end
    return o
end

--- Default runner: one POST through tools/live/http_post.py.
-- spec = { url, body, key_env, timeout }; returns { status, body, elapsed_ms, error }.
function M.default_runner(spec)
    local body_file, out_file = os.tmpname(), os.tmpname()
    local f = assert(io.open(body_file, "wb"))
    f:write(spec.body or "")
    f:close()
    local cmd = table.concat({ "python3", '"' .. M.HELPER .. '"', "--url", '"' .. spec.url .. '"',
        "--body-file", '"' .. body_file .. '"', "--out-file", '"' .. out_file .. '"',
        "--timeout", tostring(spec.timeout or M.DEFAULTS.timeout),
        spec.key_env and ("--key-env " .. spec.key_env) or "" }, " ")
    os.execute(cmd .. (package.config:sub(1, 1) == "\\" and " 2>NUL" or " 2>/dev/null"))
    local out = io.open(out_file, "rb")
    local text = out and out:read("*a") or ""
    if out then out:close() end
    os.remove(body_file)
    os.remove(out_file)
    local ok, result = pcall(JSON.decode, text)
    if not ok or type(result) ~= "table" then
        return { status = 0, elapsed_ms = 0, error = "the HTTP helper did not produce a result" }
    end
    return result
end

local function json_after(text, label)
    local start = text:find(label, 1, true)
    if not start then return nil end
    local line = text:sub(start + #label):match("^([^\n]*)")
    local ok, value = pcall(JSON.decode, line)
    if ok then return value end
    return nil
end

-- The cell a reply chose, or nil (no tool call, no JSON, wrong shape).
local function chosen_cell(body)
    local ok, reply = pcall(JSON.decode, body or "")
    if not ok or type(reply) ~= "table" then return nil end
    local message = reply.choices and reply.choices[1] and reply.choices[1].message
    if type(message) ~= "table" then return nil end
    local args
    local call = message.tool_calls and message.tool_calls[1]
    if type(call) == "table" and type(call["function"]) == "table" then
        args = call["function"].arguments
    elseif type(message.content) == "string" then
        args = message.content:match("{.*}")
    end
    if type(args) == "string" then
        local aok, decoded = pcall(JSON.decode, args)
        args = aok and decoded or nil
    end
    if type(args) ~= "table" then return nil end
    return tonumber(args.cell)
end
M.chosen_cell = chosen_cell

--- Transport (sdk/providers interface) that records metrics around `runner`.
-- Answers synchronously. `metrics.requests` holds one entry per request:
-- { latency_ms, status, error, legal = true|false|nil } (legal is nil when
-- no reply arrived or the prompt carried no legal-action list).
function M.observed_of(body)
    for _, m in ipairs(body.messages or {}) do
        if m.role == "user" and type(m.content) == "string" then
            local observed = json_after(m.content, "Observation (JSON): ")
            if type(observed) == "table" and type(observed.cells) == "table" then
                local placed = 0
                for c = 1, 9 do
                    if observed.cells[c] ~= nil and observed.cells[c] ~= "." then placed = placed + 1 end
                end
                return { placed = placed }
            end
        end
    end
    return nil
end

function M.new_transport(opts, runner)
    local transport = { requests = {}, LIVE = true }
    function transport.send(request, on_response)
        local legal_cells = {}
        local has_legal = false
        local ok, body = pcall(JSON.decode, request.body or "")
        if ok and type(body) == "table" then
            for _, m in ipairs(body.messages or {}) do
                if m.role == "user" and type(m.content) == "string" then
                    local legal = json_after(m.content, "Legal actions (JSON): ")
                    if type(legal) == "table" then
                        has_legal = true
                        for _, a in ipairs(legal) do legal_cells[a.cell] = true end
                    end
                end
            end
        end
        local result = runner({ url = request.url, body = request.body, key_env = opts.key_env,
            timeout = opts.timeout })
        local observed = (ok and type(body) == "table") and M.observed_of(body) or nil
        local entry = { game = transport.game or 1, placed = observed and observed.placed or 0,
            latency_ms = tonumber(result.elapsed_ms) or 0, status = tonumber(result.status) or 0,
            error = result.error and redact(result.error) or nil }
        if not result.error and entry.status >= 200 and entry.status < 300 and has_legal then
            local cell = chosen_cell(result.body)
            entry.legal = cell ~= nil and legal_cells[cell] == true
        end
        transport.requests[#transport.requests + 1] = entry
        local handle = { cancel = function() return false end }
        if result.error then
            on_response({ error = redact(result.error), status = 0 })
        else
            on_response({ status = entry.status, body = result.body, retry_after = tonumber(result.retry_after) })
        end
        return handle
    end
    return transport
end

local function percentile(sorted, p)
    if #sorted == 0 then return 0 end
    local idx = math.max(1, math.ceil(#sorted * p))
    return sorted[idx]
end

--- Group requests into decisions: requests for the same game and the same
-- number of placed pieces are attempts at one decision (the first plus retries).
function M.build_decisions(requests)
    local decisions, index = {}, {}
    for _, r in ipairs(requests) do
        local key = r.game .. ":" .. r.placed
        local d = index[key]
        if not d then
            d = { game = r.game, placed = r.placed, requests = 0, latency_ms = 0 }
            index[key] = d
            decisions[#decisions + 1] = d
        end
        d.requests = d.requests + 1
        d.latency_ms = d.latency_ms + r.latency_ms
    end
    return decisions
end

--- Summarise decisions and requests into the metrics the plan asks for.
function M.summarise(report)
    local latencies = {}
    for _, d in ipairs(report.decisions) do latencies[#latencies + 1] = d.latency_ms end
    table.sort(latencies)
    local total = 0
    for _, v in ipairs(latencies) do total = total + v end
    local replies, legal, http_errors = 0, 0, 0
    for _, r in ipairs(report.requests) do
        if r.legal ~= nil then
            replies = replies + 1
            if r.legal then legal = legal + 1 end
        end
        if r.error or r.status < 200 or r.status >= 300 then http_errors = http_errors + 1 end
    end
    local retries = 0
    for _, d in ipairs(report.decisions) do retries = retries + math.max(0, d.requests - 1) end
    local moves = 0
    for _, g in ipairs(report.games) do moves = moves + g.moves end
    return {
        games = #report.games,
        moves = moves,
        requests = #report.requests,
        replies_checked = replies,
        legal_replies = legal,
        legal_action_rate = replies > 0 and legal / replies or nil,
        retries = retries,
        http_errors = http_errors,
        decisions = #report.decisions,
        latency_ms_mean = #latencies > 0 and math.floor(total / #latencies + 0.5) or nil,
        latency_ms_p50 = #latencies > 0 and percentile(latencies, 0.5) or nil,
        latency_ms_p95 = #latencies > 0 and percentile(latencies, 0.95) or nil,
        latency_ms_max = latencies[#latencies],
    }
end

--- CSV of decisions (no free text from the model, only numbers and names).
function M.decisions_csv(report)
    local lines = { "game,decision,requests,latency_ms" }
    for i, d in ipairs(report.decisions) do
        lines[#lines + 1] = string.format("%d,%d,%d,%d", d.game, i, d.requests, d.latency_ms)
    end
    return table.concat(lines, "\n") .. "\n"
end

--- Play the games. Returns the report table (also includes `summary`).
-- `runner` defaults to the curl-free helper above; specs pass a mock.
function M.play(opts, runner)
    runner = runner or M.default_runner
    local harness = require("tests.harness.tictactoe")
    local transport = M.new_transport(opts, runner)
    local session = harness.boot({ model = transport })
    M.encode = JSON.encode -- the mocked TTS JSON goes away at shutdown; keep the encoder for write_report
    local report = { games = {}, decisions = {}, requests = transport.requests,
        meta = { headless = true, tts = "none (headless harness, mocked TTS)", model = opts.model,
            model_version = opts.model_version or "not recorded", endpoint_type = opts.endpoint_type,
            endpoint_host = opts.endpoint:match("^https?://([^/]+)"), games_requested = opts.games } }
    local ok, err = pcall(function()
        _G.onLoad("")
        session.advance(0)
        session.edit("mm_base_url", opts.endpoint)
        session.edit("mm_model", opts.model)
        session.edit("mm_timeout", tostring(opts.timeout))
        harness.make_ai(session, "White")
        harness.make_ai(session, "Red")
        transport.game = 1
        session.click("mm_ttt_ai")
        for g = 1, opts.games do
            transport.game = g -- before the click: with a synchronous model the whole game may start inside it
            if g > 1 then session.click("mm_ttt_new") end
            local started, capped = #transport.requests, false
            for _ = 1, 400 do
                local info = harness.state_of(session)
                if info.status ~= "playing" then break end
                if #transport.requests - started >= opts.max_requests then capped = true break end
                if session.ui.attributes.mm_ttt_retry and session.ui.attributes.mm_ttt_retry.active == "true" then
                    session.click("mm_ttt_retry")
                end
                session.advance(0.1)
            end
            session.advance(0)
            local info, board = harness.state_of(session)
            local moves = 0
            for c = 1, 9 do if board[c] ~= "" then moves = moves + 1 end end
            local tb = harness.table_board(session)
            local matches = true
            for c = 1, 9 do if tb[c] ~= board[c] then matches = false end end
            report.games[g] = { game = g, status = info.status == "playing" and "unfinished" or info.status,
                winner = info.winner ~= "" and info.winner or nil, moves = moves, table_matches = matches,
                stopped_by_request_cap = capped or nil, status_text = session.ui.values.mm_ttt_status }
        end
        local save_text = _G.onSave()
        report.leaks = { key_shaped_in_save = key_shaped(save_text) and 1 or 0 }
    end)
    session.shutdown()
    if not ok then
        report.error = redact(err)
    end
    report.decisions = M.build_decisions(transport.requests)
    report.summary = M.summarise(report)
    report.leaks = report.leaks or {}
    return report
end

--- Write `<out>` (JSON) and `<out minus .json>.csv`. Refuses (and writes
-- nothing) if the encoded report contains anything key-shaped.
-- Returns (true, json_path, csv_path) or (nil, message).
function M.write_report(report, out)
    local text = M.encode(report)
    if key_shaped(text) then return nil, "refusing to write: the report contains something key-shaped" end
    local dir = out:match("^(.*)[/\\][^/\\]*$")
    if dir and dir ~= "" then
        os.execute((package.config:sub(1, 1) == "\\" and 'mkdir "' or 'mkdir -p "') .. dir .. '" '
            .. (package.config:sub(1, 1) == "\\" and "2>NUL" or "2>/dev/null"))
    end
    local f, err = io.open(out, "wb")
    if not f then return nil, "cannot write " .. redact(err) end
    f:write(text, "\n")
    f:close()
    local csv_path = out:gsub("%.json$", "") .. ".csv"
    local c, cerr = io.open(csv_path, "wb")
    if not c then return nil, "cannot write " .. redact(cerr) end
    c:write(M.decisions_csv(report))
    c:close()
    return true, out, csv_path
end

return M
