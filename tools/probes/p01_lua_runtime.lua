--[[
MeepleMesh probe P01: Lua runtime and standard libraries (issue #1, claims LUA-1..LUA-8)

Paste as the Global script of a SEPARATE LOCAL TEST SAVE (never a subscribed
Workshop mod). Save & Play, then copy every line starting "[MM-PROBE P01]"
from the chat (or the ~ log tab) into the results table in tools/probes/README.md.

Makes no network calls, reads no files and evaluates no strings as code.
]]

local ID = "[MM-PROBE P01] "

local function report(name, value)
    local line = ID .. name .. " = " .. tostring(value)
    print(line)
    log(line)
end

local function present(name, value)
    report(name, value ~= nil and type(value) or "absent")
end

function onLoad()
    report("_VERSION", _VERSION)
    report("_MOONSHARP.version", type(_MOONSHARP) == "table" and _MOONSHARP.version or "absent")
    report("_MOONSHARP.luacompat", type(_MOONSHARP) == "table" and _MOONSHARP.luacompat or "absent")

    -- Module loading (decides bundling for #2).
    present("require", require)
    present("package", package)
    present("load", load)
    present("loadstring", loadstring)
    present("loadfile", loadfile)
    present("dofile", dofile)

    -- Libraries documented as excluded or included.
    present("io", io)
    present("os", os)
    present("os.time", os and os.time)
    present("os.clock", os and os.clock)
    present("os.date", os and os.date)
    present("os.getenv", os and os.getenv)
    present("os.execute", os and os.execute)
    present("os.remove", os and os.remove)
    present("debug", debug)
    present("coroutine", coroutine)
    present("bit32", bit32)
    present("utf8", utf8)
    present("dynamic", dynamic)
    present("json (MoonSharp module)", json)
    present("JSON (TTS class)", JSON)

    -- string.format behaviour.
    local ok, res = pcall(string.format, "%d|%5.2f|%s|%x|%q|%%", 42, 3.14159, "s", 255, "a\"b")
    report("string.format", ok and res or ("error: " .. tostring(res)))

    -- Coroutines.
    local co = coroutine.create(function(a)
        local b = coroutine.yield(a + 1)
        return b * 2
    end)
    local _, first = coroutine.resume(co, 1)
    local _, second = coroutine.resume(co, 10)
    report("coroutine resume/yield (expect 2,20)", tostring(first) .. "," .. tostring(second))

    -- String semantics: byte length vs character length (MoonSharp uses .NET strings).
    local s = "caf\195\169" -- "cafe" with e-acute as UTF-8 bytes
    report("#utf8_string (5 = bytes, 4 = chars)", #s)
    report("string.byte(s, 4)", string.byte(s, 4))

    -- Number model.
    report("math.maxinteger (absent in 5.2)", math["maxinteger"]) -- luacheck: ignore 143
    report("2^53 + 1 == 2^53", (2 ^ 53 + 1) == 2 ^ 53)
    report("math.floor(-0.5)", math.floor(-0.5))

    -- Weak tables (MoonSharp documents these as unsupported).
    local weak = setmetatable({}, { __mode = "k" })
    weak[{}] = true
    collectgarbage()
    local count = 0
    for _ in pairs(weak) do count = count + 1 end
    report("weak table entries after collectgarbage (0 = weak supported)", count)

    -- goto (Lua 5.2 feature).
    local reached
    do
        goto skip
    end
    ::skip::
    reached = true
    report("goto", reached)

    -- TTS JSON round trip, including UTF-8 and nested tables.
    local okj, decoded = pcall(function()
        return JSON.decode(JSON.encode({ a = { 1, 2, 3 }, s = s, n = 1.5, b = true }))
    end)
    if okj and type(decoded) == "table" then
        report("JSON round trip", decoded.s == s and #decoded.a == 3 and decoded.n == 1.5 and decoded.b == true)
    else
        report("JSON round trip", "error: " .. tostring(decoded))
    end
    local okn, empty = pcall(JSON.encode, {})
    report("JSON.encode({}) (object or array?)", okn and empty or "error")

    -- Large strings.
    local big = string.rep("x", 8 * 1024 * 1024)
    report("string.rep 8 MiB length", #big)

    -- Script size of this Global script as TTS stores it.
    report("Global.getLuaScript() length", #Global.getLuaScript())
    report("done", true)
end
