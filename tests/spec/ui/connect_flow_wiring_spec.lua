-- Static checks of mod/global.xml for the "Connect a model" flow and its wiring in
-- mod/global.lua (mocked: TTS globals from tests/stubs/tts.lua and tts_ui.lua).
-- How TTS renders the overlay is a manual in-game check
-- (docs/user-guide/connect-cloud-model.md, checklist "not yet run").
-- luacheck: read globals onLoad onSave mmUiClick

local tts = require("tts")
local tts_ui = require("tts_ui")

local function read(path)
    local fh = assert(io.open(path, "r"))
    local text = fh:read("*a")
    fh:close()
    return text
end

local function reset_modules()
    for name in pairs(package.loaded) do
        if name:find("^sdk%.") then package.loaded[name] = nil end
    end
end

describe("Connect a model flow in mod/global.xml", function()
    local xml, by_id
    local connect_flow = require("sdk.ui.connect_flow")

    setup(function()
        xml = read("mod/global.xml"):gsub("<!%-%-.-%-%->", "")
        by_id = {}
        for tag, body in xml:gmatch("<(%a+)(.-)/?>") do
            local attrs = {}
            for k, v in body:gmatch('([%w_]+)="([^"]*)"') do attrs[k] = v end
            if attrs.id then by_id[attrs.id] = { tag = tag, attrs = attrs } end
        end
    end)

    it("has every element the flow renders", function()
        for name, id in pairs(connect_flow.IDS) do
            assert.is_table(by_id[id], name .. " (" .. id .. ") missing")
        end
        local flow = connect_flow.new()
        local d = {}
        flow:render({ panel_open = true, config = { model = "" }, test = { text = "", level = "info" } }, d)
        for id in pairs(d) do assert.is_table(by_id[id], id .. " rendered but missing") end
    end)

    it("puts the overlay inside the host-only panel, hidden by default", function()
        local panel_body = xml:match('<Panel id="mm_panel".-\n</Panel>')
        assert.truthy(panel_body)
        assert.truthy(panel_body:find('id="mm_flow"', 1, true))
        assert.equal("false", by_id.mm_flow.attrs.active)
        assert.equal("false", by_id.mm_flow_cloud.attrs.active)
    end)

    it("shows the download address as read-only text and has no browser button (P09 not confirmed)", function()
        assert.equal("InputField", by_id.mm_flow_url.tag)
        assert.equal("true", by_id.mm_flow_url.attrs.readOnly)
        assert.equal("true", by_id.mm_flow_settings_url.attrs.readOnly)
        assert.is_nil(xml:lower():find("open download page", 1, true))
        for _, ids in ipairs({ "mm_flow_choose_local", "mm_flow_choose_cloud", "mm_flow_choose_custom",
            "mm_flow_retry", "mm_flow_test", "mm_flow_done", "mm_flow_close", "mm_connect_open" }) do
            assert.equal("Button", by_id[ids].tag, ids)
        end
    end)
end)

describe("mod/global.lua Connector flow wiring", function()
    local env, ui
    local host = tts_ui.player("White", "Host", true)

    before_each(function()
        env = tts.install()
        ui = tts_ui.install()
        reset_modules()
        for _, h in ipairs({ "onLoad", "onSave", "mmUiClick", "mmUiEndEdit", "mmUiKeyEndEdit" }) do _G[h] = nil end
        assert(load(read("mod/global.lua"), "@mod/global.lua"))()
    end)

    after_each(function()
        tts_ui.uninstall()
        tts.uninstall()
    end)

    it("opens the setup guide the first time the host opens the panel, not after Done", function()
        onLoad("")
        assert.equal(0, #env.requests)
        mmUiClick(host, "-1", "mm_toggle")
        assert.equal("true", ui.attributes.mm_flow.active)
        mmUiClick(host, "-1", "mm_flow_choose_cloud")
        assert.equal(1, #env.requests)
        assert.equal("http://127.0.0.1:47326/meeplemesh/status", env.requests[1].url)
        mmUiClick(host, "-1", "mm_flow_done")
        local state = onSave()
        local data = JSON.decode(state)
        assert.is_true(data.sections.connector.seen)
        assert.equal("connector", data.sections.host_config.mode)
        assert.is_nil(state:lower():find("api_key", 1, true))

        -- reload: Connector mode probes once quietly; the guide does not reopen
        reset_modules()
        tts_ui.uninstall()
        ui = tts_ui.install()
        assert(load(read("mod/global.lua"), "@mod/global.lua"))()
        local before = #env.requests
        onLoad(state)
        assert.equal(before + 1, #env.requests)
        mmUiClick(host, "-1", "mm_toggle")
        assert.equal("false", ui.attributes.mm_flow.active)
    end)

    it("a rewind disposes the old flow: its polling stops", function()
        onLoad("")
        mmUiClick(host, "-1", "mm_toggle")
        mmUiClick(host, "-1", "mm_flow_choose_cloud")
        onLoad(onSave()) -- rewind
        local n = #env.requests
        for i = 1, n do
            if not env.requests[i].is_done then env:respond(i, { is_error = true, error = "Cannot connect" }) end
        end
        env.wait:advance(30)
        -- The new flow's single load-time probe walks on to the next ports (one
        -- times out); the old flow would start again at 47326, which never happens.
        for i = n + 1, #env.requests do
            assert.is_nil(env.requests[i].url:find(":47326/", 1, true), env.requests[i].url)
        end
        assert.is_true(#env.requests > n)
    end)
end)
