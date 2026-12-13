-- Unit tests (mocked: WebRequest, Wait and JSON from tests/stubs/tts.lua) for
-- sdk/connector/client.lua. No Connector or TTS is involved.

local tts = require("tts")

local function status_json(t)
    t = t or {}
    return JSON.encode({
        app = t.app or "meeplemesh-connector",
        api = t.api or 1,
        version = "1.4.0",
        default_provider = t.default_provider or "openai",
        key_store = "os",
        settings_url = t.settings_url or "http://127.0.0.1:47326/",
        providers = t.providers or {
            { id = "openai", label = "OpenAI", key_configured = true, default_model = "m1" },
            { id = "openrouter", label = "OpenRouter", key_configured = false },
        },
    })
end

describe("sdk.connector.client", function()
    local client_mod, env

    before_each(function()
        env = tts.install()
        package.loaded["sdk.connector.client"] = nil
        client_mod = require("sdk.connector.client")
    end)

    after_each(function()
        tts.uninstall()
    end)

    it("documents the same default port and candidates as the Connector and host_config", function()
        local host_config = require("sdk.ui.host_config")
        assert.equal(47326, client_mod.DEFAULT_PORT)
        assert.equal(client_mod.DEFAULT_PORT, host_config.CONNECTOR_DEFAULT_PORT)
        assert.same({ 47326, 47327, 47328, 47329 }, client_mod.CANDIDATE_PORTS)
        local fh = assert(io.open("connector/internal/connector/listen.go", "r"))
        local go = fh:read("*a")
        fh:close()
        assert.truthy(go:find("CandidatePorts = []int{47326, 47327, 47328, 47329}", 1, true))
    end)

    it("builds and parses Connector base URLs", function()
        assert.equal("http://127.0.0.1:47326/v1", client_mod.base_url(47326))
        assert.equal("http://127.0.0.1:47327/p/openai/v1", client_mod.base_url(47327, "openai"))
        assert.same({ 47327, "openai" }, { client_mod.parse_base_url("http://127.0.0.1:47327/p/openai/v1") })
        assert.same({ 47326 }, { client_mod.parse_base_url("http://127.0.0.1:47326/v1") })
        assert.is_nil(client_mod.parse_base_url("https://api.example.com/v1"))
        assert.is_nil(client_mod.parse_base_url("http://127.0.0.1:47326/p/a/b/v1"))
        assert.is_nil(client_mod.parse_base_url(nil))
    end)

    it("parses status: flags only, cleaned, and rejects other apps and newer APIs", function()
        local st = assert(client_mod.parse_status(status_json()))
        assert.equal("1.4.0", st.version)
        assert.equal("http://127.0.0.1:47326/", st.settings_url)
        assert.equal(2, #st.providers)
        assert.is_true(st.providers[1].key_configured)
        assert.is_false(st.providers[2].key_configured)
        assert.equal(1, #client_mod.configured(st))
        assert.same({ nil, "not_connector" }, { client_mod.parse_status(status_json({ app = "other" })) })
        assert.same({ nil, "not_connector" }, { client_mod.parse_status("{nope") })
        assert.same({ nil, "incompatible" }, { client_mod.parse_status(status_json({ api = 2 })) })
        -- A settings URL that is not on this computer is dropped; bad ids are skipped.
        local odd = assert(client_mod.parse_status(status_json({
            settings_url = "https://evil.example/",
            providers = { { id = "bad id!", label = "x", key_configured = true }, { id = "ok", key_configured = "yes" } },
        })))
        assert.is_nil(odd.settings_url)
        assert.equal(1, #odd.providers)
        assert.is_false(odd.providers[1].key_configured)
    end)

    it("probes the candidate ports in order, preferring the last known port", function()
        local c = client_mod.new()
        local result
        c:probe(47328, function(r) result = r end)
        assert.equal("http://127.0.0.1:47328/meeplemesh/status", env.requests[1].url)
        assert.equal("GET", env.requests[1].method)
        assert.is_nil(env.requests[1].headers.Authorization)
        env:respond(1, { is_error = true, error = "Cannot connect to destination host" })
        assert.equal("http://127.0.0.1:47326/meeplemesh/status", env.requests[2].url)
        env:respond(2, { response_code = 200, text = '{"app":"something-else"}' })
        assert.equal("http://127.0.0.1:47327/meeplemesh/status", env.requests[3].url)
        env:respond(3, { response_code = 200, text = status_json() })
        assert.is_true(result.found)
        assert.equal(47327, result.port)
        assert.equal(3, #env.requests)
    end)

    it("reports not found, blocked and incompatible", function()
        local c = client_mod.new()
        local result
        c:probe(nil, function(r) result = r end)
        for i = 1, 4 do env:respond(i, { is_error = true, error = "Cannot connect to destination host" }) end
        assert.same({ found = false, blocked = false, incompatible = false, waiting = false, port = 47326,
            error = "Cannot connect to destination host" }, result)

        c:probe(nil, function(r) result = r end)
        env:respond(5, { is_error = true, error = "Insecure connection not allowed" })
        for i = 6, 8 do env:respond(i, { is_error = true, error = "Cannot connect" }) end
        assert.is_true(result.blocked)

        c:probe(nil, function(r) result = r end)
        env:respond(9, { response_code = 200, text = status_json({ api = 7 }) })
        for i = 10, 12 do env:respond(i, { is_error = true, error = "x" }) end
        assert.is_true(result.incompatible)
        assert.is_false(result.found)
    end)

    local function urls()
        local list = {}
        for i, r in ipairs(env.requests) do list[i] = r.url:match(":(%d+)/") + 0 end
        return list
    end

    it("waits long on the first port and asks it again before any other port (#86)", function()
        local c = client_mod.new()
        local results, notices = {}, {}
        c:probe(nil, function(r) results[#results + 1] = r end, function(port) notices[#notices + 1] = port end)
        assert.same({ 47326 }, urls())
        -- TTS holds the request while its network prompt is open: no callback at all.
        env.wait:advance(client_mod.PROMPT_NOTICE_S - 1)
        assert.same({}, notices)
        env.wait:advance(1)
        assert.same({ 47326 }, notices) -- the caller can now say "click Allow"
        env.wait:advance(client_mod.PROMPT_TIMEOUT_S - client_mod.PROMPT_NOTICE_S - 1)
        assert.same({ 47326 }, urls()) -- a short probe timeout no longer moves on
        env.wait:advance(1)
        assert.is_true(env.requests[1].disposed)
        assert.same({ 47326, 47326 }, urls()) -- same port again, no new destination
        env.wait:advance(client_mod.PROMPT_TIMEOUT_S - 1)
        assert.same({ 47326, 47326 }, urls())
        assert.equal(0, #results)
        env.wait:advance(1)
        -- #105: still no answer, so TTS is most likely holding it for its prompt. No other
        -- port is tried: each would open one more prompt.
        assert.same({ 47326, 47326 }, urls())
        assert.equal(1, #results)
        assert.is_false(results[1].found)
        assert.is_true(results[1].waiting)
        assert.equal(47326, results[1].port)
        assert.equal("timeout", results[1].error)
        assert.same({ 47326 }, notices) -- once per probe
        env.wait:advance(200)
        assert.same({ 47326, 47326 }, urls())
        env:respond(1, { response_code = 200, text = status_json() }) -- late: ignored
        assert.equal(1, #results)
        -- the bound documented in client.lua
        assert.equal(60, client_mod.PROMPT_ATTEMPTS * client_mod.PROMPT_TIMEOUT_S)
    end)

    it("finds a Connector on the default port with one destination when the host allows late (#86)", function()
        local c = client_mod.new()
        local result
        c:probe(nil, function(r) result = r end)
        env.wait:advance(client_mod.PROMPT_TIMEOUT_S + 10) -- host reads the prompt for 40 s
        env:respond(2, { response_code = 200, text = status_json() })
        assert.is_true(result.found)
        assert.equal(47326, result.port)
        assert.same({ 47326, 47326 }, urls())
        env.wait:advance(200)
        assert.same({ 47326, 47326 }, urls())
    end)

    it("moves on at once when the first port answers without a Connector", function()
        local c = client_mod.new()
        local result, noticed = nil, false
        c:probe(nil, function(r) result = r end, function() noticed = true end)
        env.wait:advance(client_mod.PROMPT_NOTICE_S - 1)
        env:respond(1, { is_error = true, error = "Cannot connect to destination host" }) -- refused
        assert.same({ 47326, 47327 }, urls())
        env.wait:advance(client_mod.TIMEOUT_S - 1) -- past the notice time, 47327 still pending
        assert.is_false(noticed) -- the notice stops once the first port answered
        env:respond(2, { response_code = 200, text = status_json() })
        assert.equal(47327, result.port)
    end)

    it("gives the last known port the long wait, and reports not waiting after a refusal there", function()
        local c = client_mod.new()
        local result
        c:probe(47328, function(r) result = r end)
        env.wait:advance(client_mod.TIMEOUT_S)
        assert.same({ 47328 }, urls())
        env:respond(1, { is_error = true, error = "Cannot connect to destination host" })
        for i = 2, 4 do env:respond(i, { is_error = true, error = "Cannot connect to destination host" }) end
        assert.same({ 47328, 47326, 47327, 47329 }, urls())
        assert.is_false(result.waiting)
        assert.equal(47328, result.port)
    end)

    it("never moves on to other ports while the first port only times out (#105)", function()
        local c = client_mod.new()
        local result
        c:probe(nil, function(r) result = r end)
        for _ = 1, client_mod.PROMPT_ATTEMPTS do env.wait:advance(client_mod.PROMPT_TIMEOUT_S) end
        assert.same({ 47326, 47326 }, urls())
        assert.is_true(result.waiting)
        assert.is_false(result.blocked)
    end)

    it("a quick re-check stops after a connection error on the first port (#105)", function()
        local c = client_mod.new()
        local result
        c:probe(nil, function(r) result = r end, nil, { quick = true })
        env:respond(1, { is_error = true, error = "Cannot connect to destination host" })
        assert.same({ 47326 }, urls())
        assert.is_false(result.found)
        assert.is_false(result.waiting)
        -- ...but goes on when another program answers on the first port
        c:probe(nil, function(r) result = r end, nil, { quick = true })
        env:respond(2, { response_code = 200, text = '{"app":"something-else"}' })
        assert.same({ 47326, 47326, 47327 }, urls())
        env:respond(3, { response_code = 200, text = status_json() })
        assert.is_true(result.found)
        assert.equal(47327, result.port)
        -- a full (non-quick) probe still tries every port after a refusal
        c:probe(nil, function() end)
        env:respond(4, { is_error = true, error = "Cannot connect to destination host" })
        assert.same({ 47326, 47326, 47327, 47326, 47327 }, urls())
    end)

    it("a new probe abandons the previous one, so it never goes on to other ports", function()
        local c = client_mod.new()
        local first, second = {}, {}
        c:probe(nil, function(r) first[#first + 1] = r end, function() first.noticed = true end)
        c:probe(nil, function(r) second[#second + 1] = r end)
        assert.is_true(env.requests[1].disposed)
        env.wait:advance(client_mod.PROMPT_NOTICE_S)
        assert.is_nil(first.noticed)
        env:respond(1, { is_error = true, error = "Cannot connect" }) -- late reply to the old probe
        assert.same({ 47326, 47326 }, urls())
        assert.equal(0, #first)
        env:respond(2, { response_code = 200, text = status_json() })
        assert.equal(1, #second)
        assert.equal(0, #first)
    end)

    it("cancel_all drops pending callbacks", function()
        local c = client_mod.new()
        local called = false
        c:probe(nil, function() called = true end)
        c:cancel_all()
        env:respond(1, { response_code = 200, text = status_json() })
        assert.is_false(called)
    end)

    it("checks a key and lists models", function()
        local c = client_mod.new()
        local check, models
        c:check(47326, "openai", true, function(r) check = r end)
        assert.equal("http://127.0.0.1:47326/meeplemesh/check?provider=openai&fresh=1", env.requests[1].url)
        env:respond(1, { response_code = 200, text = '{"provider":"openai","result":"key_rejected","message":"OpenAI rejected the key."}' })
        assert.same({ result = "key_rejected", message = "OpenAI rejected the key." }, check)

        c:check(47326, "bad id", false, function(r) check = r end)
        assert.equal("http://127.0.0.1:47326/meeplemesh/check?provider=", env.requests[2].url)
        env:respond(2, { response_code = 500, text = "oops" })
        assert.equal("error", check.result)

        c:check(47326, "openai", false, function(r) check = r end)
        env.wait:advance(client_mod.CHECK_TIMEOUT_S)
        assert.equal("timeout", check.result)

        c:models(47326, "openai", function(list) models = list end)
        env:respond(4, { response_code = 200, text = '{"models":["a","b",5]}' })
        assert.same({ "a", "b" }, models)
        c:models(47326, "openai", function(list) models = list end)
        env:respond(5, { is_error = true, error = "x" })
        assert.same({}, models)

        -- OpenRouter lists about 460 models: all of them come through.
        local ids = {}
        for i = 1, 460 do ids[i] = '"vendor/model-' .. i .. '"' end
        c:models(47326, "openrouter", function(list) models = list end)
        env:respond(6, { response_code = 200, text = '{"models":[' .. table.concat(ids, ",") .. "]}" })
        assert.equal(460, #models)
    end)

    it("recognises TTS refusal messages (heuristic until probe P04)", function()
        assert.is_true(client_mod.looks_blocked("Insecure connection not allowed"))
        assert.is_true(client_mod.looks_blocked("Cleartext HTTP traffic not permitted"))
        assert.is_false(client_mod.looks_blocked("Cannot connect to destination host"))
        assert.is_false(client_mod.looks_blocked(nil))
    end)
end)
