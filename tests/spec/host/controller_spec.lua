-- Unit tests (mocked: tests/stubs/tts.lua, tests/stubs/tts_ui.lua and the
-- XML UI mock tests/spec/ui/mock_xml_ui.lua) for the controller object entry
-- mod/controller.lua (issue #66). Nothing here ran in TTS: whether an object
-- script can read and extend the Global UI is probe P12 (C1-C8).

local tts = require("tts")
local tts_ui = require("tts_ui")
local mock_ui = require("tests.spec.ui.mock_xml_ui")

local HANDLERS = { "onLoad", "onSave", "onDestroy", "onPlayerConnect", "onPlayerDisconnect", "onPlayerChangeColor",
    "onObjectDrop", "onObjectStateChange", "onChat", "mmUiClick", "mmUiEndEdit", "mmUiKeyEndEdit" }

local function read(path)
    local fh = assert(io.open(path, "rb"))
    local text = fh:read("*a")
    fh:close()
    return text
end

local function reset_modules()
    for name in pairs(package.loaded) do
        if name:find("^sdk%.") or name:find("^adapters%.") then package.loaded[name] = nil end
    end
end

local function mod_part(list)
    local out = {}
    for _, el in ipairs(list) do
        if el.attributes.id ~= "mm_host_wrapper" then out[#out + 1] = el end
    end
    return out
end

describe("mod/controller.lua (mocked TTS)", function()
    local env, ui, global_ui, object_ui, host, guest

    -- Boot the controller with the given Global UI mock options.
    local function boot(global_options)
        env = tts.install()
        ui = tts_ui.install()
        host = tts_ui.player("White", "Host", true)
        guest = tts_ui.player("Red", "Guest", false)
        ui.players = { host, guest }
        global_ui = mock_ui.new(mock_ui.mod_ui(), global_options)
        object_ui = mock_ui.new({})
        _G.UI = global_ui.instance
        _G.self = tts.userdata({ getGUID = function() return "c0ffee" end, UI = object_ui.instance })
        reset_modules()
        package.preload["sdk.build_ui"] = function() return { global = read("mod/global.xml") } end
        for _, h in ipairs(HANDLERS) do _G[h] = nil end
        dofile("mod/controller.lua")
    end

    after_each(function()
        for _, h in ipairs(HANDLERS) do _G[h] = nil end
        package.preload["sdk.build_ui"] = nil
        _G.self = nil
        tts_ui.uninstall()
        tts.uninstall()
        reset_modules()
    end)

    it("adds the host panel to the mod's Global UI and keeps every original element", function()
        boot()
        _G.onLoad("")
        assert.equal("[MeepleMesh] MeepleMesh 0.0.0-dev (dev) loaded", env.printed[1])
        assert.same(mock_ui.mod_ui(), mod_part(global_ui.list))
        assert.equal(#mock_ui.mod_ui() + 1, #global_ui.list)
        assert.equal(0, global_ui.count("setXml"))
        assert.equal(0, #object_ui.calls)
        -- the panel's version text reached the merged UI
        assert.equal("MeepleMesh 0.0.0-dev (dev)", global_ui.values.mm_version)
        -- nothing touched the mod's own elements
        for _, c in ipairs(global_ui.calls) do
            if c.fn == "setAttribute" or c.fn == "setValue" then assert.matches("^mm", c.args[1]) end
        end
    end)

    it("does not load the tic-tac-toe adapter (generic mode)", function()
        boot()
        _G.onLoad("")
        for name in pairs(package.loaded) do assert.is_nil(name:find("^adapters%."), name) end
        assert.is_table(package.loaded["sdk.host.generic_mode"])
    end)

    it("sends every panel value again a few frames after the panel was added", function()
        boot()
        _G.onLoad("")
        local before = global_ui.count("setValue")
        env.wait:advance(0)
        env.wait:advance(0)
        env.wait:advance(0)
        assert.is_true(global_ui.count("setValue") > before)
    end)

    it("routes the panel's handlers to the controller and accepts only the host", function()
        boot()
        _G.onLoad("")
        assert.equal("c0ffee/mmUiClick", mock_ui.find(global_ui.list, "mm_toggle").attributes.onClick)
        _G.mmUiClick(guest, "-1", "mm_toggle")
        assert.not_equal("true", (global_ui.attributes.mm_panel or {}).active)
        _G.mmUiClick(host, "-1", "mm_toggle")
        assert.equal("true", global_ui.attributes.mm_panel.active)
    end)

    it("saves its settings in its own script state and restores them", function()
        boot()
        _G.onLoad("")
        _G.mmUiEndEdit(host, "my-model", "mm_model")
        for _ = 1, 3 do
            if (global_ui.attributes.mm_seat_Red_kind or {}).text == "AI" then break end
            _G.mmUiClick(host, "-1", "mm_seat_Red_kind")
        end
        assert.equal("AI", global_ui.attributes.mm_seat_Red_kind.text)
        local text = _G.onSave()
        local data = JSON.decode(text)
        assert.equal("meeplemesh", data.format)
        assert.equal("ai", data.sections.host_config.seats.Red.kind)
        assert.is_table(data.sections.sandbox)
        assert.is_table(data.sections.agents)
        assert.is_nil(data.sections.game) -- no tic-tac-toe state in generic mode
        -- reload: the seat comes back, and the panel is replaced, not duplicated
        _G.onLoad(text)
        assert.equal(#mock_ui.mod_ui() + 1, #global_ui.list)
        -- #91: the host is told the settings came back
        local restored = false
        for _, line in ipairs(env.printed) do
            if line == require("sdk.host.runtime").NOTICE_RESTORED then restored = true end
        end
        assert.is_true(restored)
        local again = JSON.decode(_G.onSave())
        assert.equal("ai", again.sections.host_config.seats.Red.kind)
        assert.equal("my-model", again.sections.host_config.model)
    end)

    it("falls back to the object's own UI when the Global UI cannot be read, without writing it", function()
        boot({ unreadable = true })
        _G.onLoad("")
        assert.equal(0, global_ui.count("setXmlTable"))
        assert.equal(0, global_ui.count("setXml"))
        assert.equal(0, global_ui.count("setAttribute"))
        assert.equal(1, #object_ui.list)
        assert.equal("mmUiClick", mock_ui.find(object_ui.list, "mm_toggle").attributes.onClick)
        local said = table.concat(env.printed, "\n")
        assert.matches("shown on the controller object instead", said)
        _G.mmUiClick(host, "-1", "mm_toggle")
        assert.equal("true", object_ui.attributes.mm_panel.active)
    end)

    it("takes its panel out of the Global UI when the controller is deleted", function()
        boot()
        _G.onLoad("")
        _G.mmUiClick(host, "-1", "mm_toggle")
        _G.onDestroy()
        assert.same(mock_ui.mod_ui(), global_ui.list)
        local calls = #global_ui.calls
        _G.mmUiClick(host, "-1", "mm_close") -- a late click changes nothing
        assert.equal(calls, #global_ui.calls)
    end)

    it("never writes an API key into the script state or chat", function()
        boot()
        _G.onLoad("")
        local key = "sk-" .. string.rep("Zq7", 12)
        _G.mmUiEndEdit(host, key, "mm_model") -- pasted into the wrong field
        _G.mmUiKeyEndEdit(host, key, "mm_key") -- key entry is off: ignored
        local text = _G.onSave()
        assert.is_nil(text:find(key, 1, true))
        for _, line in ipairs(env.printed) do assert.is_nil(line:find(key, 1, true)) end
        for _, entry in ipairs(env.logged) do assert.is_nil(tostring(entry.value):find(key, 1, true)) end
    end)

    it("routes players' chat commands to generic mode and leaves the message alone (onChat UNVERIFIED, #16)",
        function()
            boot()
            _G.onLoad("")
            assert.is_nil(_G.onChat("!object", guest)) -- nothing returned: the message stays, other handlers run
            local last = env.broadcast[#env.broadcast]
            assert.equal("Red", last.to)
            assert.equal("[MeepleMesh] There is no AI move to object to.", last.message)
            local before = #env.broadcast
            assert.is_nil(_G.onChat("good game", guest))
            assert.equal(before, #env.broadcast)
        end)

    it("shows the generic-game window in the merged UI for the host only", function()
        boot()
        _G.onLoad("")
        local root = mock_ui.find(global_ui.list, "mm_gen_root")
        assert.equal("Host", root.attributes.visibility)
        assert.equal("true", global_ui.attributes.mm_gen_root.active)
    end)
end)
