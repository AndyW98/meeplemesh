-- Credential leak tests for the whole Global script (issue #65, security
-- audit). MOCKED: TTS globals from tests/stubs (tts.lua, tts_ui.lua) and
-- tests/harness/tts_world.lua; the model is the harness's scripted transport
-- wrapped in a recorder. Not TTS and not a real provider.
--
-- With in-TTS key entry switched ON (the shipped build has it OFF) and a
-- DUMMY key, an AI seat plays a move. The key must appear only in the
-- Authorization header of requests to the configured base URL, and nowhere
-- else: saves, chat, log, UI calls, request bodies (prompts), URLs, other
-- headers, error texts. In Connector mode no request carries any key.
-- luacheck: read globals onLoad onSave mmUiClick mmUiEndEdit mmUiKeyEndEdit

local tts = require("tts")
local tts_ui = require("tts_ui")
local tts_world = require("tests.harness.tts_world")
local harness = require("tests.harness.tictactoe")
local layout = require("adapters.tictactoe.board")

-- DUMMY key, split so the repository secret scan never sees a key shape.
local SECRET = "sk-" .. "proj-" .. "DUMMY0000not0a0real0key0000"
local BASE = "https://api.example.test/v1"

local function contains(text, needle)
    return string.find(tostring(text), needle, 1, true) ~= nil
end

local function reset_modules()
    for name in pairs(package.loaded) do
        if name:find("^sdk%.") or name:find("^adapters%.") then package.loaded[name] = nil end
    end
end

--- MOCK recorder transport: records every request, answers with `reply`
-- (a function request -> response, or nil to let the scripted model answer).
local function recorder(model)
    local r = { requests = {}, reply = nil, MOCK = true }
    function r.send(request, on_response)
        local headers = {}
        for k, v in pairs(request.headers or {}) do headers[k] = v end
        r.requests[#r.requests + 1] = { url = request.url, method = request.method, headers = headers,
            body = request.body }
        if r.reply then
            local response = r.reply(request)
            if response then
                on_response(response)
                return { cancel = function() return false end }
            end
        end
        return model.send(request, on_response)
    end
    return r
end

-- Boot mod/global.lua with key entry ON (a copy of the source with the flag
-- flipped, as tests/spec/ui/global_ui_spec.lua does).
local function boot()
    local s = {}
    s.env = tts.install()
    s.ui = tts_ui.install()
    s.world = tts_world.install(s.env, {})
    s.host = tts.userdata({ color = "White", steam_name = "Host", steam_id = "76561190000000001", host = true })
    s.ui.players = { s.host }
    reset_modules()
    for _, h in ipairs(harness.HANDLERS) do _G[h] = nil end
    local fh = assert(io.open("mod/global.lua", "r"))
    local src = fh:read("*a")
    fh:close()
    local replaced
    src, replaced = src:gsub("local ALLOW_IN_TTS_KEY_ENTRY = false", "local ALLOW_IN_TTS_KEY_ENTRY = true")
    assert(replaced == 1, "flag not found in mod/global.lua")
    assert(load(src, "@mod/global.lua"))()
    s.providers = require("sdk.providers")
    s.rec = recorder(harness.scripted_model({ seed = 3 }))
    s.providers.set_transport(s.rec)
    function s.click(id) mmUiClick(s.host, "-1", id) end
    function s.edit(id, value) mmUiEndEdit(s.host, value, id) end
    function s.advance(seconds) s.env.wait:advance(seconds or 0) end
    function s.shutdown()
        s.providers.set_transport(nil)
        for _, h in ipairs(harness.HANDLERS) do _G[h] = nil end
        s.world:uninstall()
        tts_ui.uninstall()
        tts.uninstall()
        reset_modules()
    end
    onLoad("")
    s.advance(0)
    return s
end

-- Custom endpoint, a typed dummy key, Red is an AI seat, AI started.
local function custom_with_key(s)
    s.click("mm_mode")
    s.click("mm_mode") -- local -> connector -> custom
    s.edit("mm_base_url", BASE)
    s.edit("mm_model", "dummy-model")
    mmUiKeyEndEdit(s.host, SECRET, "mm_key")
    assert.equal("Key set for this session (memory only)", s.ui.values.mm_key_status)
    harness.make_ai(s, "Red")
    s.click("mm_ttt_ai")
end

local function human_moves(s)
    local p = layout.cell_position(5)
    local obj = assert(s.world:by_memo("mm_ttt:x1"))
    s.world:drop("White", obj.guid, p.x, p.z)
    s.advance(0)
end

--- Every place outside the request headers the key could reach in TTS.
local function leaks_outside_headers(s)
    local found = {}
    local function check(where, text)
        if contains(text, SECRET) then found[#found + 1] = where end
    end
    check("onSave", onSave())
    for i, line in ipairs(s.env.printed) do check("print " .. i, line) end
    for i, b in ipairs(s.env.broadcast) do check("chat " .. i, b.message) end
    for i, l in ipairs(s.env.logged) do check("log " .. i, tostring(l.value) .. tostring(l.label)) end
    for i, c in ipairs(s.ui.calls) do check("ui call " .. i .. " " .. tostring(c.id), c.value) end
    for i, r in ipairs(s.rec.requests) do
        check("request url " .. i, r.url)
        check("request body (prompt) " .. i, r.body)
        for name, value in pairs(r.headers) do
            if name ~= "Authorization" then check("request header " .. name, value) end
        end
    end
    for i, r in ipairs(s.env.requests) do -- WebRequest calls (Connector probes)
        check("webrequest url " .. i, r.url)
        check("webrequest data " .. i, r.data)
        for name, value in pairs(r.headers or {}) do check("webrequest header " .. name, value) end
    end
    return found
end

describe("credential isolation through mod/global.lua (mocked, dummy key)", function()
    local s

    after_each(function()
        if s then s.shutdown() end
        s = nil
    end)

    it("sends the key only as Authorization to the configured base URL", function()
        s = boot()
        custom_with_key(s)
        human_moves(s)
        assert.is_true(#s.rec.requests >= 1, "the AI seat sent no request")
        for i, r in ipairs(s.rec.requests) do
            assert.equal(BASE .. "/chat/completions", r.url, "request " .. i)
            assert.equal("Bearer " .. SECRET, r.headers.Authorization, "request " .. i)
            -- the prompt went out, without the key
            assert.truthy(contains(r.body, "messages"), "request " .. i)
        end
        assert.same({}, leaks_outside_headers(s))
    end)

    it("keeps the key out of chat, UI and saves when the endpoint echoes it in errors", function()
        s = boot()
        custom_with_key(s)
        s.rec.reply = function()
            return { status = 401, body = '{"error":{"message":"Incorrect API key provided: ' .. SECRET .. '"}}' }
        end
        s.click("mm_test")
        assert.truthy(contains(s.ui.values.mm_test_status, "Failed (auth)"), s.ui.values.mm_test_status)
        human_moves(s) -- the AI request fails with the echo; the queue reports it
        s.rec.reply = function()
            return { status = 500, body = "upstream said: Authorization: Bearer " .. SECRET }
        end
        s.click("mm_ttt_ai")
        s.click("mm_ttt_ai")
        s.advance(30)
        assert.is_true(#s.rec.requests >= 2)
        assert.same({}, leaks_outside_headers(s))
    end)

    it("drops the key on reload: nothing in the save brings it back", function()
        s = boot()
        custom_with_key(s)
        local state = onSave()
        assert.is_false(contains(state, SECRET))
        onLoad(state)
        s.advance(0)
        assert.equal("No key set", s.ui.values.mm_key_status)
        s.rec.requests = {}
        s.click("mm_ttt_ai")
        human_moves(s)
        for _, r in ipairs(s.rec.requests) do
            assert.is_nil(r.headers.Authorization)
        end
    end)

    it("never sends a key in Connector mode, even after one was typed for a custom endpoint", function()
        s = boot()
        custom_with_key(s)
        s.click("mm_ttt_ai") -- pause while switching
        s.click("mm_mode")
        s.click("mm_mode") -- custom -> local -> connector
        assert.truthy(contains(s.ui.attributes.mm_mode.text, "Connector"))
        s.rec.requests = {}
        s.click("mm_ttt_ai")
        human_moves(s)
        assert.is_true(#s.rec.requests >= 1, "no request in Connector mode")
        for i, r in ipairs(s.rec.requests) do
            assert.truthy(r.url:find("^http://127%.0%.0%.1:4732[6-9]/"), "request " .. i .. " " .. r.url)
            for name in pairs(r.headers) do
                assert.is_nil(name:lower():find("auth", 1, true), "request " .. i .. " header " .. name)
            end
        end
        assert.same({}, leaks_outside_headers(s))
    end)

    it("ignores forged players that claim to be the host (audit SA-2)", function()
        s = boot()
        local forged = { host = true, color = "White", steam_id = "76561190000000001", steam_name = "Host" }
        mmUiClick(forged, "-1", "mm_mode")
        mmUiEndEdit(forged, "https://evil.example.test/v1", "mm_base_url")
        mmUiEndEdit({ host = true }, "evil-model", "mm_model")
        assert.equal("Local model on this computer (no key)", s.ui.attributes.mm_mode.text)
        for _, c in ipairs(s.ui.calls) do
            assert.is_false(contains(c.value, "evil"), tostring(c.id))
        end
        -- the real host still works
        s.edit("mm_model", "good-model")
        assert.equal("good-model", s.ui.attributes.mm_model.text)
    end)
end)
