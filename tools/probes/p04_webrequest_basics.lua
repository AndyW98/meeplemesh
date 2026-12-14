--[[
MeepleMesh probe P04: WebRequest methods, headers, JSON bodies, status codes,
host reachability (issue #1, claims WR-1..WR-8, WR-16..WR-21; audit SA-7 / #73)

Prerequisite: on the HOST machine run
    python3 tools/probes/probe_server.py
which listens on http://127.0.0.1:8765 and never echoes header values.

Paste as the Global script of a SEPARATE LOCAL TEST SAVE and Save & Play.
Copy every "[MM-PROBE P04]" line and the probe server's console lines into the
results table.

Optional targets (leave nil to skip):
  LAN_BASE_URL   e.g. "http://192.168.1.20:8765" with the server started as
                 python3 tools/probes/probe_server.py --allow-lan --host 192.168.1.20
  HTTPS_URL      a public HTTPS URL YOU choose that returns a small response and
                 does not echo request data (for example the GitHub releases
                 endpoint #33 will use). Never put a real key in this file.

The Authorization header below is a fixed dummy string, not a credential.
]]

local ID = "[MM-PROBE P04] "
local BASE_URL = "http://127.0.0.1:8765"
local LOCALHOST_URL = "http://localhost:8765"
local LAN_BASE_URL = nil
local HTTPS_URL = nil
local DUMMY_AUTH = "Bearer mm-probe-dummy-not-a-key"

local function report(msg)
    print(ID .. msg)
    log(ID .. msg)
end

local function summarize(label, req)
    if req.is_error then
        report(label .. ": is_error=true error=" .. tostring(req.error) .. " response_code=" .. tostring(req.response_code))
        return
    end
    local ct = req.getResponseHeader("Content-Type") or "nil"
    local text = req.text or ""
    report(label .. ": code=" .. tostring(req.response_code) .. " content-type=" .. ct
        .. " text_len=" .. #text .. " text=" .. string.sub(text, 1, 300))
end

local function custom(label, url, method, body, headers)
    local ok, err = pcall(function()
        WebRequest.custom(url, method, true, body, headers, function(req) summarize(label, req) end)
    end)
    if not ok then report(label .. ": threw " .. tostring(err)) end
end

function onLoad()
    -- WR-1: documented convenience methods.
    WebRequest.get(BASE_URL .. "/inspect", function(r) summarize("get", r) end)
    WebRequest.post(BASE_URL .. "/inspect", { field = "value" }, function(r) summarize("post form", r) end)
    WebRequest.put(BASE_URL .. "/inspect", "put body", function(r) summarize("put", r) end)
    WebRequest.delete(BASE_URL .. "/inspect", function(r) summarize("delete", r) end)
    WebRequest.head(BASE_URL .. "/chat", function(r) summarize("head", r) end)

    -- WR-2/WR-3: custom method, custom headers including Authorization, JSON body.
    local json = JSON.encode({ model = "probe-model", messages = { { role = "user", content = "ping" } } })
    custom("custom POST json+auth", BASE_URL .. "/inspect", "POST", json, {
        Authorization = DUMMY_AUTH,
        ["Content-Type"] = "application/json",
        Accept = "application/json",
        ["X-MM-Probe"] = "1",
    })
    -- WR-21: the GitHub API used by #33 expects a User-Agent; can WebRequest set it?
    custom("custom GET user-agent override (expect MeepleMesh-probe)", BASE_URL .. "/inspect", "GET", "",
        { ["User-Agent"] = "MeepleMesh-probe" })
    custom("custom PATCH", BASE_URL .. "/inspect", "PATCH", "{}", { ["Content-Type"] = "application/json" })
    custom("custom OPTIONS", BASE_URL .. "/inspect", "OPTIONS", "", {})

    -- WR-4: non-ASCII request body (compare body_length with the expected UTF-8 byte count 22).
    custom("custom POST utf8 body (expect body_length 22)", BASE_URL .. "/inspect", "POST",
        "caf\195\169 \195\188ber \230\151\165\230\156\172 \226\156\147", { ["Content-Type"] = "text/plain; charset=utf-8" })
    WebRequest.get(BASE_URL .. "/utf8", function(r) summarize("utf8 response (expect chars 14)", r) end)

    -- WR-5: HTTP error statuses are not request errors; is the error body readable?
    for _, code in ipairs({ 400, 401, 403, 404, 429, 500, 503 }) do
        WebRequest.get(BASE_URL .. "/status/" .. code, function(r) summarize("status " .. code, r) end)
    end

    -- WR-6: response headers API.
    WebRequest.get(BASE_URL .. "/chat", function(r)
        if r.is_error then
            report("headers: error " .. tostring(r.error))
            return
        end
        local names = {}
        for k, _ in pairs(r.getResponseHeaders() or {}) do names[#names + 1] = k end
        table.sort(names)
        report("response header names: " .. table.concat(names, ","))
        report("getResponseHeader('X-Probe') = " .. tostring(r.getResponseHeader("X-Probe")))
        report("getResponseHeader('x-probe') (case) = " .. tostring(r.getResponseHeader("x-probe")))
        local ok, data = pcall(JSON.decode, r.text)
        report("chat JSON decode ok=" .. tostring(ok) .. " model=" .. tostring(ok and data and data.model))
    end)

    -- WR-7: localhost name, unreachable port, invalid host (error reporting).
    WebRequest.get(LOCALHOST_URL .. "/inspect", function(r) summarize("localhost name", r) end)
    WebRequest.get("http://127.0.0.1:1/inspect", function(r) summarize("closed port", r) end)
    WebRequest.get("http://mm-probe-invalid.invalid/", function(r) summarize("invalid host", r) end)

    -- WR-8: download=false (is text readable?).
    WebRequest.custom(BASE_URL .. "/chat", "GET", false, "", {}, function(r) summarize("download=false", r) end)

    -- WR-20 / SA-7 (#73): redirects with the dummy Authorization header. "other" moves
    -- from 127.0.0.1 to localhost, which is a different host for the client. The
    -- /inspect answer after the redirect says whether Authorization was re-sent
    -- (authorization_present) and with which method; r.url shows whether `url` changes.
    for _, code in ipairs({ 301, 302, 303, 307, 308 }) do
        for _, to in ipairs({ "same", "other" }) do
            local label = "redirect " .. code .. " " .. to
            local ok, err = pcall(function()
                WebRequest.custom(BASE_URL .. "/redirect/" .. code .. "/" .. to, "POST", true, "{\"probe\":1}",
                    { Authorization = DUMMY_AUTH, ["Content-Type"] = "application/json" }, function(r)
                        summarize(label, r)
                        report(label .. ": url after = " .. tostring(r.url))
                    end)
            end)
            if not ok then report(label .. ": threw " .. tostring(err)) end
        end
    end

    -- WR-LAN and WR-HTTPS (optional).
    if LAN_BASE_URL then
        WebRequest.get(LAN_BASE_URL .. "/inspect", function(r) summarize("LAN", r) end)
    else
        report("LAN: skipped (LAN_BASE_URL not set)")
    end
    if HTTPS_URL then
        WebRequest.get(HTTPS_URL, function(r)
            report("HTTPS: is_error=" .. tostring(r.is_error) .. " code=" .. tostring(r.response_code)
                .. " error=" .. tostring(r.error) .. " text_len=" .. #(r.text or ""))
        end)
    else
        report("HTTPS: skipped (HTTPS_URL not set)")
    end
end
