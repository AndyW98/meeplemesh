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
    "broadcastToColor", "Wait", "WebRequest",
}

local saved = nil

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
        env.requests[#env.requests + 1] = request
        return request
    end

    function web.get(url, callback) return web.custom(url, "GET", true, nil, {}, callback) end
    function web.post(url, form, callback) return web.custom(url, "POST", true, form, {}, callback) end

    return web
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
    _G.Wait = env.wait
    _G.WebRequest = new_webrequest(env)

    --- Complete request number `index` (1-based) with a response table
    -- ({response_code=..., text=..., is_error=..., error=...}) and call its callback.
    function env:respond(index, response)
        local request = assert(self.requests[index], "no request #" .. tostring(index))
        for k, v in pairs(response or {}) do request[k] = v end
        request.is_done = true
        if request.callback then request.callback(request) end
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
