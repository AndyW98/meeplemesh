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
        assert.same({ found = false, blocked = false, incompatible = false, error = "Cannot connect to destination host" }, result)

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

    it("times out a probe that never answers and ignores the late reply", function()
        local c = client_mod.new()
        local results = {}
        c:probe(nil, function(r) results[#results + 1] = r end)
        env.wait:advance(client_mod.TIMEOUT_S)
        assert.is_true(env.requests[1].disposed)
        env:respond(1, { response_code = 200, text = status_json() }) -- late: ignored
        for i = 2, 4 do env:respond(i, { is_error = true, error = "x" }) end
        assert.equal(1, #results)
        assert.is_false(results[1].found)
        assert.equal("timeout", results[1].error)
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
