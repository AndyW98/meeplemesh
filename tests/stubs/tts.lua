-- MOCK: Tabletop Simulator API stubs for unit tests. NOT the real TTS API.
--
-- Everything here imitates documented TTS behaviour (IDs refer to
-- docs/developer/tts-api-audit.md) closely enough for unit tests. Tests that
-- pass against these stubs are labelled "mocked", never "verified": real
-- behaviour must still be checked in TTS.
--
-- Usage in a spec:
--   local tts = require("tts")      -- tests/stubs is on the busted lpath
--   local env = tts.install()       -- replaces TTS globals in _G
--   ... env.printed, env.wait:advance(1.5), env.requests ...
--   tts.uninstall()                 -- restores previous globals
--
-- Extend this file when a module needs another TTS global; keep each stub
-- minimal and cite the audit finding it imitates.

local M = { MOCK = true }

local GLOBAL_NAMES = {
    "print", "log", "printToAll", "printToColor", "broadcastToAll",
    "broadcastToColor", "Wait", "WebRequest", "JSON", "Time",
}

local saved = nil

--- Wrap table `t` in a real Lua userdata whose fields read and write `t`.
-- In TTS, API globals (WebRequest, Wait, Time, UI, Player) and player
-- instances are userdata, not tables (seen in TTS beta v20.0.2 by printing
-- type(); docs/developer/tts-api-audit.md LUA-12). Pure Lua 5.2 cannot make
-- userdata, so this borrows a temporary file handle and gives it its own
-- metatable (debug.setmetatable sets it for this one object). Test-only.
-- The file is closed at once (#108): the userdata object stays valid, but it
-- holds no OS file descriptor, so long in-process batches cannot run out.
-- (Replacing the metatable also drops the file's __gc, so an open handle
-- would otherwise stay open until the process exits.)
function M.userdata(t)
    local handle = assert(io.tmpfile())
    handle:close()
    debug.setmetatable(handle, {
        __index = t,
        __newindex = t,
        __metatable = "userdata stub",
    })
    return handle
end

-- Fake clock for Wait (TTS: Wait.time / Wait.frames / Wait.condition / Wait.stop).
-- Time only moves when a test calls advance(); nothing runs in real time.
local function new_wait()
    local wait = { now = 0, frame = 0, pending = {}, next_id = 0 }

    local function add(entry)
        wait.next_id = wait.next_id + 1
        entry.id = wait.next_id
        wait.pending[entry.id] = entry
        return entry.id
    end

    function wait.time(fn, seconds, repetitions)
        return add({ kind = "time", fn = fn, interval = seconds or 0,
            due = wait.now + (seconds or 0), reps = repetitions or 1 })
    end

    function wait.frames(fn, count)
        return add({ kind = "frames", fn = fn, due_frame = wait.frame + (count or 1), reps = 1 })
    end

    function wait.condition(fn, condition, timeout, timeout_fn)
        return add({ kind = "condition", fn = fn, condition = condition,
            deadline = timeout and (wait.now + timeout) or nil, timeout_fn = timeout_fn })
    end

    function wait.stop(id)
        wait.pending[id] = nil
    end

    function wait.stopAll()
        wait.pending = {}
    end

    -- Test helper (not a TTS function): advance the fake clock by `seconds`
    -- and one frame, then run every due callback in id order.
    function wait:advance(seconds)
        self.now = self.now + (seconds or 0)
        self.frame = self.frame + 1
        local ids = {}
        for id in pairs(self.pending) do ids[#ids + 1] = id end
        table.sort(ids)
        for _, id in ipairs(ids) do
            local e = self.pending[id]
            if e then
                if e.kind == "time" and self.now >= e.due then
                    e.fn()
                    e.reps = e.reps - 1
                    if e.reps == 0 then self.pending[id] = nil else e.due = e.due + e.interval end
                elseif e.kind == "frames" and self.frame >= e.due_frame then
                    self.pending[id] = nil
                    e.fn()
                elseif e.kind == "condition" then
                    if e.condition() then
                        self.pending[id] = nil
                        e.fn()
                    elseif e.deadline and self.now >= e.deadline then
                        self.pending[id] = nil
                        if e.timeout_fn then e.timeout_fn() end
                    end
                end
            end
        end
    end

    return wait
end

-- Recording WebRequest (TTS: WebRequest.custom, audit WR-1..WR-7). Requests
-- never leave the process; a test completes them with env:respond().
local function new_webrequest(env)
    local web = {}

    function web.custom(url, method, download, data, headers, callback)
        local request = {
            url = url, method = method, download = download, data = data,
            headers = headers or {}, callback = callback,
            is_done = false, is_error = false, error = nil,
            response_code = 0, text = nil, disposed = false,
        }
        function request.dispose() request.disposed = true end
        -- WR-6: response headers; tests set response_headers via env:respond().
        -- Case-insensitive here; real TTS header-name case handling is unstated.
        function request.getResponseHeader(name)
            for k, v in pairs(request.response_headers or {}) do
                if string.lower(k) == string.lower(name) then return v end
            end
            return nil
        end
        -- TTS hands scripts a userdata request instance (see M.userdata).
        request.instance = M.userdata(request)
        env.requests[#env.requests + 1] = request
        return request.instance
    end

    function web.get(url, callback) return web.custom(url, "GET", true, nil, {}, callback) end
    function web.post(url, form, callback) return web.custom(url, "POST", true, form, {}, callback) end

    return web
end

-- MOCK: JSON (TTS: JSON.encode / JSON.decode, audit LUA-11). A small pure-Lua
-- codec. Known or possible differences from TTS (unverified until probe P01):
--   * encode sorts object keys (deterministic output); TTS order is unstated.
--   * encode({}) gives "{}"; what TTS gives is unstated (P01 checks it).
--   * a table is an array when its keys are exactly 1..n (n > 0).
--   * decode maps JSON null to nil (so the key vanishes from objects).
--   * decode raises a Lua error on malformed input. TTS behaviour is unstated,
--     so callers must also cope with a nil result (sdk/providers/codec.lua does).
--   * encode raises on functions, userdata, NaN and infinity.
local function new_json()
    local json = {}

    local escapes = {
        ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f",
        ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t",
    }

    local function encode_string(s)
        return '"' .. s:gsub('[%c"\\]', function(c)
            return escapes[c] or string.format("\\u%04x", c:byte())
        end) .. '"'
    end

    local function is_array(t)
        local n = 0
        for k in pairs(t) do
            if type(k) ~= "number" or k < 1 or k % 1 ~= 0 then return false end
            n = n + 1
        end
        if n == 0 then return false end
        for i = 1, n do
            if t[i] == nil then return false end
        end
        return true
    end

    local encode_value
    function encode_value(v, depth)
        if depth > 64 then error("JSON.encode: nesting too deep") end
        local t = type(v)
        if t == "nil" then return "null" end
        if t == "boolean" then return tostring(v) end
        if t == "number" then
            if v ~= v or v == math.huge or v == -math.huge then error("JSON.encode: invalid number") end
            if v % 1 == 0 and v > -1e15 and v < 1e15 then return string.format("%d", v) end
            return string.format("%.14g", v)
        end
        if t == "string" then return encode_string(v) end
        if t ~= "table" then error("JSON.encode: cannot encode " .. t) end
        local parts = {}
        if is_array(v) then
            for i = 1, #v do parts[i] = encode_value(v[i], depth + 1) end
            return "[" .. table.concat(parts, ",") .. "]"
        end
        local keys = {}
        for k in pairs(v) do
            if type(k) ~= "string" and type(k) ~= "number" then error("JSON.encode: bad key type") end
            keys[#keys + 1] = k
        end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        for _, k in ipairs(keys) do
            parts[#parts + 1] = encode_string(tostring(k)) .. ":" .. encode_value(v[k], depth + 1)
        end
        return "{" .. table.concat(parts, ",") .. "}"
    end

    function json.encode(value) return encode_value(value, 0) end
    -- TTS also has encode_pretty; the stub does not indent.
    json.encode_pretty = json.encode

    local function utf8_char(cp)
        if cp < 0x80 then return string.char(cp) end
        if cp < 0x800 then return string.char(0xC0 + math.floor(cp / 0x40), 0x80 + cp % 0x40) end
        if cp < 0x10000 then
            return string.char(0xE0 + math.floor(cp / 0x1000), 0x80 + math.floor(cp / 0x40) % 0x40,
                0x80 + cp % 0x40)
        end
        return string.char(0xF0 + math.floor(cp / 0x40000), 0x80 + math.floor(cp / 0x1000) % 0x40,
            0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
    end

    local simple_escapes = {
        b = "\b", f = "\f", n = "\n", r = "\r", t = "\t", ['"'] = '"', ["\\"] = "\\", ["/"] = "/",
    }

    function json.decode(text)
        if type(text) ~= "string" then error("JSON.decode: expected a string", 0) end
        local pos = 1
        local function fail(msg) error(string.format("JSON.decode: %s at position %d", msg, pos), 0) end
        local function skip() pos = text:find("[^ \t\r\n]", pos) or (#text + 1) end
        local function peek() return text:sub(pos, pos) end

        local function parse_string()
            pos = pos + 1
            local out = {}
            while true do
                local c = peek()
                if c == "" then fail("unterminated string") end
                if c == '"' then
                    pos = pos + 1
                    return table.concat(out)
                end
                if c == "\\" then
                    local e = text:sub(pos + 1, pos + 1)
                    if simple_escapes[e] then
                        out[#out + 1] = simple_escapes[e]
                        pos = pos + 2
                    elseif e == "u" then
                        local hex = text:sub(pos + 2, pos + 5)
                        if not hex:match("^%x%x%x%x$") then fail("bad unicode escape") end
                        local cp = tonumber(hex, 16)
                        pos = pos + 6
                        if cp >= 0xD800 and cp <= 0xDBFF and text:sub(pos, pos + 1) == "\\u" then
                            local lo = tonumber(text:sub(pos + 2, pos + 5), 16)
                            if lo and lo >= 0xDC00 and lo <= 0xDFFF then
                                cp = 0x10000 + (cp - 0xD800) * 0x400 + (lo - 0xDC00)
                                pos = pos + 6
                            end
                        end
                        out[#out + 1] = utf8_char(cp)
                    else
                        fail("bad escape")
                    end
                elseif c:byte() < 32 then
                    fail("control character in string")
                else
                    out[#out + 1] = c
                    pos = pos + 1
                end
            end
        end

        local parse
        local function parse_container(close, is_object)
            pos = pos + 1
            local result, n = {}, 0
            skip()
            if peek() == close then
                pos = pos + 1
                return result
            end
            while true do
                skip()
                if is_object then
                    if peek() ~= '"' then fail("expected object key") end
                    local key = parse_string()
                    skip()
                    if peek() ~= ":" then fail("expected ':'") end
                    pos = pos + 1
                    result[key] = parse()
                else
                    n = n + 1
                    result[n] = parse()
                end
                skip()
                local d = peek()
                if d == close then
                    pos = pos + 1
                    return result
                end
                if d ~= "," then fail("expected ',' or '" .. close .. "'") end
                pos = pos + 1
            end
        end

        function parse()
            skip()
            local c = peek()
            if c == "{" then return parse_container("}", true) end
            if c == "[" then return parse_container("]", false) end
            if c == '"' then return parse_string() end
            if text:sub(pos, pos + 3) == "true" then
                pos = pos + 4
                return true
            end
            if text:sub(pos, pos + 4) == "false" then
                pos = pos + 5
                return false
            end
            if text:sub(pos, pos + 3) == "null" then
                pos = pos + 4
                return nil
            end
            local num = text:match("^-?%d+%.?%d*[eE]?[-+]?%d*", pos)
            local value = num and tonumber(num)
            if not value then fail("unexpected character") end
            pos = pos + #num
            return value
        end

        local value = parse()
        skip()
        if pos <= #text then fail("trailing characters") end
        return value
    end

    return json
end

--- Install the stubs into _G. Returns an env table with captured output:
-- env.printed (print), env.logged (log), env.broadcast (printToAll/...ToColor,
-- broadcastTo*), env.wait (fake clock), env.requests (WebRequest calls).
function M.install()
    if not saved then
        saved = {}
        for _, name in ipairs(GLOBAL_NAMES) do saved[name] = { value = rawget(_G, name) } end
    end

    local env = { printed = {}, logged = {}, broadcast = {}, requests = {} }
    env.wait = new_wait()

    -- print(): host chat only (UI-8). Captured, not written to stdout.
    _G.print = function(...)
        local parts = {}
        for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
        env.printed[#env.printed + 1] = table.concat(parts, "\t")
    end
    -- log(): possibly visible to all players (UI-9).
    _G.log = function(value, label, tags)
        env.logged[#env.logged + 1] = { value = value, label = label, tags = tags }
    end
    _G.printToAll = function(message, color)
        env.broadcast[#env.broadcast + 1] = { to = "all", message = message, color = color }
    end
    _G.printToColor = function(message, player_color, color)
        env.broadcast[#env.broadcast + 1] = { to = player_color, message = message, color = color }
    end
    _G.broadcastToAll = _G.printToAll
    _G.broadcastToColor = _G.printToColor
    -- Wait, WebRequest and Time are userdata in TTS (M.userdata); JSON is a table.
    _G.Wait = M.userdata(env.wait)
    _G.WebRequest = M.userdata(new_webrequest(env))
    _G.JSON = new_json()
    -- Time.time: seconds since load (audit P05), here the fake clock.
    _G.Time = M.userdata(setmetatable({}, {
        __index = function(_, key) if key == "time" then return env.wait.now end end,
    }))

    --- Complete request number `index` (1-based) with a response table
    -- ({response_code=..., text=..., is_error=..., error=...}) and call its callback.
    function env:respond(index, response)
        local request = assert(self.requests[index], "no request #" .. tostring(index))
        for k, v in pairs(response or {}) do request[k] = v end
        request.is_done = true
        if request.callback then request.callback(request.instance) end
        return request
    end

    return env
end

--- Restore the globals that were present before install().
function M.uninstall()
    if not saved then return end
    for name, entry in pairs(saved) do rawset(_G, name, entry.value) end
    saved = nil
end

return M
