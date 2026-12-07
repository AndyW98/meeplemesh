-- sdk/providers/webrequest_transport.lua: the default transport, over TTS
-- WebRequest.custom (audit D6, WR-1..WR-8).
--
-- Transport interface (shared with sdk/providers/mock_transport.lua):
--
--   handle = transport.send(request, on_response)
--     request  = { url = string, method = string, headers = {string=string},
--                  body = string|nil }
--     on_response(response), response = {
--         error = string|nil,   -- set when the request did not complete
--         status = number,      -- HTTP status (0 if unknown)
--         body = string|nil,    -- response text
--         retry_after = number|nil, -- seconds, from a Retry-After header
--     }
--   handle.cancel()             -- best effort; on_response may still fire
--
-- Facts (documented only, not yet run in TTS): requests run on the host only
-- (WR-9); HTTP 4xx/5xx are not request errors, `response_code` carries them
-- (WR-5); `download` must be true to read `text` (WR-8); `dispose()` is a
-- best-effort abort and whether the callback still fires is unverified
-- (WR-11), so callers must discard late responses (D7). There is no timeout
-- parameter (WR-10): the provider runs its own timer. No streaming (D8).
-- Plain-HTTP and localhost/LAN endpoints are untested until probe P04 (D9).

local tts_api = require("sdk.tts_api")

local M = {}

local function header(req, name)
    if type(req.getResponseHeader) ~= "function" then return nil end
    local ok, value = pcall(req.getResponseHeader, name)
    if ok and type(value) == "string" then return value end
    return nil
end

--- Send `request` with WebRequest.custom. Returns a handle with cancel().
function M.send(request, on_response)
    local web = rawget(_G, "WebRequest")
    local done = false
    local handle = {}

    local function finish(response)
        if done then return end
        done = true
        on_response(response)
    end

    if type(tts_api.field(web, "custom")) ~= "function" then -- userdata in TTS
        finish({ error = "WebRequest is not available", status = 0 })
        handle.cancel = function() return false end
        return handle
    end

    -- Header keys and values must be strings (WR-2).
    local headers = {}
    for k, v in pairs(request.headers or {}) do headers[tostring(k)] = tostring(v) end

    local instance
    local ok = pcall(function()
        instance = web.custom(request.url, request.method or "POST", true, request.body or "", headers,
            function(req)
                if req.is_error then
                    finish({ error = tostring(req.error or "request failed"), status = 0 })
                    return
                end
                finish({
                    status = tonumber(req.response_code) or 0,
                    body = req.text,
                    retry_after = tonumber(header(req, "Retry-After") or ""),
                })
            end)
    end)
    if not ok then
        finish({ error = "could not start the request", status = 0 })
    end

    function handle.cancel()
        if done then return false end
        done = true
        if instance and type(instance.dispose) == "function" then
            pcall(instance.dispose)
        end
        return true
    end

    return handle
end

return M
