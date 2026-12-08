-- Unit tests (mocked: TTS globals come from tests/stubs/tts.lua) for the
-- Global entry script mod/global.lua.

local tts = require("tts")

describe("mod/global.lua", function()
    local env

    before_each(function()
        env = tts.install()
        package.loaded["sdk.version"] = nil
        _G.onLoad = nil
    end)

    after_each(function()
        _G.onLoad = nil
        tts.uninstall()
    end)

    it("defines onLoad, which prints the installed version to host chat", function()
        dofile("mod/global.lua")
        assert.is_function(_G.onLoad)
        _G.onLoad("")
        -- #91: a save without settings says so, and why Save & Play loses unsaved changes
        assert.same({ "[MeepleMesh] MeepleMesh 0.0.0-dev (dev) loaded",
            require("sdk.host.runtime").NOTICE_DEFAULTS }, env.printed)
        assert.same({}, env.logged)
        assert.same({}, env.broadcast)
    end)
end)

describe("tests/stubs/tts.lua (mock self-test)", function()
    local env

    before_each(function() env = tts.install() end)
    after_each(function() tts.uninstall() end)

    it("is labelled as a mock", function()
        assert.is_true(tts.MOCK)
    end)

    it("captures chat and log output", function()
        print("a", 1)
        log({ x = 1 }, "label")
        printToAll("hi", { 1, 1, 1 })
        broadcastToColor("psst", "Red")
        assert.same({ "a\t1" }, env.printed)
        assert.equal("label", env.logged[1].label)
        assert.equal("all", env.broadcast[1].to)
        assert.equal("Red", env.broadcast[2].to)
    end)

    it("runs Wait callbacks only when the fake clock advances", function()
        local calls = {}
        Wait.time(function() calls[#calls + 1] = "t" end, 1, 2)
        Wait.frames(function() calls[#calls + 1] = "f" end, 1)
        local flag = false
        Wait.condition(function() calls[#calls + 1] = "c" end, function() return flag end)
        Wait.condition(function() end, function() return false end, 0.5,
            function() calls[#calls + 1] = "timeout" end)
        local stopped = Wait.time(function() calls[#calls + 1] = "never" end, 0.1)
        Wait.stop(stopped)
        env.wait:advance(0.5)
        assert.same({ "f", "timeout" }, calls)
        flag = true
        env.wait:advance(0.5)
        assert.same({ "f", "timeout", "t", "c" }, calls)
        env.wait:advance(1)
        assert.same({ "f", "timeout", "t", "c", "t" }, calls)
        Wait.time(function() calls[#calls + 1] = "x" end, 1)
        Wait.stopAll()
        env.wait:advance(5)
        assert.equal(5, #calls)
    end)

    it("records WebRequests and completes them only on respond()", function()
        local got
        local req = WebRequest.custom("http://127.0.0.1:1/x", "POST", true, "{}",
            { ["Content-Type"] = "application/json" }, function(r) got = r end)
        WebRequest.get("http://127.0.0.1:1/y")
        WebRequest.post("http://127.0.0.1:1/z", { a = "b" })
        assert.equal(3, #env.requests)
        assert.is_nil(got)
        env:respond(1, { response_code = 200, text = "ok" })
        assert.equal(req, got)
        assert.is_true(got.is_done)
        assert.equal(200, got.response_code)
        env.requests[2].dispose()
        assert.is_true(env.requests[2].disposed)
        env:respond(2, nil)
        assert.is_true(env.requests[2].is_done)
        assert.has_error(function() env:respond(9, {}) end)
    end)

    it("restores previous globals on uninstall", function()
        tts.uninstall()
        assert.is_nil(rawget(_G, "Wait"))
        tts.uninstall() -- second call is a no-op
        env = tts.install()
    end)
end)
