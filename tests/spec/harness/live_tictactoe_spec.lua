-- Offline tests for the owner-run live-model harness (tests/harness/live_tictactoe.lua).
-- MOCK: no network. The "endpoint" is the scripted model behind a fake runner;
-- tools/live/http_post.py is not started. Nothing here talks to a real model.

local live = require("tests.harness.live_tictactoe")
local harness = require("tests.harness.tictactoe")

local GOOD = { "--endpoint", "http://127.0.0.1:11434/v1", "--model", "llama3", "--endpoint-type", "local" }

local function with(extra, base)
    local out = {}
    for _, v in ipairs(base or GOOD) do out[#out + 1] = v end
    for _, v in ipairs(extra) do out[#out + 1] = v end
    return out
end

local function no_env() return nil end

-- MOCK runner: answers with the scripted model; records what it was given.
local function scripted_runner(seen, opts)
    opts = opts or {}
    local model = harness.scripted_model({ seed = 4, mistakes = opts.mistakes })
    return function(spec)
        seen[#seen + 1] = spec
        if opts.fail then return { status = 0, elapsed_ms = 7, error = opts.fail } end
        local reply
        model.send({ url = spec.url, body = spec.body }, function(r) reply = r end)
        return { status = reply.status, body = reply.body, elapsed_ms = opts.latency or 120 }
    end
end

describe("live harness argument parsing", function()
    it("accepts an explicit local endpoint without a key", function()
        local o = assert(live.parse_args(GOOD, no_env))
        assert.equal("llama3", o.model)
        assert.equal(1, o.games)
        assert.is_nil(o.key_env)
    end)

    it("refuses to run without explicit endpoint, model and endpoint type", function()
        for _, drop in ipairs({ "--endpoint", "--model", "--endpoint-type" }) do
            local args = {}
            local i = 1
            while i <= #GOOD do
                if GOOD[i] == drop then i = i + 2 else args[#args + 1] = GOOD[i]; i = i + 1 end
            end
            local o, err = live.parse_args(args, no_env)
            assert.is_nil(o)
            assert.truthy(err:find(drop, 1, true), err)
        end
        assert.is_nil((live.parse_args({}, no_env)))
        -- an empty make variable counts as missing
        assert.is_nil((live.parse_args({ "--endpoint", "", "--model", "m", "--endpoint-type", "local" }, no_env)))
    end)

    it("rejects bad numbers, unknown options, endpoints with credentials and shell characters", function()
        assert.is_nil((live.parse_args(with({ "--games", "0" }), no_env)))
        assert.is_nil((live.parse_args(with({ "--games", "99" }), no_env)))
        assert.is_nil((live.parse_args(with({ "--bogus", "1" }), no_env)))
        assert.is_nil((live.parse_args(with({ "--games" }), no_env)))
        local bad_urls = { "http://user:pw@host/v1", "ftp://host/v1", "http://h/v1?x=1", "http://h/v1;rm", "http://h/ v1" }
        for _, url in ipairs(bad_urls) do
            local o = live.parse_args({ "--endpoint", url, "--model", "m", "--endpoint-type", "local" }, no_env)
            assert.is_nil(o, url)
        end
        assert.is_nil((live.parse_args({ "--endpoint", "http://h/v1", "--model", "m;x", "--endpoint-type", "local" }, no_env)))
    end)

    it("takes the NAME of a key variable, never a key, and needs the variable to be set", function()
        local env = function(name) return name == "MM_KEY" and "secret-value" or nil end
        local o = assert(live.parse_args(with({ "--key-env", "MM_KEY" }), env))
        assert.equal("MM_KEY", o.key_env)
        local o2, err = live.parse_args(with({ "--key-env", "sk-abcdefgh12345678" }), env)
        assert.is_nil(o2)
        assert.is_nil(err:find("abcdefgh", 1, true), "the message must not echo the rejected value")
        assert.is_nil((live.parse_args(with({ "--key-env", "NOT_SET" }), env)))
        -- cloud endpoints need a key variable
        local cloud = { "--endpoint", "https://api.example.com/v1", "--model", "m", "--endpoint-type", "cloud" }
        assert.is_nil((live.parse_args(cloud, env)))
        assert.truthy(live.parse_args(with({ "--key-env", "MM_KEY" }, cloud), env))
    end)

    it("rejects key-shaped text in model fields without echoing it", function()
        local o, err = live.parse_args({ "--endpoint", "http://h/v1", "--model", "sk-abcdefgh12345678",
            "--endpoint-type", "local" }, no_env)
        assert.is_nil(o)
        assert.is_nil(err:find("abcdefgh", 1, true))
    end)
end)

describe("live harness redaction", function()
    it("removes bearer headers and key-shaped strings", function()
        local text = live.redact("failed: Authorization: Bearer abc123.def456 and sk-live_ABCDEFGH1234")
        assert.is_nil(text:find("abc123", 1, true))
        assert.is_nil(text:find("ABCDEFGH1234", 1, true))
        assert.is_false(live.key_shaped(text))
        assert.is_true(live.key_shaped("Bearer abcdefgh12345"))
        assert.is_true(live.key_shaped("sk-abcdefgh1234"))
        assert.is_false(live.key_shaped("a plain sentence"))
    end)
end)

describe("live harness games with a mock transport", function()
    local opts = { endpoint = "http://127.0.0.1:11434/v1", model = "llama3", endpoint_type = "local",
        model_version = "1.0 test", games = 3, max_requests = 80, timeout = 30, key_env = "MM_LIVE_KEY" }

    it("plays full games and reports the metrics the plan records", function()
        local seen = {}
        local report = live.play(opts, scripted_runner(seen))
        assert.is_nil(report.error)
        assert.equal(3, #report.games)
        for _, g in ipairs(report.games) do
            assert.truthy(g.status == "won" or g.status == "draw", g.status)
            assert.is_true(g.table_matches)
        end
        local s = report.summary
        assert.equal(3, s.games)
        assert.equal(1, s.legal_action_rate)
        assert.equal(0, s.http_errors)
        assert.equal(0, s.retries)
        assert.equal(120, s.latency_ms_mean)
        assert.equal(120, s.latency_ms_max)
        assert.equal(s.moves, s.decisions)
        assert.equal(s.moves, s.requests)
        assert.equal("llama3", report.meta.model)
        assert.equal("local", report.meta.endpoint_type)
        assert.equal("127.0.0.1:11434", report.meta.endpoint_host)
        assert.equal(0, report.leaks.key_shaped_in_save)
        -- the runner gets the key variable NAME and the endpoint; no key material anywhere
        assert.is_true(#seen > 0)
        for _, spec in ipairs(seen) do
            assert.equal("MM_LIVE_KEY", spec.key_env)
            assert.truthy(spec.url:find("^http://127.0.0.1:11434/v1/chat/completions"))
            assert.is_nil(spec.body:find("Authorization", 1, true))
            assert.is_nil(spec.body:find("Bearer", 1, true))
        end
    end)

    it("counts illegal replies and retries, and still finishes", function()
        local report = live.play({ endpoint = opts.endpoint, model = "m", endpoint_type = "local", games = 2,
            max_requests = 200, timeout = 30 }, scripted_runner({}, { mistakes = 40, latency = 50 }))
        local s = report.summary
        assert.is_true(s.legal_action_rate < 1)
        assert.is_true(s.legal_action_rate > 0)
        assert.is_true(s.retries > 0)
        assert.is_true(s.requests > s.moves)
        for _, g in ipairs(report.games) do assert.truthy(g.status == "won" or g.status == "draw", g.status) end
    end)

    it("stops at the request cap when the endpoint keeps failing, and records the errors redacted", function()
        local report = live.play({ endpoint = opts.endpoint, model = "m", endpoint_type = "cloud", games = 1,
            max_requests = 6, timeout = 30, key_env = "MM_LIVE_KEY" },
            scripted_runner({}, { fail = "connection refused, Authorization: Bearer abcdefgh123456" }))
        local g = report.games[1]
        assert.equal("unfinished", g.status)
        assert.is_true(report.summary.http_errors >= 1)
        assert.is_nil(report.summary.legal_action_rate)
        for _, r in ipairs(report.requests) do
            assert.is_false(live.key_shaped(r.error or ""))
        end
    end)

    it("groups retries into one decision", function()
        local d = live.build_decisions({
            { game = 1, placed = 0, latency_ms = 10 }, { game = 1, placed = 0, latency_ms = 15 },
            { game = 1, placed = 1, latency_ms = 20 }, { game = 2, placed = 0, latency_ms = 5 },
        })
        assert.equal(3, #d)
        assert.equal(2, d[1].requests)
        assert.equal(25, d[1].latency_ms)
    end)

    it("writes JSON and CSV, and refuses to write anything key-shaped", function()
        local report = live.play({ endpoint = opts.endpoint, model = "m", endpoint_type = "local", games = 1,
            max_requests = 50, timeout = 30 }, scripted_runner({}))
        local dir = os.tmpname()
        os.remove(dir)
        local out = dir .. "/nested/run.json"
        local ok, json_path, csv_path = live.write_report(report, out)
        assert.is_true(ok, tostring(json_path))
        local f = assert(io.open(json_path, "rb"))
        local text = f:read("*a")
        f:close()
        assert.truthy(text:find('"legal_action_rate"', 1, true))
        local c = assert(io.open(csv_path, "rb"))
        assert.truthy(c:read("*a"):find("^game,decision,requests,latency_ms\n"))
        c:close()
        os.remove(json_path)
        os.remove(csv_path)

        report.meta.model_version = "Bearer abcdefghijkl1234"
        local bad, message = live.write_report(report, dir .. "/nested/leak.json")
        assert.is_nil(bad)
        assert.truthy(message:find("key-shaped", 1, true))
        local none = io.open(dir .. "/nested/leak.json", "rb")
        assert.is_nil(none)
        os.remove(dir .. "/nested")
    end)
end)
