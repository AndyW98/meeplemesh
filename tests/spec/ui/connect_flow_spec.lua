-- Unit tests (mocked: WebRequest, Wait and JSON from tests/stubs/tts.lua; the
-- Connector's answers are canned JSON) for the guided "Connect a model" flow,
-- sdk/ui/connect_flow.lua, inside the host panel controller. Nothing here runs
-- in TTS or talks to a real Connector.

local tts = require("tts")

local userdata = require("tts").userdata -- player instances are userdata in TTS
local host = userdata({ host = true, color = "White" })
local guest = userdata({ host = false, color = "Red" })
local CANNOT_CONNECT = "Cannot connect to destination host"

local function status_json(providers, extra)
    extra = extra or {}
    return JSON.encode({
        app = "meeplemesh-connector", api = extra.api or 1, version = "1.4.0",
        default_provider = extra.default_provider or "openai", key_store = "os",
        settings_url = "http://127.0.0.1:" .. (extra.port or 47326) .. "/",
        providers = providers,
    })
end

local NO_KEY = {
    { id = "openai", label = "OpenAI", key_configured = false },
    { id = "openrouter", label = "OpenRouter", key_configured = false },
}
local WITH_KEY = {
    { id = "openai", label = "OpenAI", key_configured = true, default_model = "gpt-test" },
    { id = "openrouter", label = "OpenRouter", key_configured = true, default_model = "or-test" },
}

describe("sdk.ui.connect_flow (Connect a model)", function()
    local env, host_panel, connect_flow, client_mod, panel, flow, values, attrs

    -- Pending (unanswered) requests whose URL contains `fragment`.
    local function pending(fragment)
        local list = {}
        for i, r in ipairs(env.requests) do
            if not r.is_done and not r.disposed and (not fragment or r.url:find(fragment, 1, true)) then
                list[#list + 1] = i
            end
        end
        return list
    end

    local function respond(fragment, response)
        local list = pending(fragment)
        assert.is_true(#list > 0, "no pending request for " .. tostring(fragment))
        env:respond(list[1], response)
    end

    local function nobody_home()
        while #pending("/meeplemesh/status") > 0 do
            respond("/meeplemesh/status", { is_error = true, error = CANNOT_CONNECT })
        end
    end

    local function connector_at(port, providers, extra)
        extra = extra or {}
        extra.port = port
        while true do
            local list = pending("/meeplemesh/status")
            assert.is_true(#list > 0, "probe did not reach port " .. port)
            local r = env.requests[list[1]]
            if r.url:find(":" .. port .. "/", 1, true) then
                env:respond(list[1], { response_code = 200, text = status_json(providers, extra) })
                return
            end
            env:respond(list[1], { is_error = true, error = CANNOT_CONNECT })
        end
    end

    local function check_result(result, message)
        respond("/meeplemesh/check", { response_code = 200,
            text = JSON.encode({ provider = "openai", result = result, message = message }) })
    end

    local function make(saved_config, saved_flow)
        panel = host_panel.new({
            ui = {
                set_attribute = function(id, attr, value) attrs[id] = attrs[id] or {}; attrs[id][attr] = value end,
                set_value = function(id, value) values[id] = value end,
            },
            version = { describe = function() return "MeepleMesh test" end },
            test_connection = require("sdk.providers").test_connection,
            saved = saved_config,
        })
        flow = connect_flow.new({ saved = saved_flow })
        panel:add_section(flow:section())
        panel:render()
    end

    local function attr(id, name) return attrs[id] and attrs[id][name] end

    before_each(function()
        env = tts.install()
        for name in pairs(package.loaded) do
            if name:find("^sdk%.") then package.loaded[name] = nil end
        end
        host_panel = require("sdk.ui.host_panel")
        connect_flow = require("sdk.ui.connect_flow")
        client_mod = require("sdk.connector.client")
        values, attrs = {}, {}
        make()
        panel:toggle(host, true)
    end)

    after_each(function()
        tts.uninstall()
    end)

    it("offers three plain-language choices and opens on first use", function()
        assert.is_true(flow:on_panel_opened(panel))
        assert.equal("true", attr("mm_flow", "active"))
        assert.equal("true", attr("mm_flow_choices", "active"))
        assert.equal("false", attr("mm_flow_cloud", "active"))
        assert.equal("Local model on this computer (no key)", attr("mm_flow_choose_local", "text"))
        assert.equal("Cloud provider (uses MeepleMesh Connector)", attr("mm_flow_choose_cloud", "text"))
        assert.equal("Advanced: custom endpoint", attr("mm_flow_choose_custom", "text"))
        assert.equal(0, #env.requests) -- nothing is probed until the host picks the cloud option
    end)

    it("local and advanced choices set the mode and close the flow", function()
        panel:on_click(host, "mm_connect_open")
        panel:on_click(host, "mm_flow_choose_custom")
        assert.equal("custom", panel.config.mode)
        assert.equal("false", attr("mm_flow", "active"))
        panel:on_click(host, "mm_connect_open")
        panel:on_click(host, "mm_flow_choose_local")
        assert.equal("local", panel.config.mode)
        assert.is_false(flow:on_panel_opened(panel)) -- seen: no automatic reopening
    end)

    it("ignores other players", function()
        assert.is_false(panel:on_click(guest, "mm_connect_open"))
        assert.is_false(flow.open)
    end)

    it("state: Connector not running -> numbered steps, copyable download address, keeps polling", function()
        panel:on_click(host, "mm_connect_open")
        panel:on_click(host, "mm_flow_choose_cloud")
        assert.equal("connector", panel.config.mode)
        assert.equal("true", attr("mm_flow_cloud", "active"))
        assert.equal("Looking for the MeepleMesh Connector on this computer...", values.mm_flow_status)
        nobody_home()
        assert.equal("not_running", flow.state)
        assert.equal("The Connector is not running yet.", values.mm_flow_status)
        assert.equal(connect_flow.COLORS.warning, attr("mm_flow_status", "color"))
        assert.equal("true", attr("mm_flow_steps", "active"))
        assert.truthy(values.mm_flow_step1:find("^1%. Get the MeepleMesh Connector"))
        assert.truthy(values.mm_flow_step3:find("never enters Tabletop Simulator", 1, true))
        assert.equal(client_mod.RELEASES_URL, attr("mm_flow_url", "text"))
        assert.equal("https://github.com/AndyW98/meeplemesh/releases/latest", client_mod.RELEASES_URL)
        -- polls again after POLL_S, not before
        local n = #env.requests
        env.wait:advance(connect_flow.POLL_S - 1)
        assert.equal(n, #env.requests)
        env.wait:advance(1)
        assert.equal(n + 1, #env.requests)
        -- and stops when the flow is closed
        nobody_home()
        panel:on_click(host, "mm_flow_close")
        n = #env.requests
        env.wait:advance(60)
        assert.equal(n, #env.requests)
    end)

    it("re-checks while not running touch only the first port, so no new prompts appear (#105)", function()
        panel:on_click(host, "mm_connect_open")
        panel:on_click(host, "mm_flow_choose_cloud")
        nobody_home() -- the first, full search: refused on every port
        assert.equal("not_running", flow.state)
        local seen = {}
        for _, r in ipairs(env.requests) do seen[r.url:match(":(%d+)/")] = true end
        assert.is_true(seen["47327"] and seen["47328"] and seen["47329"])
        local before = #env.requests
        for _ = 1, 10 do -- ten automatic re-checks
            env.wait:advance(connect_flow.POLL_S)
            nobody_home()
        end
        assert.equal("not_running", flow.state)
        assert.equal(before + 10, #env.requests)
        for i = before + 1, #env.requests do
            assert.truthy(env.requests[i].url:find(":47326/", 1, true), env.requests[i].url)
        end
    end)

    it("state: TTS network prompt open -> waiting for Allow, never \"not running\" (#87)", function()
        panel:on_click(host, "mm_connect_open")
        panel:on_click(host, "mm_flow_choose_cloud")
        assert.equal("searching", flow.state)
        -- MOCK: TTS holds the request while its prompt is open, so nothing answers.
        env.wait:advance(client_mod.PROMPT_NOTICE_S)
        assert.equal("waiting_permission", flow.state)
        assert.equal("Waiting for Tabletop Simulator: click Allow in its network prompt.", values.mm_flow_status)
        assert.truthy(values.mm_flow_next:find("connects to 127.0.0.1 (port 47326)", 1, true), values.mm_flow_next)
        assert.truthy(values.mm_flow_next:find("shield icon", 1, true))
        assert.equal(connect_flow.COLORS.warning, attr("mm_flow_status", "color"))
        -- the whole probe times out (first port twice; #105: no other port): still waiting
        for _ = 1, client_mod.PROMPT_ATTEMPTS do env.wait:advance(client_mod.PROMPT_TIMEOUT_S) end
        assert.equal("waiting_permission", flow.state)
        for _, r in ipairs(env.requests) do assert.truthy(r.url:find(":47326/", 1, true), r.url) end
        assert.is_nil(values.mm_flow_status:find("not running", 1, true))
        assert.equal("Waiting for Tabletop Simulator: click Allow in its network prompt.", values.mm_connect_summary)
        -- keeps polling; once the host clicks Allow the Connector answers
        env.wait:advance(connect_flow.POLL_S)
        connector_at(47326, NO_KEY)
        assert.equal("no_key", flow.state)
    end)

    it("state: the host allows during the first wait -> found on the default port only (#86)", function()
        panel:on_click(host, "mm_connect_open")
        panel:on_click(host, "mm_flow_choose_cloud")
        env.wait:advance(client_mod.PROMPT_TIMEOUT_S + 5)
        assert.equal("waiting_permission", flow.state)
        connector_at(47326, NO_KEY)
        assert.equal("no_key", flow.state)
        for _, r in ipairs(env.requests) do assert.truthy(r.url:find(":47326/", 1, true), r.url) end
    end)

    it("state: refused on every port after the host allowed -> not running", function()
        panel:on_click(host, "mm_connect_open")
        panel:on_click(host, "mm_flow_choose_cloud")
        env.wait:advance(client_mod.PROMPT_NOTICE_S)
        assert.equal("waiting_permission", flow.state)
        nobody_home() -- connection refused: nothing listens
        assert.equal("not_running", flow.state)
        assert.equal("The Connector is not running yet.", values.mm_flow_status)
    end)

    it("state: TTS blocks localhost", function()
        panel:on_click(host, "mm_connect_open")
        panel:on_click(host, "mm_flow_choose_cloud")
        respond("/meeplemesh/status", { is_error = true, error = "Insecure connection not allowed" })
        nobody_home()
        assert.equal("tts_blocked", flow.state)
        assert.truthy(values.mm_flow_status:find("blocked", 1, true))
        assert.truthy(values.mm_flow_next:find("TTS blocks the Connector", 1, true))
        assert.equal(connect_flow.COLORS.error, attr("mm_flow_status", "color"))
    end)

    it("state: running but no key, then the key appears and it connects (detected automatically)", function()
        panel:on_click(host, "mm_connect_open")
        panel:on_click(host, "mm_flow_choose_cloud")
        connector_at(47326, NO_KEY)
        assert.equal("no_key", flow.state)
        assert.equal("The Connector is running, but no API key is saved yet.", values.mm_flow_status)
        assert.equal("Providers with a key: none yet", values.mm_flow_providers)
        assert.equal("true", attr("mm_flow_settings_row", "active"))
        assert.equal("http://127.0.0.1:47326/", attr("mm_flow_settings_url", "text"))
        assert.equal(0, #pending("/meeplemesh/check"))

        env.wait:advance(connect_flow.POLL_S)
        connector_at(47326, WITH_KEY)
        assert.equal("checking", flow.state)
        assert.equal("Connector found. Checking your key with OpenAI...", values.mm_flow_status)
        check_result("ok", "Connected to OpenAI.")
        assert.equal("connected", flow.state)
        assert.equal("Connected through the MeepleMesh Connector 1.4.0.", values.mm_flow_status)
        assert.equal(connect_flow.COLORS.ok, attr("mm_flow_status", "color"))
        assert.equal("Providers with a key: OpenAI, OpenRouter", values.mm_flow_providers)
        assert.equal("false", attr("mm_flow_steps", "active"))
        assert.equal("true", attr("mm_flow_connected_row", "active"))
        -- the connection settings now come from the Connector
        assert.equal("connector", panel.config.mode)
        assert.equal("http://127.0.0.1:47326/p/openai/v1", panel.config.base_url)
        assert.equal("gpt-test", panel.config.model)
        assert.equal("Provider: OpenAI", attr("mm_flow_provider", "text"))
        -- model list from the Connector
        respond("/meeplemesh/models", { response_code = 200, text = '{"models":["gpt-a","gpt-test","gpt-z"]}' })
        panel:on_click(host, "mm_flow_model")
        assert.equal("true", attr("mm_flow_model_picker", "active"))
        panel:on_click(host, "mm_flow_model_opt_3")
        assert.equal("gpt-z", panel.config.model)
        assert.equal("false", attr("mm_flow_model_picker", "active"))
        assert.equal("Model: gpt-z  (choose)", attr("mm_flow_model", "text"))
        -- connected: polling stops
        local n = #env.requests
        env.wait:advance(30)
        assert.equal(n, #env.requests)
        -- nothing in the panel or the saved state looks like a key
        local saved = JSON.encode({ panel:saved(), flow:saved() })
        assert.is_nil(saved:lower():find("key", 1, true))
    end)

    it("model picker: search on Enter, pages of eight, current model highlighted", function()
        panel:on_click(host, "mm_connect_open")
        panel:on_click(host, "mm_flow_choose_cloud")
        connector_at(47326, WITH_KEY)
        check_result("ok")
        local ids = {}
        for i = 1, 20 do ids[#ids + 1] = string.format('"vendor/model-%02d"', i) end
        ids[#ids + 1] = '"anthropic/claude-x"'
        ids[#ids + 1] = '"anthropic/claude-y:free"'
        respond("/meeplemesh/models", { response_code = 200, text = '{"models":[' .. table.concat(ids, ",") .. "]}" })
        assert.equal("false", attr("mm_flow_model_picker", "active"))
        panel:on_click(host, "mm_flow_model")
        assert.equal("true", attr("mm_flow_model_picker", "active"))
        assert.equal("Model: gpt-test  (close list)", attr("mm_flow_model", "text"))
        assert.equal("1-8 of 22 models (page 1 of 3)", values.mm_flow_model_count)
        assert.equal("false", attr("mm_flow_model_prev", "interactable"))
        panel:on_click(host, "mm_flow_model_next")
        assert.equal("9-16 of 22 models (page 2 of 3)", values.mm_flow_model_count)
        assert.equal("vendor/model-09", attr("mm_flow_model_opt_1", "text"))
        assert.equal("true", attr("mm_flow_model_prev", "interactable"))

        panel:on_end_edit(host, "  CLAUDE ", "mm_flow_model_search")
        assert.equal('1-2 of 2 models matching "CLAUDE"', values.mm_flow_model_count)
        assert.equal("anthropic/claude-x", attr("mm_flow_model_opt_1", "text"))
        assert.equal("false", attr("mm_flow_model_opt_3", "active"))
        assert.equal("false", attr("mm_flow_model_next", "interactable"))
        panel:on_end_edit(host, "claude free", "mm_flow_model_search")
        assert.equal("anthropic/claude-y:free", attr("mm_flow_model_opt_1", "text"))
        panel:on_click(host, "mm_flow_model_opt_1")
        assert.equal("anthropic/claude-y:free", panel.config.model)
        assert.equal("false", attr("mm_flow_model_picker", "active"))

        panel:on_click(host, "mm_flow_model")
        assert.equal(connect_flow.PICKER_CURRENT, attr("mm_flow_model_opt_1", "textColor"))
        panel:on_end_edit(host, "nothing-like-this", "mm_flow_model_search")
        assert.truthy(values.mm_flow_model_count:find("No model matches", 1, true))
        assert.equal("false", attr("mm_flow_model_opt_1", "active"))
        panel:on_click(host, "mm_flow_model_opt_1") -- an empty row does nothing
        assert.equal("anthropic/claude-y:free", panel.config.model)
    end)

    it("filter_models matches every word, case-insensitively, as plain text", function()
        local list = { "openai/gpt-4o", "anthropic/claude-3.5", "meta/llama-3:free", "x/a.b" }
        assert.same(list, connect_flow.filter_models(list, ""))
        assert.same({ "meta/llama-3:free" }, connect_flow.filter_models(list, "LLAMA free"))
        assert.same({ "x/a.b" }, connect_flow.filter_models(list, "a.b"))
        assert.same({}, connect_flow.filter_models(list, "%"))
    end)

    it("switching provider re-checks and uses that provider's path and default model", function()
        panel:on_click(host, "mm_connect_open")
        panel:on_click(host, "mm_flow_choose_cloud")
        connector_at(47326, WITH_KEY)
        check_result("ok")
        panel:on_click(host, "mm_flow_provider")
        assert.equal("checking", flow.state)
        connector_at(47326, WITH_KEY)
        respond("/meeplemesh/check?provider=openrouter", { response_code = 200, text = '{"result":"unverified"}' })
        assert.equal("connected", flow.state)
        assert.equal("http://127.0.0.1:47326/p/openrouter/v1", panel.config.base_url)
        assert.equal("or-test", panel.config.model)
        assert.truthy(values.mm_flow_next:find("cannot check keys in advance", 1, true))
        assert.equal("false", attr("mm_flow_model", "interactable"))
    end)

    it("state: provider rejected the key, then a new key is accepted", function()
        panel:on_click(host, "mm_connect_open")
        panel:on_click(host, "mm_flow_choose_cloud")
        connector_at(47326, WITH_KEY)
        check_result("key_rejected", "OpenAI rejected the API key saved in the Connector.")
        assert.equal("key_rejected", flow.state)
        assert.equal("OpenAI rejected the API key saved in the Connector.", values.mm_flow_status)
        assert.equal(connect_flow.COLORS.error, attr("mm_flow_status", "color"))
        assert.equal("true", attr("mm_flow_settings_row", "active"))
        env.wait:advance(connect_flow.POLL_S)
        connector_at(47326, WITH_KEY)
        check_result("ok")
        assert.equal("connected", flow.state)
    end)

    it("state: provider unreachable", function()
        panel:on_click(host, "mm_connect_open")
        panel:on_click(host, "mm_flow_choose_cloud")
        connector_at(47326, WITH_KEY)
        check_result("unreachable", "The Connector could not reach OpenAI.")
        assert.equal("unreachable", flow.state)
        assert.equal("The Connector is running, but cannot reach OpenAI.", values.mm_flow_status)
        assert.truthy(values.mm_flow_next:find("internet connection", 1, true))
        env.wait:advance(connect_flow.POLL_S)
        assert.equal(1, #pending("/meeplemesh/status")) -- still polling
    end)

    it("states: incompatible Connector and provider error", function()
        panel:on_click(host, "mm_connect_open")
        panel:on_click(host, "mm_flow_choose_cloud")
        connector_at(47326, WITH_KEY, { api = 9 })
        nobody_home()
        assert.equal("incompatible", flow.state)
        env.wait:advance(connect_flow.POLL_S)
        connector_at(47326, WITH_KEY)
        check_result("provider_error", "OpenAI answered with HTTP 500.")
        assert.equal("provider_error", flow.state)
        assert.truthy(values.mm_flow_next:find("HTTP 500", 1, true))
    end)

    it("finds a Connector on a fallback port", function()
        panel:on_click(host, "mm_connect_open")
        panel:on_click(host, "mm_flow_choose_cloud")
        connector_at(47328, WITH_KEY)
        check_result("ok")
        assert.equal("http://127.0.0.1:47328/p/openai/v1", panel.config.base_url)
        assert.equal(47328, flow:saved().port)
    end)

    it("Test connection goes through the Connector with no key in TTS", function()
        require("sdk.providers").set_transport(nil)
        panel:on_click(host, "mm_connect_open")
        panel:on_click(host, "mm_flow_choose_cloud")
        connector_at(47326, WITH_KEY)
        check_result("ok")
        panel:on_click(host, "mm_flow_test")
        assert.equal("Testing connection...", values.mm_flow_test_status)
        local list = pending("/chat/completions")
        assert.equal(1, #list)
        local req = env.requests[list[1]]
        assert.equal("http://127.0.0.1:47326/p/openai/v1/chat/completions", req.url)
        assert.equal("POST", req.method)
        assert.is_nil(req.headers.Authorization)
        env:respond(list[1], { response_code = 200,
            text = '{"model":"gpt-test","choices":[{"message":{"role":"assistant","content":"OK"}}]}' })
        assert.truthy(values.mm_flow_test_status:find("^Connected to gpt%-test"))
        for _, r in ipairs(env.requests) do assert.is_nil(r.headers.Authorization, r.url) end
    end)

    it("a returning host with the Connector running goes straight to Connected", function()
        make({ schema = 1, mode = "connector", base_url = "http://127.0.0.1:47326/p/openai/v1", model = "gpt-test" },
            { seen = true, port = 47326, provider = "openai" })
        panel:toggle(host, true)
        assert.is_false(flow:on_panel_opened(panel))
        panel:on_click(host, "mm_connect_open")
        assert.equal("true", attr("mm_flow_cloud", "active"))
        connector_at(47326, WITH_KEY)
        check_result("ok")
        assert.equal("connected", flow.state)
        assert.equal("false", attr("mm_flow_steps", "active"))
        assert.equal("gpt-test", panel.config.model)
        panel:on_click(host, "mm_flow_done")
        assert.equal("false", attr("mm_flow", "active"))
    end)

    it("on load in Connector mode, quietly follows the Connector to a new port", function()
        make({ schema = 1, mode = "connector", base_url = "http://127.0.0.1:47326/p/openrouter/v1", model = "x" },
            { seen = true, port = 47326, provider = "openrouter" })
        flow:refresh_on_load(panel)
        connector_at(47327, WITH_KEY)
        assert.equal("http://127.0.0.1:47327/p/openrouter/v1", panel.config.base_url)
        assert.is_false(flow.open)
        assert.truthy(values.mm_connect_summary:find("Keys saved for: OpenAI, OpenRouter", 1, true))
        assert.equal(0, #pending("/meeplemesh/check"))
    end)

    it("on load, a TTS prompt for the saved port reads as waiting, not as not running (#87)", function()
        make({ schema = 1, mode = "connector", base_url = "http://127.0.0.1:47327/p/openai/v1" })
        flow:refresh_on_load(panel)
        env.wait:advance(client_mod.PROMPT_NOTICE_S)
        assert.equal("Waiting for Tabletop Simulator: click Allow in its network prompt.", values.mm_connect_summary)
        for _ = 1, client_mod.PROMPT_ATTEMPTS do env.wait:advance(client_mod.PROMPT_TIMEOUT_S) end
        for _ = 1, 3 do env.wait:advance(client_mod.TIMEOUT_S) end
        assert.equal("waiting_permission", flow.state)
        assert.equal(47327, flow.waiting_port) -- the saved port was asked first
        assert.equal("Waiting for Tabletop Simulator: click Allow in its network prompt.", values.mm_connect_summary)
    end)

    it("summary line tells the host what to do in Connector mode", function()
        make({ schema = 1, mode = "connector" })
        flow:refresh_on_load(panel)
        nobody_home()
        assert.equal("true", attr("mm_connect_slot", "active"))
        assert.equal("The Connector is not running. Start it, or open the setup guide.", values.mm_connect_summary)
    end)

    it("dispose stops polling and ignores late replies", function()
        panel:on_click(host, "mm_connect_open")
        panel:on_click(host, "mm_flow_choose_cloud")
        flow:dispose()
        nobody_home()
        assert.equal("searching", flow.state)
        -- #58: while TTS may be waiting for its Network access prompt, the next step says so
        assert.truthy(values.mm_flow_next:find("shield icon at the bottom left of the screen and allow 127.0.0.1 "
            .. "(port 47326)", 1, true),
            values.mm_flow_next)
        local n = #env.requests
        env.wait:advance(60)
        assert.equal(n, #env.requests)
    end)

    it("saved state holds only seen/port/provider", function()
        local saved = connect_flow.new({ saved = { seen = true, port = 47327, provider = "openai", api_key = "x" } }):saved()
        assert.same({ seen = true, port = 47327, provider = "openai" }, saved)
        assert.same({ seen = false }, connect_flow.new({ saved = { provider = "bad id!" } }):saved())
    end)

    it("owns only its own ids", function()
        assert.is_true(connect_flow.owns("mm_flow_retry"))
        assert.is_true(connect_flow.owns("mm_connect_open"))
        assert.is_false(connect_flow.owns("mm_test"))
        assert.is_false(connect_flow.owns("mm_connect_slot"))
        assert.is_false(connect_flow.owns(nil))
    end)
end)
