-- MOCK: the TTS stubs themselves (tests/stubs/tts.lua). #108: userdata stubs
-- must not hold OS file handles, so long in-process batches cannot exhaust them.

local tts = require("tts")

local function open_file_limit()
    local pipe = io.popen("ulimit -n 2>/dev/null")
    local text = pipe and pipe:read("*a") or ""
    if pipe then pipe:close() end
    return tonumber(text:match("%d+"))
end

describe("tts stub userdata (#108)", function()
    it("is a real userdata whose fields read and write the table", function()
        local t = { a = 1 }
        local u = tts.userdata(t)
        assert.equal("userdata", type(u))
        assert.equal(1, u.a)
        u.b = 2
        assert.equal(2, t.b)
    end)

    it("creates more stubs than the open-file limit without running out of handles", function()
        local limit = open_file_limit() or 1024
        local count = math.min(limit + 64, 20000)
        local keep = {}
        for i = 1, count do keep[i] = tts.userdata({ i = i }) end
        assert.equal(count, keep[count].i)
        -- a real file still opens afterwards
        local fh = assert(io.tmpfile())
        fh:close()
    end)
end)
