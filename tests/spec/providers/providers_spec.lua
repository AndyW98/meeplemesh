-- Tests (mocked) for sdk/providers.lua: request lifecycle, retries, timeouts,
-- stale/duplicate responses, cancellation, connection test, transports and
-- secret handling. Everything runs against the MOCK transport or the MOCK
-- WebRequest stub; nothing here has run in TTS.

local tts = require("tts")
local h = require("tests.spec.providers.helpers")

local USER = { { role = "user", content = "Your move." } }

describe("sdk/providers", function()
    local env, providers, mock_transport, mock

    before_each(function()
        env = tts.install()
        providers = require("sdk.providers")
        mock_transport = require("sdk.providers.mock_transport")
        mock = mock_transport.new()
        providers.set_transport(mock)
        providers.set_clock(function() return env.wait.now end)
    end)

    after_each(function()
        providers.set_transport(nil)
        providers.set_clock(nil)
        tts.uninstall()
    end)

    local function request(config, opts)
        local p = assert(providers.new(config or h.config()))
        local calls = {}
        local handle = p:request(USER, opts, function(r) calls[#calls + 1] = r end)
        return calls, handle, p
    end

    describe("config validation", function()
        local bad = {
            "not a table",
            { model = "m" },
            { base_url = "ftp://x/v1", model = "m" },
            { base_url = "https://", model = "m" },
            { base_url = "https://h/v1 x", model = "m" },
            { base_url = "https://h/v1?key=abc", model = "m" },
            { base_url = "https://user:pw@h/v1", model = "m" },
            { base_url = "https://h/v1", model = "" },
            { base_url = "https://h/v1", model = "m", api_key = 5 },
            { base_url = "https://h/v1", model = "m", api_key = "a b" },
            { base_url = "https://h/v1", model = "m", headers = "x" },
            { base_url = "https://h/v1", model = "m", headers = { ["bad name"] = "v" } },
            { base_url = "https://h/v1", model = "m", headers = { ["X-A"] = "v\r\nInjected: 1" } },
            { base_url = "https://h/v1", model = "m", headers = { ["X-A"] = 5 } },
            { base_url = "https://h/v1", model = "m", timeout_s = 0 },
            { base_url = "https://h/v1", model = "m", timeout_s = 601 },
            { base_url = "https://h/v1", model = "m", timeout_s = "5" },
            { base_url = "https://h/v1", model = "m", max_retries = 1.5 },
            { base_url = "https://h/v1", model = "m", max_retries = 9 },
            { base_url = "https://h/v1", model = "m", tool_calls = "yes" },
        }
        for i, c in ipairs(bad) do
            it("rejects bad config #" .. i .. " as invalid_config, without sending", function()
                local p, err = providers.new(c)
                assert.is_nil(p)
                assert.equal("invalid_config", err.class)
                local got
                providers.test_connection(c, function(r) got = r end)
                assert.is_false(got.ok)
                assert.equal("invalid_config", got.error.class)
                assert.equal(0, mock:count())
            end)
        end

        it("never echoes a bad key in the error", function()
            local key = h.KEY .. " oops"
            local _, err = providers.new(h.config({ api_key = key }))
            assert.is_nil(string.find(err.message, h.KEY, 1, true))
        end)

        it("treats an empty key as no key", function()
            assert.is_false(providers.safe_settings(h.config({ api_key = "" })).has_api_key)
            assert.is_nil(providers.safe_settings({}))
        end)
    end)

    describe("request", function()
        it("returns the reply, model, attempts and latency", function()
            mock:queue(h.chat_reply("hi"))
            local calls, handle = request()
            assert.equal(1, #calls)
            assert.is_true(calls[1].ok)
            assert.equal("hi", calls[1].content)
            assert.equal("served-model", calls[1].model)
            assert.equal(1, calls[1].attempts)
            assert.equal(0, calls[1].latency_ms)
            assert.is_true(handle.is_done())
            assert.is_false(handle.cancel())
        end)

        it("returns validated structured actions", function()
            mock:queue(h.tool_reply('{"action":"move","target":2}'))
            local calls = request(nil, { schema = h.ACTION_SCHEMA })
            assert.same({ action = "move", target = 2 }, calls[1].action)
            assert.equal("tool_call", calls[1].source)
        end)

        it("accepts (messages, callback) without opts", function()
            mock:queue(h.chat_reply("x"))
            local p = assert(providers.new(h.config()))
            local got
            p:request(USER, function(r) got = r end)
            assert.is_true(got.ok)
        end)

        it("reports bad messages once, without sending", function()
            local p = assert(providers.new(h.config()))
            local calls = {}
            local handle = p:request({}, {}, function(r) calls[#calls + 1] = r end)
            assert.equal(1, #calls)
            assert.equal("invalid_config", calls[1].error.class)
            assert.is_false(handle.cancel())
            assert.is_true(handle.is_done())
            assert.is_false(handle.is_cancelled())
            assert.equal(0, handle.attempts())
            assert.equal(0, mock:count())
        end)

        it("measures latency with the clock", function()
            mock:queue({ status = 200, json = h.chat_reply("x").json, delay = 2.5 })
            local calls = request()
            env.wait:advance(2.5)
            assert.equal(2500, calls[1].latency_ms)
        end)
    end)

    describe("error classes and retries", function()
        local cases = {
            { reply = { error = "Connection refused" }, class = "network" },
            { reply = { status = 401, json = { error = { message = "bad key" } } }, class = "auth" },
            { reply = { status = 403 }, class = "auth" },
            { reply = { status = 429 }, class = "rate_limit" },
            { reply = { status = 500 }, class = "server" },
            { reply = { status = 503, body = "<html>down</html>" }, class = "server" },
            { reply = { status = 404 }, class = "invalid_config" },
            { reply = { status = 200, body = "{oops" }, class = "malformed" },
            { reply = { status = 200, body = "" }, class = "empty" },
            { reply = h.chat_reply(nil, { refusal = "no" }), class = "refusal" },
            { reply = { status = 0 }, class = "network" },
        }
        for _, case in ipairs(cases) do
            it("classifies " .. case.class .. " and retries only if retriable", function()
                local retriable = ({ network = true, server = true, rate_limit = true })[case.class] == true
                mock.default = case.reply
                local calls = request(h.config({ max_retries = 2 }))
                env.wait:advance(1)  -- first backoff: 1 s
                env.wait:advance(2)  -- second backoff: 2 s
                env.wait:advance(10)
                assert.equal(1, #calls)
                assert.is_false(calls[1].ok)
                assert.equal(case.class, calls[1].error.class)
                assert.equal(retriable, calls[1].error.retriable)
                assert.equal(retriable and 3 or 1, mock:count())
                assert.equal(retriable and 3 or 1, calls[1].attempts)
            end)
        end

        it("recovers when a retry succeeds", function()
            mock:queue({ status = 502 }, { error = "reset" }, h.chat_reply("ok"))
            local calls = request()
            assert.equal(0, #calls)
            env.wait:advance(0.99)
            assert.equal(1, mock:count())
            env.wait:advance(0.01)
            assert.equal(2, mock:count())
            env.wait:advance(2)
            assert.equal(1, #calls)
            assert.is_true(calls[1].ok)
            assert.equal(3, calls[1].attempts)
        end)

        it("bounds backoff, honours Retry-After up to the cap", function()
            mock:queue({ status = 429, retry_after = 5 }, { status = 429, retry_after = 999 }, h.chat_reply("ok"))
            local calls = request(h.config({ max_retries = 5 }))
            env.wait:advance(4.9)
            assert.equal(1, mock:count())
            env.wait:advance(0.1)
            assert.equal(2, mock:count())
            env.wait:advance(7.9)
            assert.equal(2, mock:count())
            env.wait:advance(0.1)
            assert.equal(3, mock:count())
            assert.is_true(calls[1].ok)
        end)

        it("caps exponential backoff at retry_max_s", function()
            mock.default = { status = 500 }
            local calls = request(h.config({ max_retries = 5 }))
            -- delays: 1, 2, 4, 8, 8 (cap)
            for _, d in ipairs({ 1, 2, 4, 8, 8 }) do env.wait:advance(d) end
            assert.equal(6, mock:count())
            assert.equal("server", calls[1].error.class)
        end)

        it("lets opts override retries and timeout per request", function()
            mock.default = { status = 500 }
            local calls = request(h.config({ max_retries = 3 }), { max_retries = 0 })
            assert.equal(1, mock:count())
            assert.equal("server", calls[1].error.class)
        end)

        it("retries immediately when TTS Wait is unavailable", function()
            _G.Wait = nil
            mock:queue({ status = 500 }, h.chat_reply("ok"))
            local calls = request()
            assert.is_true(calls[1].ok)
            assert.equal(2, calls[1].attempts)
        end)

        it("reports a transport that throws as network", function()
            providers.set_transport({ send = function() error("boom " .. h.KEY) end })
            local calls = request(h.config({ max_retries = 0 }))
            assert.equal("network", calls[1].error.class)
            assert.is_nil(string.find(calls[1].error.message, h.KEY, 1, true))
        end)

        it("reports a transport answering garbage as network", function()
            providers.set_transport({ send = function(_, cb) cb(nil); return { cancel = function() end } end })
            local calls = request(h.config({ max_retries = 0 }))
            assert.equal("network", calls[1].error.class)
        end)
    end)

    describe("timeouts, stale and duplicate responses (audit D7)", function()
        it("times out on the Lua side, cancels the transport and discards the late reply", function()
            mock:queue({ status = 200, json = h.chat_reply("late").json, delay = 30, ignore_cancel = true })
            local calls = request(h.config({ timeout_s = 10, max_retries = 0 }))
            env.wait:advance(10)
            assert.equal(1, #calls)
            assert.equal("timeout", calls[1].error.class)
            assert.is_true(mock.handles[1].cancelled)
            env.wait:advance(30)
            assert.equal(1, mock.handles[1].delivered)
            assert.equal(1, #calls)
        end)

        it("retries after a timeout and ignores the first attempt's late reply", function()
            mock:queue({ hold = true }, { hold = true })
            local calls = request(h.config({ timeout_s = 5, max_retries = 1 }))
            env.wait:advance(5) -- attempt 1 times out
            env.wait:advance(1) -- backoff
            assert.equal(2, mock:count())
            mock:deliver(1, h.chat_reply("stale"))
            assert.equal(0, #calls)
            mock:deliver(2, h.chat_reply("fresh"))
            assert.equal(1, #calls)
            assert.equal("fresh", calls[1].content)
        end)

        it("calls back once for duplicate responses", function()
            mock:queue({ status = 200, json = h.chat_reply("a").json, duplicate = true })
            local calls = request()
            assert.equal(1, #calls)
            assert.equal(2, mock.handles[1].delivered)
            mock:queue({ status = 200, json = h.chat_reply("b").json, duplicate = true, delay = 1 })
            calls = request()
            env.wait:advance(1)
            assert.equal(1, #calls)
        end)

        it("stops the timeout timer once answered", function()
            mock:queue({ status = 200, json = h.chat_reply("x").json, delay = 1 })
            local calls = request(h.config({ timeout_s = 3 }))
            env.wait:advance(1)
            env.wait:advance(10)
            assert.equal(1, #calls)
            assert.is_true(calls[1].ok)
            assert.is_nil(next(env.wait.pending))
        end)
    end)

    describe("cancel", function()
        it("never calls back and best-effort cancels the transport", function()
            mock:queue({ status = 200, json = h.chat_reply("x").json, delay = 5, ignore_cancel = true })
            local calls, handle = request()
            assert.is_true(handle.cancel())
            assert.is_true(handle.is_cancelled())
            assert.is_true(mock.handles[1].cancelled)
            env.wait:advance(5)
            assert.equal(0, #calls)
            assert.is_false(handle.cancel())
            assert.is_nil(next(env.wait.pending))
        end)

        it("cancels during backoff without sending again", function()
            mock.default = { status = 500 }
            local calls, handle = request()
            assert.equal(1, handle.attempts())
            handle.cancel()
            env.wait:advance(100)
            assert.equal(1, mock:count())
            assert.equal(0, #calls)
        end)
    end)

    describe("test_connection", function()
        it("reports success, latency and the endpoint's model", function()
            mock:queue({ status = 200, json = h.chat_reply("OK").json, delay = 0.25 })
            local results = {}
            providers.test_connection(h.config({ api_key = nil }), function(r) results[#results + 1] = r end)
            env.wait:advance(0.25)
            assert.same({ { ok = true, latency_ms = 250, model = "served-model" } }, results)
            local body = JSON.decode(mock.requests[1].body)
            assert.equal("test-model", body.model)
            assert.is_nil(body.max_tokens)
        end)

        local classes = {
            { { status = 401 }, "auth" }, { { status = 429 }, "rate_limit" }, { { status = 500 }, "server" },
            { { error = "refused" }, "network" }, { { status = 200, body = "x" }, "malformed" },
            { { status = 200, body = "" }, "empty" }, { h.chat_reply(nil, { refusal = "no" }), "refusal" },
            { { hold = true }, "timeout" }, { { status = 404 }, "invalid_config" },
        }
        for _, case in ipairs(classes) do
            it("reports " .. case[2] .. " once, without retrying or echoing the key", function()
                mock:queue(case[1])
                local results = {}
                providers.test_connection(h.config({ timeout_s = 5 }), function(r) results[#results + 1] = r end)
                env.wait:advance(5)
                env.wait:advance(60)
                assert.equal(1, #results)
                assert.is_false(results[1].ok)
                assert.equal(case[2], results[1].error.class)
                assert.is_string(results[1].error.message)
                assert.equal(1, mock:count())
                assert.is_nil(string.find(h.dump(results), h.KEY, 1, true))
            end)
        end
    end)

    describe("connector proxy / keyless local endpoint (#37; plain HTTP untested, audit D9)", function()
        it("sends no Authorization header when api_key is nil", function()
            mock:queue(h.chat_reply("OK"))
            local got
            providers.test_connection({ base_url = "http://127.0.0.1:8765/v1", model = "local" },
                function(r) got = r end)
            assert.is_true(got.ok)
            assert.equal("http://127.0.0.1:8765/v1/chat/completions", mock.requests[1].url)
            assert.is_false(mock.requests[1].has_authorization)
            assert.is_nil(mock.requests[1].headers.Authorization)
        end)
    end)

    describe("default WebRequest transport (MOCK WebRequest stub)", function()
        before_each(function() providers.set_transport(nil) end)

        it("calls WebRequest.custom with JSON body, headers and download=true", function()
            local calls = request(h.config({ headers = { ["X-Title"] = "MeepleMesh" } }))
            assert.equal(1, #env.requests)
            local r = env.requests[1]
            assert.equal("https://api.example.invalid/v1/chat/completions", r.url)
            assert.equal("POST", r.method)
            assert.is_true(r.download)
            assert.equal("Bearer " .. h.KEY, r.headers.Authorization)
            assert.equal("application/json", r.headers["Content-Type"])
            assert.equal("MeepleMesh", r.headers["X-Title"])
            assert.equal("test-model", JSON.decode(r.data).model)
            env:respond(1, { response_code = 200, text = JSON.encode(h.chat_reply("hey").json) })
            assert.equal("hey", calls[1].content)
        end)

        it("maps is_error to network and response_code to HTTP classes (WR-5, WR-7)", function()
            local calls = request(h.config({ max_retries = 0 }))
            env:respond(1, { is_error = true, error = "Cannot connect to destination host" })
            assert.equal("network", calls[1].error.class)
            calls = request(h.config({ max_retries = 1 }))
            env:respond(2, { response_code = 429, text = "{}", response_headers = { ["retry-after"] = "3" } })
            env.wait:advance(2.9)
            assert.equal(2, #env.requests)
            env.wait:advance(0.1)
            assert.equal(3, #env.requests)
            env:respond(3, { response_code = 401, text = '{"error":{"message":"Incorrect API key provided: '
                .. h.KEY .. '"}}' })
            assert.equal("auth", calls[1].error.class)
            assert.is_nil(string.find(calls[1].error.message, h.KEY, 1, true))
            assert.truthy(string.find(calls[1].error.message, "Incorrect API key", 1, true))
        end)

        it("disposes on timeout and ignores a late callback", function()
            local calls = request(h.config({ timeout_s = 2, max_retries = 0 }))
            env.wait:advance(2)
            assert.is_true(env.requests[1].disposed)
            assert.equal("timeout", calls[1].error.class)
            env:respond(1, { response_code = 200, text = JSON.encode(h.chat_reply("late").json) })
            assert.equal(1, #calls)
        end)

        it("disposes on cancel and survives a throwing dispose", function()
            local _, handle = request()
            env.requests[1].dispose = function() error("already disposed") end
            assert.is_true(handle.cancel())
        end)

        it("reports a missing or failing WebRequest as network", function()
            _G.WebRequest = nil
            local calls = request(h.config({ max_retries = 0 }))
            assert.equal("network", calls[1].error.class)
            _G.WebRequest = { custom = function() error("bad url") end }
            calls = request(h.config({ max_retries = 0 }))
            assert.equal("network", calls[1].error.class)
        end)

        it("handles a WebRequest instance without getResponseHeader", function()
            _G.WebRequest = { custom = function(_, _, _, _, _, cb)
                cb({ response_code = 200, text = JSON.encode(h.chat_reply("x").json) })
                return {}
            end }
            local calls = request()
            assert.is_true(calls[1].ok)
        end)

        it("rejects a transport without send()", function()
            assert.has_error(function() providers.set_transport({}) end)
            assert.equal(require("sdk.providers.webrequest_transport"), providers.get_transport())
        end)
    end)

    describe("secrets never leak (audit D12)", function()
        local function exercise_everything()
            local secret_cfg = h.config({ headers = { ["x-api-key"] = h.HEADER_SECRET, ["X-Title"] = "MM" },
                max_retries = 1, timeout_s = 3 })
            local results = {}
            local replies = {
                { error = "connect failed for Bearer " .. h.KEY },
                { status = 401, body = '{"error":{"message":"key ' .. h.KEY .. ' / ' .. h.HEADER_SECRET .. '"}}' },
                { status = 500, body = h.KEY },
                { status = 200, body = h.KEY },
                h.chat_reply(nil, { refusal = "refused " .. h.KEY }),
                h.tool_reply('{"action":"' .. h.KEY .. '"}'),
                { hold = true },
            }
            for _, reply in ipairs(replies) do
                mock:queue(reply, reply)
                local p = assert(providers.new(secret_cfg))
                p:request(USER, { schema = h.ACTION_SCHEMA }, function(r) results[#results + 1] = r end)
                for _ = 1, 4 do env.wait:advance(3) end
            end
            providers.test_connection(secret_cfg, function(r) results[#results + 1] = r end)
            return results, secret_cfg
        end

        it("keeps the key and secret headers out of errors, results and output", function()
            local results = exercise_everything()
            assert.equal(8, #results)
            local dumped = h.dump(results)
            assert.is_nil(string.find(dumped, h.KEY, 1, true))
            assert.is_nil(string.find(dumped, h.HEADER_SECRET, 1, true))
            assert.equal("", h.visible_output(env)) -- the provider never prints or logs
        end)

        it("keeps them out of recorded requests while proving they were sent", function()
            exercise_everything()
            assert.truthy(mock:count() > 0)
            for _, r in ipairs(mock.requests) do
                assert.is_true(r.has_authorization)
                assert.equal("[REDACTED]", r.headers.Authorization)
                assert.equal("[REDACTED]", r.headers["x-api-key"])
                assert.equal("MM", r.headers["X-Title"])
            end
            local dumped = h.dump(mock.requests)
            assert.is_nil(string.find(dumped, h.KEY, 1, true))
            assert.is_nil(string.find(dumped, h.HEADER_SECRET, 1, true))
        end)

        it("keeps them out of onSave-able settings and the provider table", function()
            local _, secret_cfg = exercise_everything()
            local p = assert(providers.new(secret_cfg))
            local saved = JSON.encode({ provider = p.settings(), safe = providers.safe_settings(secret_cfg) })
            assert.is_nil(string.find(saved, h.KEY, 1, true))
            assert.is_nil(string.find(saved, h.HEADER_SECRET, 1, true))
            assert.truthy(string.find(saved, '"has_api_key":true', 1, true))
            assert.truthy(string.find(saved, "MM", 1, true))
            assert.is_nil(string.find(h.dump(p), h.KEY, 1, true))
            assert.is_nil(string.find(h.dump(providers), h.KEY, 1, true))
            -- A Global onSave that persists provider settings (as #4 will) stays clean.
            _G.onSave = function() return JSON.encode({ provider = p.settings() }) end
            assert.is_nil(string.find(_G.onSave(), h.KEY, 1, true))
            _G.onSave = nil
        end)
    end)

    describe("mock transport (MOCK)", function()
        it("is labelled, records requests and replies with an error when unscripted", function()
            assert.is_true(mock_transport.MOCK)
            local got
            mock.send({ url = "u", method = "GET", headers = { A = "b" } }, function(r) got = r end)
            assert.equal("mock: no scripted reply", got.error)
            assert.same({ url = "u", method = "GET", headers = { A = "b" }, has_authorization = false },
                mock.requests[1])
            assert.has_error(function() mock:deliver(9) end)
            local again
            local m2 = mock_transport.new({ default = { status = 204, body = "" } })
            m2:queue({ hold = true })
            m2.send({ url = "x" }, function(r) again = r end)
            assert.is_nil(again)
            m2:deliver(1)
            assert.equal(200, again.status)
            m2.send({ url = "y" }, function(r) again = r end)
            assert.equal(204, again.status)
        end)
    end)
end)
