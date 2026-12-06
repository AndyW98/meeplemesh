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

    it("renders the panel on load, closed, with the version, and prints only the load line", function()
        ui.players = { host, guest }
        load_global()
        onLoad("")
        assert.same({ "[MeepleMesh] MeepleMesh 0.0.0-dev (dev) loaded" }, env.printed)
        assert.same({}, env.logged)
        assert.same({}, env.broadcast)
        assert.equal("false", ui.attributes.mm_panel.active)
        assert.equal("MeepleMesh 0.0.0-dev (dev)", ui.values.mm_version)
        assert.equal("Human", ui.values.mm_seat_White_kind)
        assert.equal("Human", ui.values.mm_seat_Red_kind)
        assert.equal("Empty", ui.values.mm_seat_Blue_kind)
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
        assert.equal("connector", data.host_config.mode)
        assert.equal("ai", data.host_config.seats.Red.kind)

        -- reload (also what a rewind does): a fresh UI, same settings
        tts_ui.uninstall()
        ui = tts_ui.install()
        reset_modules()
        load_global()
        onLoad(state)
        assert.equal("cloud-model", ui.attributes.mm_model.text)
        assert.equal("45", ui.attributes.mm_timeout.text)
        assert.equal("AI", ui.values.mm_seat_Red_kind)
        assert.equal("90", ui.attributes.mm_seat_Red_timeout.text)
        assert.equal(state, onSave())
    end)

    it("ignores a corrupt or foreign script_state", function()
        load_global()
        onLoad("{not json")
        assert.equal("", ui.attributes.mm_model.text)
        onLoad('{"other":1}')
        assert.equal("Empty", ui.values.mm_seat_Red_kind)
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

    it("keeps assignments intact as players join, switch colour and leave", function()
        load_global()
        onLoad("")
        mmUiEndEdit(host, "m", "mm_model")
        mmUiClick(host, "-1", "mm_seat_Blue_kind")
        mmUiClick(host, "-1", "mm_seat_Blue_kind") -- Blue: AI
        local before = JSON.decode(onSave()).host_config.seats

        local bob = tts_ui.player("Blue", "Bob", false)
        ui.players = { host, bob }
        onPlayerConnect(bob)
        assert.truthy(ui.values.mm_seat_Blue_info:find("Bob"))
        assert.truthy(ui.values.mm_start_status:find("can't start"))

        bob.color = "Green"
        onPlayerChangeColor("Green")
        assert.equal("AI", ui.values.mm_seat_Blue_info)
        assert.equal("Seated: Bob (seat marked Empty)", ui.values.mm_seat_Green_info)
        assert.equal("AI seats: ready", ui.values.mm_start_status)

        onPlayerDisconnect(bob) -- Bob is still listed during the event here
        assert.equal("", ui.values.mm_seat_Green_info)
        ui.players = { host }
        env.wait:advance(0)
        assert.equal("", ui.values.mm_seat_Green_info)

        assert.same(before, JSON.decode(onSave()).host_config.seats)
    end)

    it("treats the disconnecting player's colour as empty", function()
        load_global()
        onLoad("")
        local bob = tts_ui.player("Blue", "Bob", false)
        ui.players = { host, bob }
        onPlayerConnect(bob)
        assert.equal("Seated: Bob (seat marked Empty)", ui.values.mm_seat_Blue_info)
        onPlayerDisconnect(bob)
        assert.equal("", ui.values.mm_seat_Blue_info)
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
