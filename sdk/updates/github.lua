-- sdk/updates/github.lua: GitHub Releases source for update checks (#33).
--
-- Pure parsing and classification; no TTS globals. Requests are made by
-- sdk/updates/checker.lua. Endpoints (public, no API key):
--   latest stable:  GET https://api.github.com/repos/AndyW98/meeplemesh/releases/latest
--   release list:   GET https://api.github.com/repos/AndyW98/meeplemesh/releases?per_page=20
-- Both are documented by GitHub's REST API; reaching them through TTS
-- WebRequest is documented only by example (audit WR-18) and a custom
-- User-Agent is unverified (WR-21). The unauthenticated rate limit is set by
-- GitHub (check the current figure in GitHub's REST API docs); this module
-- only recognises the response and reports when to retry.
--
-- Lua 5.2 / MoonSharp only.

local version = require("sdk.version")
local tts_api = require("sdk.tts_api")

local M = {}

M.SOURCE = "github"
M.HOST = "api.github.com"
M.REPO = "AndyW98/meeplemesh"
M.LATEST_URL = "https://api.github.com/repos/AndyW98/meeplemesh/releases/latest"
M.LIST_URL = "https://api.github.com/repos/AndyW98/meeplemesh/releases?per_page=20"
M.HEADERS = {
    ["Accept"] = "application/vnd.github+json",
    ["User-Agent"] = "MeepleMesh-update-check", -- honoured by TTS? unverified (WR-21)
}

local function header(request, name)
    local get = tts_api.field(request, "getResponseHeader")
    if type(get) ~= "function" then return nil end
    -- TTS instance functions use dot syntax (request.getResponseHeader(name)).
    local ok, value = pcall(get, name)
    if ok and value ~= nil then return tostring(value) end
    -- Fall back to method-call style in case an implementation expects self.
    ok, value = pcall(get, request, name)
    if ok and value ~= nil then return tostring(value) end
    return nil
end

--- Reduce one release object to the fields we keep, or nil, reason.
-- Drafts and unparsable tags are rejected. Only github.com links are kept.
function M.parse_release(obj)
    if type(obj) ~= "table" then return nil, "release is not an object" end
    if obj.draft == true then return nil, "draft" end
    local tag = obj.tag_name
    if type(tag) ~= "string" then return nil, "no tag_name" end
    local parsed = version.parse(tag)
    if not parsed then return nil, "tag is not a semantic version" end
    local url = obj.html_url
    if type(url) ~= "string" or not url:match("^https://github%.com/") then
        url = "https://github.com/" .. M.REPO .. "/releases/tag/" .. tag
    end
    return {
        version = (tag:gsub("^v", "")),
        tag = tag,
        url = url,
        name = type(obj.name) == "string" and obj.name or nil,
        published_at = type(obj.published_at) == "string" and obj.published_at or nil,
        prerelease = (obj.prerelease == true) or (#parsed.prerelease > 0),
    }
end

--- Classify a finished WebRequest. Returns {ok=true, body=<decoded>} or
-- {ok=false, reason=..., message=..., retry_after=<seconds>|nil,
--  reset_at=<epoch>|nil}. Reasons: offline, rate_limited, not_found, http,
-- malformed. Never raises. `request` is a userdata in TTS (sdk/tts_api.lua).
function M.classify(request, decode, now)
    if not tts_api.is_api(request) then
        return { ok = false, reason = "offline", message = "no response" }
    end
    if tts_api.field(request, "is_error") then
        return { ok = false, reason = "offline", message = "request failed" }
    end
    local code = tonumber(tts_api.field(request, "response_code")) or 0
    if code == 403 or code == 429 then
        local remaining = header(request, "x-ratelimit-remaining")
        local retry = tonumber(header(request, "retry-after") or "")
        local reset = tonumber(header(request, "x-ratelimit-reset") or "")
        if code == 429 or retry or remaining == "0" then
            local wait = retry
            if not wait and reset and now then wait = math.max(0, reset - now) end
            return { ok = false, reason = "rate_limited", message = "GitHub rate limit reached",
                retry_after = wait, reset_at = reset }
        end
        return { ok = false, reason = "http", message = "HTTP " .. code }
    end
    if code == 404 then
        return { ok = false, reason = "not_found", message = "HTTP 404" }
    end
    if code < 200 or code >= 300 then
        return { ok = false, reason = "http", message = "HTTP " .. tostring(code) }
    end
    local text = tts_api.field(request, "text")
    if type(text) ~= "string" or text == "" then
        return { ok = false, reason = "malformed", message = "empty response" }
    end
    local ok, body = pcall(decode, text)
    if not ok or type(body) ~= "table" then
        return { ok = false, reason = "malformed", message = "response is not JSON" }
    end
    return { ok = true, body = body }
end

--- Reduce a releases list to {stable = release|nil, prerelease = release|nil},
-- the highest of each kind. Unusable entries are skipped. Returns nil, reason
-- if the body is not a list.
function M.pick(list)
    if type(list) ~= "table" then return nil, "not a list" end
    local best = {}
    for _, obj in ipairs(list) do
        local rel = M.parse_release(obj)
        if rel then
            local slot = rel.prerelease and "prerelease" or "stable"
            local cur = best[slot]
            if not cur or version.compare(rel.version, cur.version) == 1 then best[slot] = rel end
        end
    end
    return best
end

return M
