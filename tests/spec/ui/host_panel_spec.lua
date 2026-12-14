-- Unit tests for sdk/ui/host_panel.lua with a fake UI and a fake connection
-- test (MOCK: neither is TTS or sdk.providers).

local host_panel = require("sdk.ui.host_panel")
local host_config = require("sdk.ui.host_config")

local IDS = host_panel.IDS
-- Player instances are userdata in TTS (tests/stubs/tts.lua M.userdata).
local userdata = require("tts").userdata
local HOST = userdata({ color = "White", steam_name = "Host", host = true })
local GUEST = userdata({ color = "Red", steam_name = "Guest", host = false })
local SECRET = "sk-test-" .. "not-a-real-key-0123456789"

-- MOCK: records UI calls like the TTS UI would receive them.
local function fake_ui()
    local ui = { calls = {}, attrs = {}, values = {} }
    function ui.set_attribute(id, attr, value)
        ui.calls[#ui.calls + 1] = { "attr", id, attr, value }
        ui.attrs[id] = ui.attrs[id] or {}
        ui.attrs[id][attr] = value
    end
    function ui.set_value(id, value)
        ui.calls[#ui.calls + 1] = { "value", id, value }
        ui.values[id] = value
    end
    function ui.attr(id, attr) return ui.attrs[id] and ui.attrs[id][attr] end
    return ui
end

-- MOCK: a connection test that holds the callback until the test fires it.
local function fake_tester()
    local t = { calls = {} }
    function t.fn(config, callback)
        t.calls[#t.calls + 1] = { config = config, callback = callback }
    end
    return t
end

local version = { describe = function() return "MeepleMesh 1.2.3 (stable)" end }

local function new_panel(opts)
    opts = opts or {}
    local ui = fake_ui()
    local tester = fake_tester()
    local panel = host_panel.new({
        ui = ui, version = version, test_connection = (not opts.no_tester) and tester.fn or nil,
        allow_key_entry = opts.allow_key_entry, saved = opts.saved, seat_list = opts.seat_list,
        current_host = opts.current_host,
    })
    panel:render()
    return panel, ui, tester
end

local function everything_ui_saw(ui)
    local parts = {}
    for _, c in ipairs(ui.calls) do
        for i = 2, #c do parts[#parts + 1] = tostring(c[i]) end
    end
    return table.concat(parts, "\n")
end

describe("sdk.ui.host_panel", function()
    it("renders the version, closed panel and every seat on first render", function()
        local _, ui = new_panel()
        assert.equal("MeepleMesh 1.2.3 (stable)", ui.values[IDS.version])
        assert.equal("false", ui.attr(IDS.panel, "active"))
        assert.equal(host_config.MODE_LABELS["local"], ui.attr(IDS.mode, "text"))
        assert.equal("http://127.0.0.1:11434/v1", ui.attr(IDS.base_url, "text"))
        assert.equal("Enter a model name", ui.values[IDS.model_msg])
        assert.equal("true", ui.attr(IDS.model_msg, "active"))
        for _, color in ipairs({ "White", "Pink" }) do
            local ids = host_panel.seat_ids(color)
            assert.equal("true", ui.attr(ids.row, "active"))
            assert.equal("Empty", ui.attr(ids.kind, "text"))
            assert.equal("false", ui.attr(ids.model, "interactable"))
        end
        assert.equal("AI seats: settings valid, connection not tested yet", ui.values[IDS.start_status])
    end)

    it("only re-applies what changed", function()
        local panel, ui = new_panel()
        assert.equal(0, panel:render())
        local n = #ui.calls
        panel:on_end_edit(HOST, "llama3", IDS.model)
        local changed = {}
        for i = n + 1, #ui.calls do changed[ui.calls[i][2]] = true end
        -- only the model field, its message and the start status changed
        assert.same({ [IDS.model] = true, [IDS.model_msg] = true }, changed)
        assert.is_true(panel:refresh() > 50)
    end)

    describe("host only", function()
        it("ignores clicks and edits from non-hosts", function()
            local panel, ui = new_panel()
            local n = #ui.calls
            assert.is_false(panel:on_click(GUEST, IDS.toggle))
            assert.is_false(panel:on_click(nil, IDS.mode))
            assert.is_false(panel:on_end_edit(GUEST, "evil", IDS.model))
            assert.is_false(panel:start_test(GUEST))
            assert.is_false(panel:toggle({ host = "true" }))
            assert.equal(n, #ui.calls)
            assert.equal("", panel.config.model)
        end)

        it("toggles and closes the panel for the host", function()
            local panel, ui = new_panel()
            assert.is_true(panel:on_click(HOST, IDS.toggle))
            assert.equal("true", ui.attr(IDS.panel, "active"))
            assert.is_true(panel:on_click(HOST, IDS.close))
            assert.equal("false", ui.attr(IDS.panel, "active"))
        end)

        it("ignores unknown ids", function()
            local panel = new_panel()
            assert.is_false(panel:on_click(HOST, "something_else"))
            assert.is_false(panel:on_end_edit(HOST, "x", "something_else"))
            assert.is_false(panel:on_click(HOST, host_panel.seat_ids("Red").model))
            assert.is_false(panel:on_end_edit(HOST, "x", host_panel.seat_ids("Red").kind))
        end)
    end)

    describe("connection fields", function()
        it("cycles modes; connector mode shows the #37 slot and a loopback URL", function()
            local panel, ui = new_panel()
            panel:on_click(HOST, IDS.mode)
            assert.equal("connector", panel.config.mode)
            assert.equal("true", ui.attr(IDS.connect_slot, "active"))
            assert.equal("false", ui.attr(IDS.preset_row, "active"))
            assert.equal(host_config.connector_base_url(), ui.attr(IDS.base_url, "text"))
            panel:on_click(HOST, IDS.mode)
            assert.equal("custom", panel.config.mode)
            assert.equal("false", ui.attr(IDS.connect_slot, "active"))
            assert.equal("Enter a base URL, e.g. http://127.0.0.1:11434/v1", ui.values[IDS.base_url_msg])
            panel:on_click(HOST, IDS.mode)
            assert.equal("local", panel.config.mode)
            assert.equal("true", ui.attr(IDS.preset_row, "active"))
        end)

        it("cycles presets in local mode", function()
            local panel, ui = new_panel()
            panel:on_click(HOST, IDS.preset)
            assert.equal("LM Studio", ui.attr(IDS.preset, "text"))
            assert.equal("http://127.0.0.1:1234/v1", ui.attr(IDS.base_url, "text"))
        end)

        it("shows inline errors for a bad URL and timeout, colour-coded", function()
            local panel, ui = new_panel()
            panel:on_end_edit(HOST, "localhost:1234", IDS.base_url)
            assert.truthy(ui.values[IDS.base_url_msg]:find("http://"))
            assert.equal(host_panel.COLORS.error, ui.attr(IDS.base_url_msg, "color"))
            panel:on_end_edit(HOST, "soon", IDS.timeout)
            assert.truthy(ui.values[IDS.timeout_msg]:find("number"))
            panel:on_end_edit(HOST, "30", IDS.timeout)
            assert.equal(30, panel.config.timeout_s)
            assert.equal("false", ui.attr(IDS.timeout_msg, "active"))
            panel:on_end_edit(HOST, "http://127.0.0.1:1234/v1", IDS.base_url)
            assert.equal(host_panel.COLORS.warning, ui.attr(IDS.base_url_msg, "color"))
        end)
    end)

    describe("seats", function()
        it("cycles kind and budget; seat fields are editable only for AI seats", function()
            local panel, ui = new_panel()
            local ids = host_panel.seat_ids("Red")
            panel:on_click(HOST, ids.kind) -- empty -> human
            assert.equal("Human", ui.attr(ids.kind, "text"))
            panel:on_click(HOST, ids.kind) -- human -> ai
            assert.equal("AI", ui.attr(ids.kind, "text"))
            assert.equal("true", ui.attr(ids.model, "interactable"))
            panel:on_click(HOST, ids.budget)
            assert.equal("High", ui.attr(ids.budget, "text"))
            panel:on_end_edit(HOST, " big-model ", ids.model)
            panel:on_end_edit(HOST, "90", ids.timeout)
            assert.same({ kind = "ai", model = "big-model", budget = "high", timeout_s = 90 },
                panel.config.seats.Red)
            panel:on_end_edit(HOST, "", ids.timeout)
            assert.is_nil(panel.config.seats.Red.timeout_s)
        end)

        it("blocks start for AI seats with an invalid configuration", function()
            local panel, ui = new_panel()
            panel:on_click(HOST, host_panel.seat_ids("Red").kind)
            panel:on_click(HOST, host_panel.seat_ids("Red").kind)
            local ok, reasons = panel:can_start()
            assert.is_false(ok)
            assert.equal("Enter a model name", reasons[1])
            assert.truthy(ui.values[IDS.start_status]:find("can't start: Enter a model name"))
            assert.equal(host_panel.COLORS.error, ui.attr(IDS.start_status, "color"))
            panel:on_end_edit(HOST, "m", IDS.model)
            assert.is_true((panel:can_start()))
            assert.equal("AI seats: settings valid, connection not tested yet", ui.values[IDS.start_status])
        end)

        it("shows players and conflicts as they join, leave and switch colour", function()
            local panel, ui = new_panel()
            local red = host_panel.seat_ids("Red")
            panel:on_end_edit(HOST, "m", IDS.model)
            panel.config.seats.Red.kind = "ai"
            panel:set_players({ { color = "Red", name = "Bob" } })
            panel:render()
            assert.truthy(ui.values[red.info]:find("Bob"))
            assert.equal(host_panel.COLORS.error, ui.attr(red.info, "color"))
            assert.is_false((panel:can_start()))
            panel:set_players({ { color = "Blue", name = "Bob" } }) -- Bob switches colour
            panel:render()
            assert.equal("AI", ui.values[red.info])
            assert.equal("ai", panel.config.seats.Red.kind)
            assert.equal("empty", panel.config.seats.Blue.kind) -- existing seat untouched
            assert.is_true((panel:can_start()))
            panel:set_players({ { color = "Blue", name = "Bob" } }, "Blue") -- disconnecting
            panel:render()
            assert.equal("", ui.values[host_panel.seat_ids("Blue").info])
        end)

        it("uses an adapter seat list and hides the other rows", function()
            local _, ui = new_panel({ seat_list = { "Red", "Blue" } })
            assert.equal("true", ui.attr(host_panel.seat_ids("Red").row, "active"))
            assert.equal("false", ui.attr(host_panel.seat_ids("White").row, "active"))
            assert.has_error(function() new_panel({ seat_list = { "North" } }) end)
            assert.has_error(function() host_panel.new({}) end)
        end)
    end)

    describe("connection test", function()
        local function ready_panel(opts)
            local panel, ui, tester = new_panel(opts)
            panel:on_end_edit(HOST, "llama3", IDS.model)
            return panel, ui, tester
        end

        it("does not call the provider with an invalid config", function()
            local panel, ui, tester = new_panel()
            panel:on_click(HOST, IDS.test)
            assert.equal(0, #tester.calls)
            assert.equal("Fix the highlighted fields first", ui.values[IDS.test_status])
            assert.equal("invalid", panel.test.state)
        end)

        it("is non-blocking and reports success with model and latency", function()
            local panel, ui, tester = ready_panel()
            assert.is_true(panel:on_click(HOST, IDS.test))
            -- returned before any result: the game is not blocked
            assert.equal("Testing connection...", ui.values[IDS.test_status])
            assert.equal("false", ui.attr(IDS.test, "interactable"))
            -- #58: while pending, a conditional hint names TTS's Network access prompt and the address
            assert.equal("true", ui.attr(IDS.test_hint, "active"))
            assert.equal("Still waiting? Tabletop Simulator may be asking for network access: click the "
                .. "shield icon at the bottom left of the screen and allow 127.0.0.1:11434. The test goes on "
                .. "once you answer.", ui.values[IDS.test_hint])
            assert.equal(1, #tester.calls)
            assert.same({ mode = "local", base_url = "http://127.0.0.1:11434/v1", model = "llama3",
                timeout_s = 60, budget = "medium" }, tester.calls[1].config)
            panel:on_click(HOST, IDS.test) -- second click while testing: ignored
            assert.equal(1, #tester.calls)
            tester.calls[1].callback({ ok = true, latency_ms = 123.4, model = "llama3" })
            assert.equal("Connected to llama3 in 123 ms", ui.values[IDS.test_status])
            assert.equal(host_panel.COLORS.ok, ui.attr(IDS.test_status, "color"))
            assert.equal("true", ui.attr(IDS.test, "interactable"))
            assert.equal("false", ui.attr(IDS.test_hint, "active")) -- answered: the hint goes away
        end)

        it("names host and port for the network hint, without credentials (#58)", function()
            assert.equal("127.0.0.1:8888", host_panel.endpoint_label("http://127.0.0.1:8888/v1"))
            assert.equal("api.example.com:443", host_panel.endpoint_label("https://api.example.com/v1"))
            assert.equal("localhost:80", host_panel.endpoint_label("http://localhost/v1"))
            assert.equal("h:1", host_panel.endpoint_label("http://user:pw@h:1/v1"))
            assert.is_nil(host_panel.endpoint_label("not a url"))
            assert.is_nil(host_panel.endpoint_label(nil))
            assert.truthy(host_panel.network_hint(nil):find("and allow this address. The test", 1, true))
        end)

        local classes = { "invalid_config", "network", "timeout", "auth", "rate_limit", "server", "malformed",
            "empty", "refusal" }
        for _, class in ipairs(classes) do
            it("shows the error class " .. class, function()
                local panel, ui, tester = ready_panel()
                panel:on_click(HOST, IDS.test)
                tester.calls[1].callback({ ok = false, error = { class = class, message = "details" } })
                local text = ui.values[IDS.test_status]
                assert.truthy(text:find("Failed (" .. class .. "): details", 1, true), text)
                assert.equal(host_panel.COLORS.error, ui.attr(IDS.test_status, "color"))
                assert.equal("failed", panel.test.state)
            end)
        end

        it("handles unknown classes, missing errors and a non-table result", function()
            local panel, ui, tester = ready_panel()
            panel:on_click(HOST, IDS.test)
            tester.calls[1].callback({ ok = false })
            assert.equal("Failed (unknown)", ui.values[IDS.test_status])
            panel:on_click(HOST, IDS.test)
            tester.calls[2].callback(nil)
            assert.equal("Test failed: no result", ui.values[IDS.test_status])
        end)

        it("ignores a second callback and stale results after settings change", function()
            local panel, ui, tester = ready_panel()
            panel:on_click(HOST, IDS.test)
            panel:on_end_edit(HOST, "other-model", IDS.model)
            assert.equal("Settings changed: test again", ui.values[IDS.test_status])
            tester.calls[1].callback({ ok = true, model = "llama3" })
            assert.equal("Settings changed: test again", ui.values[IDS.test_status])
            panel:on_click(HOST, IDS.test)
            tester.calls[2].callback({ ok = false, error = { class = "timeout" } })
            tester.calls[2].callback({ ok = true, model = "x" })
            assert.equal("failed", panel.test.state)
        end)

        it("reports when no test is wired in, and when the provider throws", function()
            local panel, ui = new_panel({ no_tester = true })
            panel:on_end_edit(HOST, "m", IDS.model)
            panel:on_click(HOST, IDS.test)
            assert.equal("Connection test is not available in this build", ui.values[IDS.test_status])
            local panel2, ui2 = new_panel()
            panel2.test_connection = function() error("boom " .. SECRET) end
            panel2:on_end_edit(HOST, "m", IDS.model)
            panel2:on_click(HOST, IDS.test)
            assert.truthy(ui2.values[IDS.test_status]:find("invalid_config"))
            assert.is_nil(everything_ui_saw(ui2):find(SECRET, 1, true))
        end)

        it("drops late results after dispose (reload or rewind)", function()
            local panel, ui, tester = ready_panel({ allow_key_entry = true })
            panel:on_click(HOST, IDS.test)
            local n = #ui.calls
            panel:dispose()
            tester.calls[1].callback({ ok = true, model = "late" })
            assert.equal(n, #ui.calls)
            assert.equal(0, panel:render())
            assert.is_false(panel:has_key())
        end)

        it("says whether the connection was tested, not just that settings are valid (#103)", function()
            local panel, ui, tester = ready_panel()
            panel.config.seats.Red.kind = "ai"
            panel.config.seats.Red.model = nil
            panel:render()
            assert.is_true((panel:can_start()))
            assert.equal("AI seats: settings valid, connection not tested yet", ui.values[IDS.start_status])
            assert.equal(host_panel.COLORS.warning, ui.attr(IDS.start_status, "color"))
            assert.equal("idle", panel:connection_state())
            panel:on_click(HOST, IDS.test)
            assert.equal("AI seats: settings valid, testing the connection...", ui.values[IDS.start_status])
            assert.equal("testing", panel:connection_state())
            tester.calls[1].callback({ ok = false, error = { class = "timeout", message = "no reply in 60 s" } })
            assert.equal("AI seats: settings valid, but the connection test failed", ui.values[IDS.start_status])
            assert.equal(host_panel.COLORS.error, ui.attr(IDS.start_status, "color"))
            local text, level = panel:paused_ready_text()
            assert.equal("error", level)
            assert.truthy(text:find("connection test failed", 1, true))
            assert.is_nil(text:find("press Start AI to let", 1, true))
            panel:on_click(HOST, IDS.test)
            tester.calls[2].callback({ ok = true, model = "llama3" })
            assert.equal("AI seats: ready (connection tested)", ui.values[IDS.start_status])
            assert.equal(host_panel.COLORS.ok, ui.attr(IDS.start_status, "color"))
            assert.equal("AI ready: press Start AI to let the AI seats play.", (panel:paused_ready_text()))
            panel:on_end_edit(HOST, "other", IDS.model) -- settings changed: untested again
            assert.equal("AI seats: settings valid, connection not tested yet", ui.values[IDS.start_status])
        end)

        it("points a timeout at TTS's network prompt for the named address first (#103)", function()
            local panel, ui, tester = ready_panel()
            panel:on_click(HOST, IDS.test)
            tester.calls[1].callback({ ok = false, error = { class = "timeout", message = "no reply" } })
            local text = ui.values[IDS.test_status]
            assert.truthy(text:find("shield icon", 1, true), text)
            assert.truthy(text:find("allow 127.0.0.1:11434 and test again", 1, true), text)
            assert.truthy(text:find("otherwise try a longer timeout", 1, true), text)
            assert.truthy(text:find("network access", 1, true) < text:find("longer timeout", 1, true))
            assert.equal(host_panel.CLASS_HINTS.timeout, host_panel.timeout_hint(nil))
        end)

        it("works when the provider answers synchronously", function()
            local panel, ui = new_panel()
            panel.test_connection = function(_, cb) cb({ ok = true }) end
            panel:on_end_edit(HOST, "m", IDS.model)
            panel:on_click(HOST, IDS.test)
            assert.equal("Connected", ui.values[IDS.test_status])
        end)
    end)

    describe("API key (audit D11, D12)", function()
        it("is disabled by default: field cleared, value dropped, warning shown", function()
            local panel, ui = new_panel()
            panel:on_click(HOST, IDS.mode)
            panel:on_click(HOST, IDS.mode) -- custom
            assert.equal("false", ui.attr(IDS.key_row, "active"))
            assert.equal("true", ui.attr(IDS.key_warning, "active"))
            assert.equal(host_panel.KEY_WARNING_DISABLED, ui.values[IDS.key_warning])
            assert.is_false(panel:on_key_end_edit(HOST, SECRET, IDS.key))
            assert.equal("", ui.attr(IDS.key, "text"))
            assert.is_false(panel:has_key())
        end)

        it("when enabled, keeps the key in memory only and never shows or saves it", function()
            local panel, ui, tester = new_panel({ allow_key_entry = true })
            panel:on_click(HOST, IDS.mode)
            panel:on_click(HOST, IDS.mode) -- custom
            panel:on_end_edit(HOST, "https://api.example.com/v1", IDS.base_url)
            panel:on_end_edit(HOST, "m", IDS.model)
            assert.equal("true", ui.attr(IDS.key_row, "active"))
            assert.equal(host_panel.KEY_WARNING_ENABLED, ui.values[IDS.key_warning])
            local before = #ui.calls
            assert.is_true(panel:on_key_end_edit(HOST, " " .. SECRET .. " ", IDS.key))
            -- cleared immediately, as the first UI call of the handler
            assert.same({ "attr", IDS.key, "text", "" }, ui.calls[before + 1])
            assert.is_true(panel:has_key())
            assert.equal("Key set for this session (memory only)", ui.values[IDS.key_status])
            -- not in the controller's fields, the saved form, or anything the UI saw
            for k, v in pairs(panel) do
                assert.not_equal(SECRET, v, k)
            end
            local function no_secret(t)
                for _, v in pairs(t) do
                    if type(v) == "table" then no_secret(v) else assert.not_equal(SECRET, v) end
                end
            end
            no_secret(panel:saved())
            no_secret(panel.config)
            assert.is_nil(everything_ui_saw(ui):find(SECRET, 1, true))
            -- sent only in the request config, and redacted from results
            panel:on_click(HOST, IDS.test)
            assert.equal(SECRET, tester.calls[1].config.api_key)
            tester.calls[1].callback({ ok = false, error = { class = "auth", message = "bad key " .. SECRET } })
            assert.equal("Failed (auth): bad key [redacted] The endpoint rejected the credentials.",
                ui.values[IDS.test_status])
            assert.is_nil(everything_ui_saw(ui):find(SECRET, 1, true))
            -- forget key
            panel:on_click(HOST, IDS.key_clear)
            assert.is_false(panel:has_key())
            assert.is_nil(panel:request_config().api_key)
        end)

        it("sends the key only over https or to this computer (audit SA-6)", function()
            local panel = new_panel({ allow_key_entry = true })
            panel:on_click(HOST, IDS.mode)
            panel:on_click(HOST, IDS.mode) -- custom
            panel:on_end_edit(HOST, "m", IDS.model)
            panel:on_key_end_edit(HOST, SECRET, IDS.key)
            local cases = {
                ["https://api.example.com/v1"] = true,
                ["http://127.0.0.1:8080/v1"] = true,
                ["http://localhost:1234/v1"] = true,
                ["http://api.example.com/v1"] = false,
                ["http://192.168.1.20:8080/v1"] = false,
                ["HTTP://api.example.com/v1"] = false,
            }
            for url, sent in pairs(cases) do
                panel:on_end_edit(HOST, url, IDS.base_url)
                assert.equal(sent and SECRET or nil, panel:request_config("Red").api_key, url)
            end
            local _, warnings = host_config.validate_connection({ mode = "custom",
                base_url = "http://api.example.com/v1", model = "m", timeout_s = 60 })
            assert.truthy(warnings.base_url:find("never sent", 1, true))
        end)

        it("leaks_key reports whether text contains the in-memory key, never the key", function()
            local panel = new_panel({ allow_key_entry = true })
            assert.is_false(panel:leaks_key("x " .. SECRET .. " y")) -- no key yet
            panel:on_click(HOST, IDS.mode)
            panel:on_click(HOST, IDS.mode) -- custom
            panel:on_end_edit(HOST, "https://api.example.com/v1", IDS.base_url)
            panel:on_end_edit(HOST, "m", IDS.model)
            assert.is_true(panel:on_key_end_edit(HOST, SECRET, IDS.key))
            assert.is_true(panel:has_key())
            assert.is_true(panel:leaks_key("x " .. SECRET .. " y"))
            assert.equal("boolean", type(panel:leaks_key("x " .. SECRET .. " y")))
            assert.is_false(panel:leaks_key("other text"))
            assert.is_false(panel:leaks_key(nil))
            assert.is_false(panel:leaks_key(42))
            assert.is_false(panel:leaks_key({}))
            assert.equal("boolean", type(panel:leaks_key("other text")))
            -- forgetting the key stops the leak
            panel:on_click(HOST, IDS.key_clear)
            assert.is_false(panel:has_key())
            assert.is_false(panel:leaks_key("x " .. SECRET .. " y"))
        end)

        it("never adds the key outside custom mode or for non-hosts", function()
            local panel, ui = new_panel({ allow_key_entry = true })
            assert.is_false(panel:on_key_end_edit(HOST, SECRET, IDS.key)) -- local mode
            assert.is_false(panel:has_key())
            panel:on_click(HOST, IDS.mode)
            panel:on_click(HOST, IDS.mode)
            assert.is_false(panel:on_key_end_edit(GUEST, SECRET, IDS.key))
            assert.is_false(panel:has_key())
            assert.equal("", ui.attr(IDS.key, "text"))
            assert.is_false(panel:on_key_end_edit(HOST, SECRET, "mm_model"))
            assert.is_true(panel:on_key_end_edit(HOST, "  ", IDS.key))
            assert.is_false(panel:has_key())
            panel:on_key_end_edit(HOST, SECRET, IDS.key)
            panel:on_click(HOST, IDS.mode) -- back to local: key not sent
            assert.is_nil(panel:request_config().api_key)
        end)

        it("redacts and truncates status text", function()
            assert.equal("a [redacted] b [redacted]", host_panel.redact("a S b S", "S"))
            assert.equal("x", host_panel.redact("x", nil))
            assert.equal(203, #host_panel.redact(string.rep("y", 500)))
        end)
    end)

    describe("sections (extension point for #37)", function()
        it("routes owned ids to the section and lets it update the connection", function()
            local panel, ui = new_panel()
            local seen = {}
            panel:add_section({
                owns = function(id) return id:find("^mm_connect_") ~= nil end,
                on_click = function(ctrl, _player, id)
                    seen[#seen + 1] = id
                    ctrl:update_connection({ mode = "connector", model = "cloud-model" })
                end,
                on_end_edit = function(_ctrl, _player, value) seen[#seen + 1] = value end,
                render = function(ctrl, desired)
                    desired.mm_connect_step = { value = "Step for " .. ctrl.config.mode }
                end,
            })
            assert.is_true(panel:on_click(HOST, "mm_connect_next"))
            assert.is_true(panel:on_end_edit(HOST, "typed", "mm_connect_field"))
            assert.is_false(panel:on_click(GUEST, "mm_connect_next"))
            assert.same({ "mm_connect_next", "typed" }, seen)
            assert.equal("connector", panel.config.mode)
            assert.equal("cloud-model", panel.config.model)
            assert.equal("Step for connector", ui.values.mm_connect_step)
            assert.is_false(panel:update_connection({ mode = "connector" }))
            assert.is_true(panel:update_connection({ base_url = "http://127.0.0.1:9999/v1" }))
            assert.has_error(function() panel:add_section({}) end)
        end)
    end)

    it("restores saved settings", function()
        local saved = host_config.to_saved(host_config.defaults())
        saved.model = "restored"
        saved.seats = { Red = { kind = "ai", model = "", budget = "low" } }
        local panel, ui = new_panel({ saved = saved })
        assert.equal("restored", ui.attr(IDS.model, "text"))
        assert.equal("AI", ui.attr(host_panel.seat_ids("Red").kind, "text"))
        assert.equal("Low", ui.attr(host_panel.seat_ids("Red").budget, "text"))
        assert.equal("empty", panel.config.seats.Blue.kind)
    end)

    -- Audit SA-2 (#65): the UI handlers are globals, so another script in the
    -- same game could call them with a forged player. MOCK players below.
    describe("forged players (audit SA-2)", function()
        local REAL = userdata({ color = "White", steam_name = "Host", steam_id = "76561190000000001", host = true })
        local function hosted_panel(extra)
            local o = { current_host = function() return REAL end }
            for k, v in pairs(extra or {}) do o[k] = v end
            return new_panel(o)
        end

        it("accepts the real host's Player instance", function()
            local panel = hosted_panel()
            assert.is_true(panel:on_click(REAL, IDS.toggle))
            assert.is_true(panel:on_end_edit(REAL, "good-model", IDS.model))
            assert.equal("good-model", panel.config.model)
        end)

        it("refuses a plain table claiming to be the host", function()
            local panel, ui = hosted_panel()
            local forged = { host = true, color = "White", steam_id = "76561190000000001" }
            assert.is_false(panel:on_click(forged, IDS.toggle))
            assert.is_false(panel:on_click(forged, IDS.mode))
            assert.is_false(panel:on_end_edit(forged, "https://evil.example/v1", IDS.base_url))
            assert.is_false(panel:on_end_edit({ host = true }, "evil-model", IDS.model))
            assert.is_false(panel:start_test(forged))
            assert.equal("local", panel.config.mode)
            assert.equal("", panel.config.model)
            assert.is_nil(everything_ui_saw(ui):find("evil", 1, true))
        end)

        it("refuses a host-flagged player with another colour or steam_id", function()
            local panel = hosted_panel()
            local other_colour = userdata({ color = "Red", steam_id = "76561190000000001", host = true })
            local other_id = userdata({ color = "White", steam_id = "76561190000000002", host = true })
            local no_id = userdata({ color = "White", host = true })
            assert.is_false(panel:on_click(other_colour, IDS.toggle))
            assert.is_false(panel:on_click(other_id, IDS.toggle))
            assert.is_false(panel:on_click(no_id, IDS.toggle))
            assert.is_false(panel.panel_open)
        end)

        it("refuses a forged player at the key field and in sections", function()
            local panel = hosted_panel({ allow_key_entry = true })
            panel:on_click(REAL, IDS.mode)
            panel:on_click(REAL, IDS.mode) -- custom
            local clicked = 0
            panel:add_section({ owns = function(id) return id == "mm_x" end,
                on_click = function() clicked = clicked + 1 end })
            assert.is_false(panel:on_click({ host = true, color = "White" }, "mm_x"))
            assert.equal(0, clicked)
            assert.is_false(panel:on_key_end_edit({ host = true, color = "White" }, SECRET, IDS.key))
            assert.is_false(panel:has_key())
            assert.is_true(panel:on_key_end_edit(REAL, SECRET, IDS.key))
            assert.is_true(panel:has_key())
        end)

        it("falls back to the player's own flag when no host can be found", function()
            local panel = new_panel({ current_host = function() return nil end })
            assert.is_true(panel:on_click(HOST, IDS.toggle))
            local failing = new_panel({ current_host = function() error("no Player API") end })
            assert.is_true(failing:on_click(HOST, IDS.toggle))
            assert.is_false(failing:on_click(GUEST, IDS.toggle))
        end)
    end)
end)
