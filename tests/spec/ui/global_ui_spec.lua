-- Unit tests (mocked: TTS globals from tests/stubs/tts.lua and
-- tests/stubs/tts_ui.lua) for the host panel wiring in mod/global.lua.
-- luacheck: read globals onLoad onSave onPlayerConnect onPlayerDisconnect onPlayerChangeColor
-- luacheck: read globals mmUiClick mmUiEndEdit mmUiKeyEndEdit

local tts = require("tts")
local tts_ui = require("tts_ui")

local SECRET = "sk-test-" .. "not-a-real-key-0123456789"
local HANDLERS = { "onLoad", "onSave", "onPlayerConnect", "onPlayerDisconnect", "onPlayerChangeColor",
    "mmUiClick", "mmUiEndEdit", "mmUiKeyEndEdit" }

local function reset_modules()
    for name in pairs(package.loaded) do
        if name:find("^sdk%.") then package.loaded[name] = nil end
    end
end

-- Load mod/global.lua, optionally with in-TTS key entry switched on (the
-- shipped file has it off; this flips the constant in a copy of the source).
local function load_global(allow_key)
    local fh = assert(io.open("mod/global.lua", "r"))
    local src = fh:read("*a")
    fh:close()
    if allow_key then
        local replaced
        src, replaced = src:gsub("local ALLOW_IN_TTS_KEY_ENTRY = false", "local ALLOW_IN_TTS_KEY_ENTRY = true")
        assert(replaced == 1, "flag not found in mod/global.lua")
    end
    assert(load(src, "@mod/global.lua"))()
end

describe("mod/global.lua host panel wiring", function()
    local env, ui
    local host = tts_ui.player("White", "Host", true)
    local guest = tts_ui.player("Red", "Guest", false)

    before_each(function()
        env = tts.install()
        ui = tts_ui.install()
        reset_modules()
        for _, h in ipairs(HANDLERS) do _G[h] = nil end
    end)

    after_each(function()
        for _, h in ipairs(HANDLERS) do _G[h] = nil end
        tts_ui.uninstall()
        tts.uninstall()
    end)

    it("ships with in-TTS key entry OFF (gated on probe P07, audit D12)", function()
        local fh = assert(io.open("mod/global.lua", "r"))
        local src = fh:read("*a")
        fh:close()
        assert.truthy(src:find("local ALLOW_IN_TTS_KEY_ENTRY = false", 1, true))
        assert.truthy(src:find("WIRING POINT", 1, true))
    end)

    it("defines the handlers named in global.xml and the player events", function()
        load_global()
        for _, h in ipairs(HANDLERS) do assert.is_function(_G[h], h) end
    end)

    it("renders the panel on load, closed, with the version, and prints only the load lines", function()
        ui.players = { host, guest }
        load_global()
        onLoad("")
        assert.same({ "[MeepleMesh] MeepleMesh 0.0.0-dev (dev) loaded",
            require("sdk.host.runtime").NOTICE_DEFAULTS }, env.printed) -- #91
        assert.same({}, env.logged)
        assert.same({}, env.broadcast)
        assert.equal("false", ui.attributes.mm_panel.active)
        assert.equal("MeepleMesh 0.0.0-dev (dev)", ui.values.mm_version)
        assert.equal("Human", (ui.attributes.mm_seat_White_kind or {}).text)
        assert.equal("Human", (ui.attributes.mm_seat_Red_kind or {}).text)
        -- #10: the seat list comes from the adapter (X = White, O = Red); the
        -- other colours' rows are hidden and never rendered.
        assert.is_nil((ui.attributes.mm_seat_Blue_kind or {}).text)
        assert.equal("false", ui.attributes.mm_seat_Blue.active)
        assert.equal("true", ui.attributes.mm_seat_White.active)
    end)

    it("hides the disputed-moves section (#9) until the adjudicator has items", function()
        load_global()
        onLoad("")
        -- no game adapter runs yet, so the queue is nil and the section is off
        assert.equal("false", ui.attributes.mm_adj_root.active)
    end)

    it("routes UI events for the host and ignores other players", function()
        load_global()
        onLoad("")
        mmUiClick(guest, "-1", "mm_toggle")
        assert.equal("false", ui.attributes.mm_panel.active)
        mmUiClick(host, "-1", "mm_toggle")
        assert.equal("true", ui.attributes.mm_panel.active)
        mmUiEndEdit(guest, "evil-model", "mm_model")
        assert.equal("", ui.attributes.mm_model.text)
        mmUiEndEdit(host, "good-model", "mm_model")
        assert.equal("good-model", ui.attributes.mm_model.text)
    end)

    it("runs the connection test through sdk.providers (mocked WebRequest)", function()
        load_global()
        onLoad("")
        mmUiEndEdit(host, "m", "mm_model")
        mmUiClick(host, "-1", "mm_test")
        assert.equal("Testing connection...", ui.values.mm_test_status)
        assert.equal(1, #env.requests)
        local request = env.requests[1]
        assert.equal("POST", request.method)
        assert.truthy(request.url:find("/chat/completions", 1, true))
        assert.is_nil(request.headers and request.headers.Authorization)
        env:respond(1, {
            response_code = 200,
            text = '{"model":"m","choices":[{"message":{"role":"assistant","content":"ok"}}]}',
        })
        assert.truthy(tostring(ui.values.mm_test_status):find("^Connected to m"))
    end)

    -- #56: in TTS (v20.0.2 beta) UI.setValue changes a Text element's text
    -- but leaves a Button's label at its XML text, so the seat buttons read
    -- "Empty" while the seats were AI. Labels must use the "text" attribute.
    it("labels buttons with the text attribute, never UI.setValue (#56)", function()
        local fh = assert(io.open("mod/global.xml", "r"))
        local xml = fh:read("*a")
        fh:close()
        local buttons = {}
        for id in xml:gmatch('<Button id="([^"]+)"') do buttons[id] = true end
        assert.is_true(buttons.mm_seat_White_kind and buttons.mm_ttt_ai and buttons.mm_mode)
        local function no_button_set_value()
            for _, c in ipairs(ui.calls) do
                assert.is_false(c.fn == "setValue" and buttons[c.id] == true,
                    "UI.setValue on Button " .. tostring(c.id) .. " does not relabel it in TTS")
            end
        end
        local function label(id) return (ui.attributes[id] or {}).text end

        ui.players = { host }
        load_global()
        onLoad("")
        mmUiClick(host, "-1", "mm_mode") -- on panel open, everything is labelled
        mmUiClick(host, "-1", "mm_toggle")
        assert.equal("Human", label("mm_seat_White_kind"))
        assert.equal("Empty", label("mm_seat_Red_kind"))
        assert.equal("Medium", label("mm_seat_Red_budget"))
        mmUiClick(host, "-1", "mm_seat_White_kind") -- human -> ai (host now sits at an AI seat)
        assert.equal("AI", label("mm_seat_White_kind"))
        assert.equal("Conflict: Host is sitting at this AI seat", ui.values.mm_seat_White_info)
        mmUiClick(host, "-1", "mm_seat_Red_kind") -- empty -> human
        assert.equal("Human", label("mm_seat_Red_kind"))
        mmUiClick(host, "-1", "mm_seat_Red_kind") -- human -> ai
        assert.equal("AI", label("mm_seat_Red_kind"))
        assert.equal("AI", ui.values.mm_seat_Red_info)
        mmUiClick(host, "-1", "mm_seat_Red_budget")
        assert.equal("High", label("mm_seat_Red_budget"))
        assert.equal("Start AI", label("mm_ttt_ai"))
        no_button_set_value()

        local state = onSave()
        tts_ui.uninstall()
        ui = tts_ui.install()
        ui.players = { host }
        reset_modules()
        load_global()
        onLoad(state)
        assert.equal("AI", label("mm_seat_White_kind"))
        assert.equal("AI", label("mm_seat_Red_kind"))
        assert.equal("High", label("mm_seat_Red_budget"))
        assert.equal("Start AI", label("mm_ttt_ai"))
        no_button_set_value()
    end)

    it("persists non-secret settings through onSave/onLoad as small JSON", function()
        load_global()
        onLoad("")
        mmUiClick(host, "-1", "mm_mode") -- connector
        mmUiEndEdit(host, "cloud-model", "mm_model")
        mmUiEndEdit(host, "45", "mm_timeout")
        mmUiClick(host, "-1", "mm_seat_Red_kind") -- empty -> human
        mmUiClick(host, "-1", "mm_seat_Red_kind") -- human -> ai
        mmUiEndEdit(host, "90", "mm_seat_Red_timeout")
        local state = onSave()
        assert.is_string(state)
        assert.is_true(#state < 2048, "onSave payload is " .. #state .. " bytes")
        local data = JSON.decode(state)
        assert.equal("meeplemesh", data.format)
        assert.equal(1, data.version)
        assert.equal("connector", data.sections.host_config.mode)
        assert.equal("ai", data.sections.host_config.seats.Red.kind)

        -- reload (also what a rewind does): a fresh UI, same settings
        tts_ui.uninstall()
        ui = tts_ui.install()
        reset_modules()
        load_global()
        onLoad(state)
        assert.equal("cloud-model", ui.attributes.mm_model.text)
        assert.equal("45", ui.attributes.mm_timeout.text)
        assert.equal("AI", (ui.attributes.mm_seat_Red_kind or {}).text)
        assert.equal("90", ui.attributes.mm_seat_Red_timeout.text)
        assert.equal(state, onSave())
    end)

    it("loads a save from the earlier format (no envelope)", function()
        load_global()
        onLoad("")
        mmUiEndEdit(host, "m", "mm_model")
        -- Build the legacy text from a real envelope: the same host_config,
        -- saved the old way (JSON.encode({ host_config = ... }), no envelope).
        local data = JSON.decode(onSave())
        data.sections.host_config.model = "legacy-model"
        local legacy = JSON.encode({ host_config = data.sections.host_config })

        tts_ui.uninstall()
        ui = tts_ui.install()
        reset_modules()
        load_global()
        onLoad(legacy)
        assert.equal("legacy-model", ui.attributes.mm_model.text)
    end)

    it("keeps a save from a newer MeepleMesh version untouched", function()
        load_global()
        local newer = JSON.encode({ format = "meeplemesh", version = 99, sections = {} })
        onLoad(newer)
        local warnings = 0
        for _, line in ipairs(env.printed) do
            if tostring(line):find("newer MeepleMesh version", 1, true) then warnings = warnings + 1 end
        end
        assert.equal(1, warnings)
        assert.equal(newer, onSave())
        mmUiEndEdit(host, "changed-after-load", "mm_model") -- a UI change must not matter
        assert.equal(newer, onSave())
    end)

    it("ignores a corrupt or foreign script_state", function()
        load_global()
        onLoad("{not json")
        assert.equal("", ui.attributes.mm_model.text)
        local warned = false
        for _, line in ipairs(env.printed) do
            if tostring(line):find("could not be read", 1, true) then warned = true end
        end
        assert.is_true(warned, "no corrupt-save warning printed")
        onLoad('{"other":1}')
        assert.equal("Empty", (ui.attributes.mm_seat_Red_kind or {}).text)
        assert.equal(3, #env.printed) -- the foreign save is ignored silently
    end)

    it("drops settings that look like an API key and warns once", function()
        load_global()
        onLoad("")
        mmUiEndEdit(host, "sk-" .. "abc12345", "mm_model")
        local state = onSave()
        assert.is_string(state)
        assert.is_nil(state:find("sk-abc12345", 1, true))
        local function key_warnings()
            local n = 0
            for _, line in ipairs(env.printed) do
                if tostring(line):find("not saved because they look like an API key: host_config", 1, true) then
                    n = n + 1
                end
            end
            return n
        end
        assert.equal(1, key_warnings())
        assert.is_nil(onSave():find("sk-abc12345", 1, true))
        assert.equal(1, key_warnings()) -- the second save does not warn again
        mmUiEndEdit(host, "normal-model", "mm_model")
        assert.truthy(onSave():find("normal-model", 1, true)) -- saved again, nothing dropped
        assert.equal(1, key_warnings())
        mmUiEndEdit(host, "sk-" .. "abc12345", "mm_model")
        onSave()
        assert.equal(2, key_warnings()) -- the warning state was reset, so it warns again
    end)

    it("keeps the loaded save text when a later save fails", function()
        load_global()
        onLoad("")
        mmUiEndEdit(host, "cloud-model", "mm_model")
        local state = onSave()
        assert.is_string(state)
        assert.is_true(#state > 0, "the configured save is not empty")

        -- Reload the saved envelope, then make the next save fail (JSON.encode
        -- raises): onSave must return the loaded text, not "" which would wipe
        -- the host's saved settings. The original encoder is restored even if
        -- the test fails (the finally Lua 5.2 lacks).
        tts_ui.uninstall()
        ui = tts_ui.install()
        reset_modules()
        load_global()
        onLoad(state)
        local original = JSON.encode
        local ok, err = pcall(function()
            rawset(JSON, "encode", function() error("encoder exploded", 0) end)
            local failed = onSave()
            assert.equal(state, failed)
            local n = 0
            for _, line in ipairs(env.printed) do
                if tostring(line):find("Settings could not be saved", 1, true) then n = n + 1 end
            end
            assert.equal(1, n, "the 'could not be saved' warning was not printed")
        end)
        rawset(JSON, "encode", original)
        if not ok then error(err) end
    end)

    it("warns once when saving keeps failing", function()
        load_global()
        onLoad("")
        local original = JSON.encode
        local ok, err = pcall(function()
            rawset(JSON, "encode", function() error("encoder exploded", 0) end)
            assert.equal("", onSave()) -- a fresh game has nothing good to keep
            onSave()
            onSave()
        end)
        rawset(JSON, "encode", original)
        if not ok then error(err) end
        local n = 0
        for _, line in ipairs(env.printed) do
            if tostring(line):find("Settings could not be saved", 1, true) then n = n + 1 end
        end
        assert.equal(1, n, "the error warning repeated on a later checkpoint")
    end)

    it("saved state contains no key, with key entry switched on (audit D12)", function()
        load_global(true)
        onLoad("")
        mmUiClick(host, "-1", "mm_mode")
        mmUiClick(host, "-1", "mm_mode") -- custom
        mmUiEndEdit(host, "https://api.example.com/v1", "mm_base_url")
        mmUiEndEdit(host, "m", "mm_model")
        mmUiKeyEndEdit(host, SECRET, "mm_key")
        assert.equal("", ui.attributes.mm_key.text)
        assert.equal("Key set for this session (memory only)", ui.values.mm_key_status)
        local state = onSave()
        assert.is_nil(state:find(SECRET, 1, true))
        assert.is_nil(state:lower():find("key", 1, true))
        for _, list in ipairs({ env.printed, env.broadcast }) do
            for _, line in ipairs(list) do
                assert.is_nil(tostring(line.message or line):find(SECRET, 1, true))
            end
        end
        assert.same({}, env.logged)
        for _, call in ipairs(ui.calls) do
            assert.is_nil(tostring(call.value):find(SECRET, 1, true))
        end
        -- after a reload the key is gone and must be typed again
        reset_modules()
        load_global(true)
        onLoad(state)
        assert.equal("No key set", ui.values.mm_key_status)
    end)

    it("never saves a typed key, even one that leaks into a setting (audit D12)", function()
        load_global(true)
        onLoad("")
        mmUiClick(host, "-1", "mm_mode")
        mmUiClick(host, "-1", "mm_mode") -- custom
        mmUiEndEdit(host, "https://api.example.com/v1", "mm_base_url")
        mmUiEndEdit(host, "m", "mm_model")
        mmUiKeyEndEdit(host, SECRET, "mm_key")
        local state = onSave()
        assert.is_string(state)
        assert.is_nil(state:find(SECRET, 1, true))
        -- the in-memory key detector also catches the key inside a setting value
        mmUiEndEdit(host, "m " .. SECRET, "mm_model")
        state = onSave()
        assert.is_nil(state:find(SECRET, 1, true))
    end)

    -- #10: the seats are the adapter's X (White) and O (Red) seats.
    it("keeps assignments intact as players join, switch colour and leave", function()
        load_global()
        onLoad("")
        mmUiEndEdit(host, "m", "mm_model")
        mmUiClick(host, "-1", "mm_seat_Red_kind")
        mmUiClick(host, "-1", "mm_seat_Red_kind") -- Red: AI
        local before = JSON.decode(onSave()).sections.host_config.seats

        local bob = tts_ui.player("Red", "Bob", false)
        ui.players = { host, bob }
        onPlayerConnect(bob)
        assert.truthy(ui.values.mm_seat_Red_info:find("Bob"))
        assert.truthy(ui.values.mm_start_status:find("can't start"))

        bob.color = "Green" -- not a seat of this game
        onPlayerChangeColor("Green")
        assert.equal("AI", ui.values.mm_seat_Red_info)
        assert.equal("AI seats: settings valid, connection not tested yet", ui.values.mm_start_status)

        bob.color = "Red"
        onPlayerChangeColor("Red")
        onPlayerDisconnect(bob) -- Bob is still listed during the event here
        assert.equal("AI", ui.values.mm_seat_Red_info)
        ui.players = { host }
        env.wait:advance(0)
        assert.equal("AI", ui.values.mm_seat_Red_info)

        assert.same(before, JSON.decode(onSave()).sections.host_config.seats)
    end)

    it("treats the disconnecting player's colour as empty", function()
        load_global()
        onLoad("")
        local bob = tts_ui.player("Red", "Bob", false)
        ui.players = { host, bob }
        onPlayerConnect(bob)
        assert.equal("Seated: Bob (seat marked Empty)", ui.values.mm_seat_Red_info)
        onPlayerDisconnect(bob)
        assert.equal("", ui.values.mm_seat_Red_info)
    end)

    it("handlers are safe before onLoad", function()
        load_global()
        assert.equal("", onSave())
        mmUiClick(host, "-1", "mm_toggle")
        mmUiEndEdit(host, "x", "mm_model")
        mmUiKeyEndEdit(host, "x", "mm_key")
        onPlayerConnect(host)
        assert.same({}, ui.calls)
    end)
end)

describe("tests/stubs/tts_ui.lua (mock self-test)", function()
    after_each(function() tts_ui.uninstall() end)

    it("is labelled as a mock and records UI calls", function()
        assert.is_true(tts_ui.MOCK)
        local env = tts_ui.install()
        UI.setAttribute("a", "text", "x")
        UI.setValue("b", "y")
        assert.equal("x", UI.getAttribute("a", "text"))
        assert.equal("y", UI.getValue("b"))
        assert.equal(2, #env.calls)
        env.players = { tts_ui.player("Red") }
        assert.equal("Red player", Player.getPlayers()[1].steam_name)
    end)

    it("round-trips JSON", function()
        local json = tts_ui.json
        local value = { a = { 1, 2, 3 }, b = "q\"uo\\te\n\1", c = true, d = { e = false }, f = 1.5 }
        assert.same(value, json.decode(json.encode(value)))
        assert.equal('{"a":[1,2],"b":{}}', json.encode({ a = { 1, 2 }, b = {} }))
        assert.is_nil(json.decode("null"))
        assert.equal(-12.5, json.decode(" -1.25e1 "))
        assert.has_error(function() json.decode("{") end)
        assert.has_error(function() json.decode("[1 2]") end)
        assert.has_error(function() json.decode("1 x") end)
        assert.has_error(function() json.decode('"abc') end)
        assert.has_error(function() json.decode('"\\x"') end)
        assert.has_error(function() json.decode('{1:2}') end)
        assert.has_error(function() json.decode('{"a" 2}') end)
        assert.has_error(function() json.decode('{"a":2 "b":1}') end)
        assert.has_error(function() json.decode("@") end)
        assert.has_error(function() json.encode({ [true] = 1 }) end)
        assert.has_error(function() json.encode(math.huge) end)
        assert.has_error(function() json.encode(print) end)
        assert.equal("\1", json.decode('"\\u0001"'))
    end)

    it("leaves an existing JSON global alone", function()
        local existing = { encode = function() end }
        rawset(_G, "JSON", existing)
        tts_ui.install()
        assert.equal(existing, JSON)
        tts_ui.uninstall()
        assert.equal(existing, rawget(_G, "JSON"))
        rawset(_G, "JSON", nil)
    end)
end)
