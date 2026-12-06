-- Unit tests for sdk/ui/host_config.lua (pure Lua; no TTS stubs needed).

local host_config = require("sdk.ui.host_config")

local function config_with(fields)
    local c = host_config.defaults()
    for k, v in pairs(fields or {}) do c[k] = v end
    return c
end

describe("sdk.ui.host_config", function()
    describe("defaults and modes", function()
        it("starts in local mode with the first preset and no key fields", function()
            local c = host_config.defaults()
            assert.equal("local", c.mode)
            assert.equal("ollama", c.preset)
            assert.equal("http://127.0.0.1:11434/v1", c.base_url)
            assert.equal("", c.model)
            assert.equal(60, c.timeout_s)
            assert.same({}, c.seats)
            for k in pairs(c) do
                assert.is_nil(k:lower():find("key"), k)
            end
        end)

        it("offers local, connector and custom modes", function()
            assert.same({ "local", "connector", "custom" }, host_config.MODES)
            for _, m in ipairs(host_config.MODES) do assert.is_string(host_config.MODE_LABELS[m]) end
        end)

        it("switching mode resets the base URL to the mode default", function()
            local c = host_config.defaults()
            assert.is_true(host_config.set_mode(c, "connector"))
            assert.equal("http://127.0.0.1:" .. host_config.CONNECTOR_DEFAULT_PORT .. "/v1", c.base_url)
            assert.is_true(host_config.set_mode(c, "custom"))
            assert.equal("", c.base_url)
            assert.is_true(host_config.set_mode(c, "local"))
            assert.equal("ollama", c.preset)
            assert.equal("http://127.0.0.1:11434/v1", c.base_url)
            assert.is_false(host_config.set_mode(c, "cloud"))
            assert.equal("local", c.mode)
        end)

        it("connector base URL uses the given port", function()
            assert.equal("http://127.0.0.1:9000/v1", host_config.connector_base_url(9000))
        end)

        it("presets set the URL; 'other' keeps it; unknown presets are refused", function()
            local c = host_config.defaults()
            assert.is_true(host_config.set_preset(c, "lmstudio"))
            assert.equal("http://127.0.0.1:1234/v1", c.base_url)
            assert.is_true(host_config.set_preset(c, "other"))
            assert.equal("http://127.0.0.1:1234/v1", c.base_url)
            assert.is_false(host_config.set_preset(c, "nope"))
        end)

        it("editing the URL in local mode switches the preset to other", function()
            local c = host_config.defaults()
            host_config.set_base_url(c, "  http://127.0.0.1:5000/v1 ")
            assert.equal("http://127.0.0.1:5000/v1", c.base_url)
            assert.equal("other", c.preset)
            host_config.set_preset(c, "ollama")
            host_config.set_base_url(c, "http://127.0.0.1:11434/v1")
            assert.equal("ollama", c.preset)
        end)

        it("cycles through lists with wrap-around", function()
            assert.equal("ai", host_config.cycle(host_config.SEAT_KINDS, "human"))
            assert.equal("human", host_config.cycle(host_config.SEAT_KINDS, "empty"))
            assert.equal("human", host_config.cycle(host_config.SEAT_KINDS, "garbage"))
        end)

        it("parses timeouts", function()
            assert.equal(30, host_config.parse_timeout(" 30 ", false))
            assert.equal(2.5, host_config.parse_timeout("2.5", false))
            assert.is_nil(host_config.parse_timeout("", true))
            assert.equal("", host_config.parse_timeout("", false))
            assert.equal("abc", host_config.parse_timeout("abc", true))
        end)
    end)

    describe("URL validation", function()
        local good = {
            "http://127.0.0.1:11434/v1", "https://api.example.com/v1", "http://localhost:1234",
            "HTTPS://Example.COM", "http://[::1]:8080/v1", "http://192.168.1.20:8000/v1",
            "https://my-host.example.org:443/openai/v1",
        }
        for _, url in ipairs(good) do
            it("accepts " .. url, function()
                local parts, err = host_config.parse_url(url)
                assert.is_nil(err)
                assert.is_table(parts)
            end)
        end

        local bad = {
            { nil, "Enter a base URL" },
            { "", "Enter a base URL" },
            { "127.0.0.1:11434", "must start with http" },
            { "ftp://example.com", "must start with http" },
            { "http://exa mple.com", "spaces" },
            { "http://user:pw@example.com/v1", "credentials" },
            { "https://example.com/v1?key=abc", "query" },
            { "https://example.com/v1#frag", "query" },
            { "http:///v1", "needs a host" },
            { "http://example.com:/v1", "Port" },
            { "http://example.com:70000", "Port must be between" },
            { "http://-bad-.com", "not valid" },
            { "http://a..b", "not valid" },
            { "http://exa_mple.com", "not valid" },
            { "https://" .. string.rep("a", 2050), "too long" },
        }
        for _, case in ipairs(bad) do
            it("rejects " .. tostring(case[1]):sub(1, 40), function()
                local parts, err = host_config.parse_url(case[1])
                assert.is_nil(parts)
                assert.truthy(err:find(case[2], 1, true), err)
            end)
        end

        it("parses scheme, host, port and path", function()
            assert.same({ scheme = "http", host = "127.0.0.1", port = 11434, path = "/v1" },
                host_config.parse_url("http://127.0.0.1:11434/v1"))
            assert.same({ scheme = "https", host = "example.com", path = "" },
                host_config.parse_url("https://example.com"))
        end)
    end)

    describe("validate_connection", function()
        it("reports a missing model and a bad URL inline", function()
            local errors = host_config.validate_connection(config_with({ base_url = "nope", model = "" }))
            assert.truthy(errors.base_url:find("http"))
            assert.equal("Enter a model name", errors.model)
            assert.is_nil(errors.timeout_s)
        end)

        it("accepts a complete local config, with the untested-http warning (D9)", function()
            local errors, warnings = host_config.validate_connection(config_with({ model = "m" }))
            assert.is_nil(host_config.first_message(errors))
            assert.truthy(warnings.base_url:find("P04"))
        end)

        it("requires a loopback URL in connector mode", function()
            local c = config_with({ model = "m" })
            host_config.set_mode(c, "connector")
            assert.is_nil(host_config.first_message((host_config.validate_connection(c))))
            c.base_url = "https://api.example.com/v1"
            assert.truthy(host_config.validate_connection(c).base_url:find("Connector"))
        end)

        it("warns about remote URLs in local mode and plain http in custom mode", function()
            local c = config_with({ model = "m", base_url = "https://lan.example.com/v1" })
            local errors, warnings = host_config.validate_connection(c)
            assert.is_nil(errors.base_url)
            assert.truthy(warnings.base_url:find("leave your machine"))
            c.mode = "custom"
            c.base_url = "http://api.example.com/v1"
            errors, warnings = host_config.validate_connection(c)
            assert.is_nil(errors.base_url)
            assert.truthy(warnings.base_url:find("not encrypted"))
        end)

        it("checks timeouts and modes", function()
            local errors = host_config.validate_connection(config_with({ model = "m", timeout_s = "abc" }))
            assert.truthy(errors.timeout_s:find("number"))
            errors = host_config.validate_connection(config_with({ model = "m", timeout_s = 0 }))
            assert.truthy(errors.timeout_s:find("between"))
            errors = host_config.validate_connection(config_with({ model = "m", timeout_s = 0 / 0 }))
            assert.truthy(errors.timeout_s)
            errors = host_config.validate_connection(config_with({ model = "m", mode = "x" }))
            assert.truthy(errors.mode)
        end)

        it("rejects over-long or control-character model names", function()
            local errors = host_config.validate_connection(config_with({ model = string.rep("m", 201) }))
            assert.truthy(errors.model:find("too long"))
            errors = host_config.validate_connection(config_with({ model = "a\nb" }))
            assert.truthy(errors.model:find("control"))
            errors = host_config.validate_connection(config_with({ model = 5 }))
            assert.truthy(errors.model)
        end)
    end)

    describe("seats", function()
        it("validates a seat", function()
            local seat = host_config.default_seat("ai")
            assert.is_nil(host_config.first_message(host_config.validate_seat(seat)))
            seat.timeout_s = 1000
            assert.truthy(host_config.validate_seat(seat).timeout_s)
            seat.timeout_s = nil
            seat.budget = "huge"
            assert.truthy(host_config.validate_seat(seat).budget)
            seat.budget = "low"
            seat.kind = "robot"
            assert.truthy(host_config.validate_seat(seat).kind)
            assert.truthy(host_config.validate_seat(nil).kind)
        end)

        it("flags a player sitting at an AI seat", function()
            local seat = host_config.default_seat("ai")
            assert.truthy(host_config.validate_seat(seat, true).kind:find("player is sitting"))
            seat.kind = "human"
            assert.is_nil(host_config.validate_seat(seat, true).kind)
        end)

        it("effective settings apply seat overrides", function()
            local c = config_with({ model = "default-m", timeout_s = 60 })
            c.seats.Red = { kind = "ai", model = "big-m", budget = "high", timeout_s = 120 }
            c.seats.Blue = { kind = "ai", model = "", budget = "low", timeout_s = nil }
            assert.same({ mode = "local", base_url = c.base_url, model = "big-m", timeout_s = 120, budget = "high" },
                host_config.effective(c, "Red"))
            assert.same({ mode = "local", base_url = c.base_url, model = "default-m", timeout_s = 60, budget = "low" },
                host_config.effective(c, "Blue"))
            assert.equal("medium", host_config.effective(c, nil).budget)
            assert.equal("default-m", host_config.effective(c, "Green").model)
        end)
    end)

    describe("can_start", function()
        it("allows a game with no AI seats even if the connection is invalid", function()
            local c = config_with({ base_url = "bad" })
            c.seats.Red = host_config.default_seat("human")
            local ok, reasons = host_config.can_start(c, { "Red" })
            assert.is_true(ok)
            assert.same({}, reasons)
        end)

        it("blocks AI seats when the connection config is invalid", function()
            local c = config_with({ base_url = "bad", model = "" })
            c.seats.Red = host_config.default_seat("ai")
            local ok, reasons = host_config.can_start(c, { "Red" })
            assert.is_false(ok)
            assert.equal(2, #reasons)
        end)

        it("does not need a default model when every AI seat overrides it", function()
            local c = config_with({ model = "" })
            c.seats.Red = host_config.default_seat("ai")
            c.seats.Red.model = "m"
            assert.is_true((host_config.can_start(c)))
            c.seats.Blue = host_config.default_seat("ai")
            assert.is_false((host_config.can_start(c)))
        end)

        it("blocks an AI seat with a seated player or a bad seat setting", function()
            local c = config_with({ model = "m" })
            c.seats.Red = host_config.default_seat("ai")
            c.seats.Blue = host_config.default_seat("ai")
            c.seats.Blue.timeout_s = "x"
            local ok, reasons = host_config.can_start(c, { "Red", "Blue" }, { Red = true })
            assert.is_false(ok)
            assert.truthy(reasons[1]:find("^Red: "))
            assert.truthy(reasons[2]:find("^Blue: "))
        end)
    end)

    describe("saved form", function()
        it("round-trips the non-secret settings", function()
            local c = config_with({ model = "m1", timeout_s = 45 })
            host_config.set_mode(c, "custom")
            c.base_url = "https://api.example.com/v1"
            c.seats.Red = { kind = "ai", model = "m2", budget = "high", timeout_s = 90 }
            c.seats.Blue = { kind = "human", model = "", budget = "medium" }
            local restored = host_config.from_saved(host_config.to_saved(c))
            assert.same(c, restored)
        end)

        it("never saves key-like fields, even if a caller adds them", function()
            local c = config_with({ model = "m" })
            c.api_key = "SECRET-123"
            c.key = "SECRET-123"
            c.seats.Red = { kind = "ai", model = "", budget = "low", api_key = "SECRET-123" }
            local saved = host_config.to_saved(c)
            local function walk(t)
                for k, v in pairs(t) do
                    assert.is_nil(tostring(k):lower():find("key"))
                    if type(v) == "table" then walk(v) else assert.not_equal("SECRET-123", v) end
                end
            end
            walk(saved)
            assert.same({ "kind", "model", "budget" }, (function()
                local keys = {}
                for k in pairs(saved.seats.Red) do keys[#keys + 1] = k end
                table.sort(keys, function(a, b)
                    local order = { kind = 1, model = 2, budget = 3 }
                    return order[a] < order[b]
                end)
                return keys
            end)())
        end)

        it("drops invalid values and ignores garbage on load", function()
            local saved = host_config.to_saved(config_with({ timeout_s = "abc", mode = "zzz", preset = "q" }))
            assert.is_nil(saved.timeout_s)
            assert.equal("local", saved.mode)
            assert.equal("other", saved.preset)
            assert.same(host_config.defaults(), host_config.from_saved(nil))
            assert.same(host_config.defaults(), host_config.from_saved("x"))
            assert.same(host_config.defaults(), host_config.from_saved({ schema = 99, mode = "custom" }))
            local c = host_config.from_saved({
                schema = 1, mode = "connector", base_url = 5, model = {}, timeout_s = -1, api_key = "k",
                seats = { Red = { kind = "x", budget = "y", model = 3, timeout_s = 9999 }, [1] = {}, Blue = "z" },
            })
            assert.equal("connector", c.mode)
            assert.equal(host_config.connector_base_url(), c.base_url)
            assert.equal("", c.model)
            assert.equal(60, c.timeout_s)
            assert.is_nil(c.api_key)
            assert.same({ Red = { kind = "empty", model = "", budget = "medium" } }, c.seats)
        end)

        it("stays small", function()
            local c = config_with({ model = string.rep("m", 500), base_url = string.rep("u", 5000) })
            local saved = host_config.to_saved(c)
            assert.equal(host_config.MAX_MODEL_LENGTH, #saved.model)
            assert.equal(host_config.MAX_URL_LENGTH, #saved.base_url)
        end)
    end)
end)
