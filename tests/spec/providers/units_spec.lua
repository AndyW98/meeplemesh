-- Unit tests (mocked) for the provider building blocks: JSON stub and codec,
-- error classification and redaction, schema validation, OpenAI parsing.

local tts = require("tts")
local h = require("tests.spec.providers.helpers")

describe("tests/stubs/tts.lua JSON (MOCK) and sdk/providers/codec.lua", function()
    local codec

    before_each(function()
        tts.install()
        codec = require("sdk.providers.codec")
        codec.set_json(nil)
    end)
    after_each(function() tts.uninstall() end)

    it("round-trips nested tables, unicode and escapes", function()
        local value = { a = { 1, 2.5, "x\n\"y\"" }, b = true, c = { d = "é ☃" }, e = -3 }
        local text = JSON.encode(value)
        assert.equal('{"a":[1,2.5,"x\\n\\"y\\""],"b":true,"c":{"d":"é ☃"},"e":-3}', text)
        assert.same(value, JSON.decode(text))
        assert.equal("☃€", JSON.decode('"\\u2603\\u20ac"'))
        assert.equal("😀", JSON.decode('"\\ud83d\\ude00"'))
        assert.same({ x = {} , y = {} }, JSON.decode('{"x":{},"y":[], "z":null}'))
        assert.equal(1e-3, JSON.decode("1e-3"))
        assert.equal("\1", JSON.decode(JSON.encode("\1")))
    end)

    it("raises on malformed input and unencodable values", function()
        for _, bad in ipairs({ "{", "[1,]", '{"a" 1}', "tru", '"\\q"', '"abc', "1 2", "{1:2}", '"\\u12"', "[1 2]" }) do
            assert.has_error(function() JSON.decode(bad) end)
        end
        assert.has_error(function() JSON.decode(5) end)
        assert.has_error(function() JSON.encode({ f = print }) end)
        assert.has_error(function() JSON.encode(0 / 0) end)
        assert.has_error(function() JSON.encode({ [true] = 1 }) end)
    end)

    it("codec never raises and treats null or garbage as failure", function()
        assert.equal('{"a":1}', codec.encode({ a = 1 }))
        assert.is_nil((codec.encode({ f = print })))
        assert.same({ a = 1 }, codec.decode('{"a":1}'))
        assert.is_nil((codec.decode("null")))
        assert.is_nil((codec.decode("{oops")))
        assert.is_nil((codec.decode(nil)))
    end)

    it("codec reports a missing JSON global and accepts a replacement", function()
        tts.uninstall()
        local _, reason = codec.decode("{}")
        assert.equal("JSON is not available", reason)
        assert.is_nil((codec.encode({})))
        codec.set_json({ encode = function() return "E" end, decode = function() return { "D" } end })
        assert.equal("E", codec.encode({}))
        assert.same({ "D" }, codec.decode("x"))
        codec.set_json(nil)
        tts.install()
    end)
end)

describe("sdk/providers/errors.lua", function()
    local errors = require("sdk.providers.errors")

    it("classifies HTTP status codes", function()
        local cases = { [401] = "auth", [403] = "auth", [429] = "rate_limit", [500] = "server", [502] = "server",
            [503] = "server", [400] = "invalid_config", [404] = "invalid_config", [422] = "invalid_config",
            [0] = "network", [302] = "malformed" }
        for status, class in pairs(cases) do
            assert.equal(class, errors.class_for_status(status), "status " .. status)
        end
    end)

    it("marks only network, timeout, rate_limit and server as retriable", function()
        for class in pairs(errors.CLASSES) do
            local e = errors.new(class, "m")
            local expected = class == "network" or class == "timeout" or class == "rate_limit" or class == "server"
            assert.equal(expected, e.retriable, class)
        end
        assert.has_error(function() errors.new("bogus", "m") end)
    end)

    it("redacts secrets, bearer tokens and key shapes, then truncates", function()
        local msg = errors.redact("key " .. h.KEY .. " and Bearer abc.def-123 and sk-zzzz1234", { h.KEY, "", nil })
        assert.is_nil(string.find(msg, h.KEY, 1, true))
        assert.is_nil(string.find(msg, "abc.def", 1, true))
        assert.is_nil(string.find(msg, "zzzz1234", 1, true))
        assert.truthy(string.find(msg, "[REDACTED]", 1, true))
        local long = errors.new("server", string.rep("a", 1000) .. h.KEY, { h.KEY })
        assert.is_true(#long.message <= 303)
        local e = errors.from_status(401, "Incorrect API key provided: " .. h.KEY, { h.KEY })
        assert.equal("auth", e.class)
        assert.equal(401, e.status)
        assert.is_nil(string.find(e.message, h.KEY, 1, true))
        assert.is_nil(string.find(e.message, string.sub(h.KEY, 1, 12), 1, true))
    end)

    it("masks sk- key shapes only at a word start", function()
        local changed = { "sk-abc123", "key sk-abc123", "key=sk-abc123", '{"k":"sk-abc123"}', "(sk-abc123)",
            "url?key=sk-abc123&x=1" }
        for _, s in ipairs(changed) do
            local out = errors.redact(s, nil)
            assert.is_nil(string.find(out, "abc123", 1, true), s)
            assert.truthy(string.find(out, "[REDACTED]", 1, true), s)
        end
        local unchanged = { "task-runner", "risk-v2", "whisk-large", "deepseek-v4", "Desk-lamp" }
        for _, s in ipairs(unchanged) do
            assert.equal(s, errors.redact(s, nil), s)
        end
    end)

    it("recognises sensitive header names", function()
        for _, n in ipairs({ "Authorization", "x-api-key", "X-Auth-Token", "api_secret", "Cookie" }) do
            assert.is_true(errors.is_sensitive_header(n), n)
        end
        for _, n in ipairs({ "Content-Type", "HTTP-Referer", "X-Title" }) do
            assert.is_false(errors.is_sensitive_header(n), n)
        end
    end)
end)

describe("sdk/providers/schema.lua", function()
    local schema = require("sdk.providers.schema")
    local S = h.ACTION_SCHEMA

    it("accepts valid actions", function()
        assert.is_true(schema.validate(S, { action = "move", target = 3 }))
        assert.is_true(schema.validate(S, { action = "pass", say = "hi" }))
        assert.is_true(schema.validate({ type = "number" }, 2))
        assert.is_true(schema.validate({ type = { "string", "boolean" } }, true))
        assert.is_true(schema.validate({ type = "array", items = { type = "string" }, maxItems = 2 }, { "a" }))
        assert.is_true(schema.validate({ type = "array" }, {}))
        assert.is_true(schema.validate({ type = "object", additionalProperties = { type = "integer" } }, { x = 1 }))
        assert.is_true(schema.validate({ const = "x" }, "x"))
    end)

    it("reports every violation with a path", function()
        local function problems(s, v)
            local ok, out = schema.validate(s, v)
            assert.is_false(ok)
            return table.concat(out, "; ")
        end
        assert.matches("%$%.action: required", problems(S, { target = 1 }))
        assert.matches("not an allowed value", problems(S, { action = "fly" }))
        assert.matches("%$%.target: expected integer, got number", problems(S, { action = "move", target = 1.5 }))
        assert.matches("above maximum", problems(S, { action = "move", target = 10 }))
        assert.matches("below minimum", problems(S, { action = "move", target = 0 }))
        assert.matches("%$%.extra: not allowed", problems(S, { action = "pass", extra = 1 }))
        assert.matches("too long", problems(S, { action = "pass", say = string.rep("x", 81) }))
        assert.matches("expected object, got string", problems(S, "move"))
        assert.matches("expected object, got array", problems(S, { 1, 2 }))
        assert.matches("too short", problems({ type = "string", minLength = 2 }, "a"))
        assert.matches("at least 1", problems({ type = "array", minItems = 1 }, {}))
        assert.matches("at most 1", problems({ type = "array", maxItems = 1 }, { 1, 2 }))
        assert.matches("%$%[2%]: expected string", problems({ type = "array", items = { type = "string" } }, { "a", 2 }))
        assert.matches("must be", problems({ const = "x" }, "y"))
        assert.matches("missing", problems({ type = "string" }, nil))
        assert.matches("got function", problems({ type = "string" }, print))
    end)

    it("stops on deep nesting and limits the number of messages", function()
        local deep = {}
        local cur = deep
        for _ = 1, 40 do cur.a = {}; cur = cur.a end
        local self_schema = { type = "object" }
        self_schema.properties = { a = self_schema }
        local ok, out = schema.validate(self_schema, deep)
        assert.is_false(ok)
        assert.matches("nested too deeply", out[1])
        local many = {}
        for i = 1, 30 do many["k" .. i] = i end
        local _, out2 = schema.validate({ type = "object", additionalProperties = false }, many)
        assert.equal(10, #out2)
    end)
end)

describe("sdk/providers/openai.lua", function()
    local openai, errors_mod

    before_each(function()
        tts.install()
        openai = require("sdk.providers.openai")
        errors_mod = require("sdk.providers.errors")
    end)
    after_each(function() tts.uninstall() end)

    local function cfg(o)
        local c = { base_url = "http://127.0.0.1:8080/v1/", model = "m", headers = {} }
        for k, v in pairs(o or {}) do c[k] = v end
        return c
    end

    it("builds a non-streaming chat completion with optional key and headers", function()
        local req = assert(openai.build_request(cfg({ api_key = h.KEY, headers = { ["X-Title"] = "MM" } }),
            { { role = "system", content = "s" }, { role = "user", content = "u" } }, { temperature = 0.2 }))
        assert.equal("http://127.0.0.1:8080/v1/chat/completions", req.url)
        assert.equal("POST", req.method)
        assert.equal("Bearer " .. h.KEY, req.headers.Authorization)
        assert.equal("MM", req.headers["X-Title"])
        assert.equal("application/json", req.headers["Content-Type"])
        local body = JSON.decode(req.body)
        assert.same({ model = "m", stream = false, temperature = 0.2,
            messages = { { role = "system", content = "s" }, { role = "user", content = "u" } } }, body)
        assert.is_nil(string.find(req.body, h.KEY, 1, true))
        local no_key = assert(openai.build_request(cfg(), { { role = "user", content = "u" } }))
        assert.is_nil(no_key.headers.Authorization)
    end)

    it("offers the schema as a forced function tool, or JSON mode without tools", function()
        local msgs = { { role = "user", content = "u" } }
        local body = JSON.decode(assert(openai.build_request(cfg(), msgs, { schema = h.ACTION_SCHEMA })).body)
        assert.equal("submit_action", body.tools[1]["function"].name)
        assert.same(h.ACTION_SCHEMA.required, body.tools[1]["function"].parameters.required)
        assert.equal("submit_action", body.tool_choice["function"].name)
        body = JSON.decode(assert(openai.build_request(cfg({ tool_calls = false }), msgs,
            { schema = h.ACTION_SCHEMA, json_mode = true })).body)
        assert.is_nil(body.tools)
        assert.equal("json_object", body.response_format.type)
        body = JSON.decode(assert(openai.build_request(cfg(), msgs, { schema = h.ACTION_SCHEMA, tools = false })).body)
        assert.is_nil(body.tools)
        assert.is_nil(body.response_format)
    end)

    it("rejects bad messages and schemas as invalid_config", function()
        for _, msgs in ipairs({ {}, "x", { { role = "robot", content = "x" } }, { { role = "user", content = 5 } } }) do
            local req, err = openai.build_request(cfg(), msgs, {})
            assert.is_nil(req)
            assert.equal("invalid_config", err.class)
        end
        local _, err = openai.build_request(cfg(), { { role = "user", content = "u" } }, { schema = "x" })
        assert.equal("invalid_config", err.class)
        local _, err2 = openai.build_request(cfg(), { { role = "user", content = "u" } }, { temperature = print })
        assert.equal("invalid_config", err2.class)
    end)

    local function parse(reply, opts)
        local body = reply.body or JSON.encode(reply.json)
        return openai.parse_response(body, opts)
    end

    it("parses plain text replies", function()
        local r = assert(parse(h.chat_reply("hello")))
        assert.equal("hello", r.content)
        assert.equal("served-model", r.model)
        assert.equal(6, r.usage.total_tokens)
        local parts = { status = 200, json = { choices = { { message = { content = { { type = "text", text = "a" },
            { type = "text", text = "b" } } } } } } }
        assert.equal("ab", assert(parse(parts)).content)
        local tool_only = assert(parse(h.tool_reply('{"action":"pass"}')))
        assert.equal("submit_action", tool_only.tool_call.name)
    end)

    it("validates structured output from a tool call", function()
        local r = assert(parse(h.tool_reply('{"action":"move","target":4}'), { schema = h.ACTION_SCHEMA }))
        assert.same({ action = "move", target = 4 }, r.action)
        assert.equal("tool_call", r.source)
        local obj = { status = 200, json = { choices = { { message = { tool_calls = { { ["function"] = {
            name = "other", arguments = { action = "pass" } } } } } } } } }
        assert.same({ action = "pass" }, assert(parse(obj, { schema = h.ACTION_SCHEMA })).action)
    end)

    it("falls back to JSON in the text, with or without code fences", function()
        local texts = {
            '{"action":"pass"}',
            '```json\n{"action":"pass"}\n```',
            'Sure! Here you go: {"action":"pass","say":"a } brace"} hope that helps {not json}',
            'noise {bad} then {"action":"pass"}',
        }
        for _, t in ipairs(texts) do
            local r = assert(parse(h.chat_reply(t), { schema = h.ACTION_SCHEMA }), t)
            assert.equal("pass", r.action.action)
            assert.equal("text", r.source)
        end
        assert.is_nil(openai.extract_json(nil))
        assert.is_nil(openai.extract_json("{ unterminated"))
    end)

    it("turns invalid output into typed errors, never executing it", function()
        local executed = false
        _G.__mm_pwned = function() executed = true end
        local cases = {
            { h.tool_reply('__mm_pwned()'), "malformed" },
            { h.tool_reply('{"action":"fly"}'), "malformed" },
            { h.chat_reply('return __mm_pwned()'), "malformed" },
            { h.chat_reply('{"action":"move","target":"__mm_pwned()"}'), "malformed" },
            { h.chat_reply(''), "empty" },
            { { status = 200, json = { choices = { { message = { role = "assistant" } } } } }, "empty" },
        }
        for i, case in ipairs(cases) do
            local r, err = parse(case[1], { schema = h.ACTION_SCHEMA })
            assert.is_nil(r, "case " .. i)
            assert.equal(case[2], err.class, "case " .. i)
        end
        local _, err = parse(h.tool_reply('{"action":"fly","x":1}'), { schema = h.ACTION_SCHEMA })
        assert.is_table(err.details)
        assert.equal(2, #err.details)
        assert.is_false(executed)
        _G.__mm_pwned = nil
    end)

    it("classifies malformed, empty, refusal and in-body errors", function()
        local cases = {
            { { body = "" }, "empty" },
            { { body = "<html>oops</html>" }, "malformed" },
            { { body = "[1,2]" }, "malformed" },
            { { json = { object = "x" } }, "malformed" },
            { { json = { choices = {} } }, "empty" },
            { { json = { choices = { "x" } } }, "malformed" },
            { h.chat_reply(""), "empty" },
            { h.chat_reply(nil, { refusal = "I can't help with that." }), "refusal" },
            { { json = { choices = { { message = { content = "" }, finish_reason = "content_filter" } } } }, "refusal" },
            { { json = { error = { message = "slow down", code = 429 } } }, "rate_limit" },
            { { json = { error = { message = "bad key " .. h.KEY, type = "authentication_error" } } }, "auth" },
            { { json = { error = { message = "x", type = "rate_limit_exceeded" } } }, "rate_limit" },
            { { json = { error = "boom" } }, "server" },
        }
        for i, case in ipairs(cases) do
            local r, err = parse(case[1], {})
            assert.is_nil(r, "case " .. i)
            assert.equal(case[2], err.class, "case " .. i)
            assert.is_nil(string.find(err.message, h.KEY, 1, true))
        end
    end)

    it("extracts short messages from error bodies", function()
        assert.equal("m1", openai.error_message('{"error":{"message":"m1"}}'))
        assert.equal("m2", openai.error_message('{"error":"m2"}'))
        assert.equal("m3", openai.error_message('{"message":"m3"}'))
        assert.is_nil(openai.error_message("<html>"))
        assert.is_nil(openai.error_message(nil))
        assert.is_truthy(errors_mod)
    end)
end)
