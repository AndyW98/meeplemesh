-- sdk/updates/checker.lua: update checks and notices (#33).
--
-- Checks GitHub Releases (sdk/updates/github.lua) and, only if a published
-- item id is configured AND a fetcher is injected, the Steam Workshop
-- (sdk/updates/workshop.lua, unverified). It only REPORTS: it never
-- downloads, executes or replaces anything, and it opens no URL (links are
-- shown as copyable text; opening URLs from TTS is unverified).
--
-- Safety rules (audit D15, D16):
--   * every callback and every request start sits behind pcall, so a bad
--     response or a failing WebRequest can never raise into gameplay;
--   * results are cached in `state` and requests are throttled per source
--     (min interval for automatic checks, a shorter one for "check now",
--     and a back-off after a rate-limit response);
--   * `state` is a small plain table (strings, numbers, booleans, no
--     secrets). The orchestrator saves export_state() in onSave and passes
--     it back as opts.state in onLoad;
--   * dispose() makes late responses (after a rewind or reload) harmless.
--
-- Lua 5.2 / MoonSharp only; no global access except the injectable
-- WebRequest/JSON/os.time defaults.

local version = require("sdk.version")
local github = require("sdk.updates.github")
local workshop = require("sdk.updates.workshop")
local tts_api = require("sdk.tts_api")

local M = {}

M.STATE_VERSION = 1
M.DEFAULTS = {
    enabled = true,              -- mod-level switch (the user opt-out is in state)
    min_interval = 6 * 3600,     -- seconds between automatic checks per source
    manual_min_interval = 60,    -- seconds between "check now" requests per source
    rate_limit_backoff = 3600,   -- seconds to stay quiet after a rate-limit response
    snooze_seconds = 24 * 3600,
    workshop_item_id = workshop.PUBLISHED_ITEM_ID,
    installed_published_at = nil, -- epoch of the installed Workshop copy (timestamp mode)
    include_prereleases = nil,    -- nil: true unless the installed channel is "stable"
}

local Checker = {}
Checker.__index = Checker

-- Saved-state validation: anything unexpected is dropped, never raised.
local function num(v) return type(v) == "number" and v == v and v or nil end
local function str(v) return type(v) == "string" and v or nil end

local function clean_release(r)
    if type(r) ~= "table" or not version.parse(str(r.version) or "") then return nil end
    return {
        version = r.version, tag = str(r.tag), url = str(r.url), name = str(r.name),
        published_at = str(r.published_at), prerelease = r.prerelease == true,
    }
end

local function clean_entry(e)
    if type(e) ~= "table" then return nil end
    return {
        status = (e.status == "ok" or e.status == "error") and e.status or "error",
        checked_at = num(e.checked_at), reason = str(e.reason), message = str(e.message),
        stable = clean_release(e.stable), prerelease = clean_release(e.prerelease),
        version = str(e.version), updated_at = num(e.updated_at), url = str(e.url),
    }
end

local function clean_state(raw)
    local s = { v = M.STATE_VERSION, last_request = {}, blocked_until = {} }
    if type(raw) ~= "table" then return s end
    s.opt_out = raw.opt_out == true
    s.snoozed_until = num(raw.snoozed_until)
    s.dismissed = str(raw.dismissed)
    s.announced = str(raw.announced)
    for _, src in ipairs({ "github", "workshop" }) do
        if type(raw.last_request) == "table" then s.last_request[src] = num(raw.last_request[src]) end
        if type(raw.blocked_until) == "table" then s.blocked_until[src] = num(raw.blocked_until[src]) end
        s[src] = clean_entry(raw[src])
    end
    return s
end

--- Create a checker. Options:
--   installed        {version=, channel=} (default: sdk.version)
--   config           overrides for M.DEFAULTS
--   state            saved table from an earlier export_state()
--   web              WebRequest-like (default: global WebRequest)
--   json             JSON-like with decode (default: global JSON)
--   now              function returning epoch seconds (default: os.time)
--   workshop_fetch   fetcher per sdk/updates/workshop.lua (default: none)
function M.new(opts)
    opts = opts or {}
    local self = setmetatable({}, Checker)
    self.installed = opts.installed or { version = version.version(), channel = version.channel() }
    self.config = {}
    for k, v in pairs(M.DEFAULTS) do self.config[k] = v end
    for k, v in pairs(opts.config or {}) do self.config[k] = v end
    self.state = clean_state(opts.state)
    self.web = opts.web
    self.json = opts.json
    self.now_fn = opts.now
    self.workshop_fetch = opts.workshop_fetch
    self.subscribers = {}
    self.pending = nil
    self.generation = 0
    self.disposed = false
    return self
end

function Checker:now()
    local ok, t = pcall(self.now_fn or os.time)
    return ok and num(t) or 0
end

local function notify(self)
    for _, fn in ipairs(self.subscribers) do pcall(fn, self) end
end

--- Register fn(checker), called after the state changes (check finished,
-- dismissed, snoozed, opt-out changed). Errors in fn are swallowed.
function Checker:subscribe(fn)
    self.subscribers[#self.subscribers + 1] = fn
end

--- Plain-table copy of the persistent state (no secrets), for onSave.
function Checker:export_state()
    return clean_state(self.state)
end

--- Is checking allowed at all (mod switch on, user not opted out)?
function Checker:enabled()
    return self.config.enabled ~= false and not self.state.opt_out
end

function Checker:set_opt_out(opted_out)
    self.state.opt_out = opted_out == true
    notify(self)
end

function Checker:include_prereleases()
    local v = self.config.include_prereleases
    if v == nil then return self.installed.channel ~= "stable" end
    return v == true
end

function Checker:workshop_enabled()
    return workshop.enabled(self.config.workshop_item_id)
end

-- Throttle: returns nil if a request may start, else a reason string.
local function throttle(self, src, manual, now)
    local blocked = self.state.blocked_until[src]
    if blocked and now < blocked then return "rate_limited" end
    local last = self.state.last_request[src]
    local interval = manual and self.config.manual_min_interval or self.config.min_interval
    if last and now >= last and now - last < interval then return "throttled" end
    return nil
end

local function store_error(self, src, previous, kind_result, now)
    local entry = {
        status = "error", checked_at = now, reason = kind_result.reason,
        message = kind_result.message,
    }
    if previous then
        entry.stable, entry.prerelease = previous.stable, previous.prerelease
        entry.version, entry.updated_at, entry.url = previous.version, previous.updated_at, previous.url
    end
    self.state[src] = entry
    if kind_result.reason == "rate_limited" then
        local wait = kind_result.retry_after
        if not wait or wait < 0 then wait = self.config.rate_limit_backoff end
        self.state.blocked_until[src] = now + math.max(wait, self.config.manual_min_interval)
    end
end

local function start_request(self, url, callback)
    local web = self.web or WebRequest
    local ok, req
    -- WebRequest is userdata in TTS (sdk/tts_api.lua); field() never raises.
    local custom, get = tts_api.field(web, "custom"), tts_api.field(web, "get")
    if type(custom) == "function" then
        ok, req = pcall(custom, url, "GET", true, nil, github.HEADERS, callback)
    elseif type(get) == "function" then
        ok, req = pcall(get, url, callback)
    else
        return nil
    end
    if not ok then return nil end
    return req or true
end

local function decoder(self)
    local json = self.json or JSON
    return function(text) return json.decode(text) end
end

local function run_github(self, gen, done)
    local now = self:now()
    local previous = self.state.github
    self.state.last_request.github = now
    local entry = { status = "ok", checked_at = now }

    local function finish_error(result)
        store_error(self, "github", previous, result, now)
        done()
    end
    local function alive() return not self.disposed and gen == self.generation end

    local function step_list()
        if not self:include_prereleases() then
            self.state.github = entry
            return done()
        end
        local started = start_request(self, github.LIST_URL, function(request)
            if not alive() then return end
            local ok = pcall(function()
                local res = github.classify(request, decoder(self), self:now())
                if not res.ok then
                    entry.stable = entry.stable or (previous and previous.stable)
                    previous = entry
                    return finish_error(res)
                end
                local picked = github.pick(res.body)
                if not picked or (next(res.body) ~= nil and res.body[1] == nil) then
                    previous = entry
                    return finish_error({ reason = "malformed", message = "release list is not a list" })
                end
                entry.prerelease = picked.prerelease
                self.state.github = entry
                done()
            end)
            if not ok then
                previous = entry
                finish_error({ reason = "malformed", message = "unexpected response" })
            end
        end)
        if not started then finish_error({ reason = "offline", message = "request could not start" }) end
    end

    local started = start_request(self, github.LATEST_URL, function(request)
        if not alive() then return end
        local ok = pcall(function()
            local res = github.classify(request, decoder(self), self:now())
            if res.ok then
                local rel = github.parse_release(res.body)
                if not rel then
                    return finish_error({ reason = "malformed", message = "release has no usable version" })
                end
                entry[rel.prerelease and "prerelease" or "stable"] = rel
            elseif res.reason ~= "not_found" then
                return finish_error(res)
            end
            step_list()
        end)
        if not ok then finish_error({ reason = "malformed", message = "unexpected response" }) end
    end)
    if not started then finish_error({ reason = "offline", message = "request could not start" }) end
end

local function run_workshop(self, gen, done)
    local now = self:now()
    local previous = self.state.workshop
    self.state.last_request.workshop = now
    local ok_start = pcall(self.workshop_fetch, self.config.workshop_item_id, function(result)
        if self.disposed or gen ~= self.generation then return end
        local ok = pcall(function()
            if type(result) ~= "table" or result.error then
                local message = type(result) == "table" and str(result.error) or "bad result"
                store_error(self, "workshop", previous, { reason = "unavailable", message = message }, now)
            else
                self.state.workshop = {
                    status = "ok", checked_at = now, version = str(result.version),
                    updated_at = num(result.updated_at), url = str(result.url),
                }
            end
        end)
        if not ok then
            store_error(self, "workshop", previous, { reason = "malformed", message = "unexpected result" }, now)
        end
        done()
    end)
    if not ok_start then
        store_error(self, "workshop", previous, { reason = "unavailable", message = "fetcher failed" }, now)
        done()
    end
end

--- Run a check. opts: manual (bool; "check now", ignores opt-out and uses
-- the shorter interval), on_done(summary). The summary is
-- {ran = {source...}, skipped = {source = reason}}. Never raises.
function Checker:check(opts)
    opts = opts or {}
    local summary = { ran = {}, skipped = {} }
    local function finish()
        self.pending = nil
        notify(self)
        if opts.on_done then pcall(opts.on_done, summary) end
    end
    local ok = pcall(function()
        if self.pending then summary.skipped.all = "busy"; return end
        if self.config.enabled == false or (self.state.opt_out and not opts.manual) then
            summary.skipped.all = "opted_out"
            return
        end
        local now = self:now()
        local queue = {}
        local reason = throttle(self, "github", opts.manual, now)
        if reason then summary.skipped.github = reason else queue[#queue + 1] = "github" end
        if not self:workshop_enabled() then
            summary.skipped.workshop = "no_item_id" -- no request is ever made
        elseif type(self.workshop_fetch) ~= "function" then
            summary.skipped.workshop = "unverified_endpoint"
        else
            reason = throttle(self, "workshop", opts.manual, now)
            if reason then summary.skipped.workshop = reason else queue[#queue + 1] = "workshop" end
        end
        if #queue == 0 then return end
        self.generation = self.generation + 1
        local gen = self.generation
        self.pending = true
        local index = 0
        local function step()
            if self.disposed or gen ~= self.generation then return end
            index = index + 1
            local src = queue[index]
            if not src then return finish() end
            summary.ran[#summary.ran + 1] = src
            local ran_ok = pcall(src == "github" and run_github or run_workshop, self, gen, step)
            if not ran_ok then
                store_error(self, src, self.state[src],
                    { reason = "unavailable", message = "check failed" }, self:now())
                step()
            end
        end
        step()
        summary.started = true
    end)
    if not ok then self.pending = nil end
    if not summary.started then
        if opts.on_done then pcall(opts.on_done, summary) end
        if ok then notify(self) end
    end
    return summary
end

--- Automatic check at load. Skipped when opted out, disabled, or on a
-- development build. Returns true if a check was started.
function Checker:on_load()
    if not self:enabled() or self.installed.channel == "dev" then return false end
    local summary = self:check({ manual = false })
    return summary.started == true
end

--- Retire this checker: late responses are ignored (rewind/reload, D15).
function Checker:dispose()
    self.disposed = true
    self.generation = self.generation + 1
    self.subscribers = {}
end

function Checker:checking() return self.pending ~= nil end

-- ---------------------------------------------------------------- evaluation

local function github_view(self)
    local e = self.state.github
    if not e then return { status = "unknown" } end
    local v = { checked_at = e.checked_at, prerelease = nil }
    local stable = e.stable
    v.stale = e.status == "error"
    v.reason, v.message = e.reason, e.message
    if stable then
        v.latest, v.url = stable.version, stable.url
        local c = version.compare(stable.version, self.installed.version)
        v.status = (c == 1) and "update" or (c == 0 and "current" or "ahead")
    elseif e.status == "error" then
        v.status = "unavailable"
    else
        v.status = "no_release"
    end
    local pre = e.prerelease
    if pre and self:include_prereleases() then
        local newer_than_installed = version.compare(pre.version, self.installed.version) == 1
        local newer_than_stable = not stable or version.compare(pre.version, stable.version) == 1
        if newer_than_installed and newer_than_stable then
            v.prerelease = { version = pre.version, url = pre.url }
            if v.status ~= "update" and v.status ~= "unavailable" then v.status = "prerelease" end
        end
    end
    return v
end

local function workshop_view(self)
    if not self:workshop_enabled() then return { status = "disabled" } end
    local e = self.state.workshop
    if not e then
        return { status = type(self.workshop_fetch) == "function" and "unknown" or "unavailable",
            message = "Workshop endpoint unverified", url = workshop.link(self.config.workshop_item_id) }
    end
    if e.status == "error" then return { status = "unavailable", message = e.message } end
    local cmp = workshop.compare(
        { version = self.installed.version, published_at = self.config.installed_published_at },
        { version = e.version, updated_at = e.updated_at })
    local v = { latest = e.version, url = e.url or workshop.link(self.config.workshop_item_id) }
    if not cmp then v.status = "unknown"; return v end
    v.kind = cmp.kind
    v.status = cmp.newer and "update" or (cmp.equal and "current" or "ahead")
    return v
end

local function update_key(src, v)
    return src .. ":" .. tostring(v.latest or (v.prerelease and v.prerelease.version) or "?")
end

--- Notice model for the UI. Fields: status_text (always set), banner (bool,
-- an update notice should be shown), text, link, source, installed, latest,
-- prerelease (bool), timestamp_only (bool), key, snoozed, dismissed,
-- github, workshop (views).
function Checker:notice()
    local installed = self.installed.version
    local n = { installed = installed, banner = false }
    n.github, n.workshop = github_view(self), workshop_view(self)
    local g, w = n.github, n.workshop

    if self.pending then
        n.status_text = "Checking for updates..."
    elseif not self:enabled() then
        n.status_text = "Update checks are off."
    end

    local src, view
    if g.status == "update" or g.status == "prerelease" then
        src, view = "GitHub", g
    elseif w.status == "update" then
        src, view = "Steam Workshop", w
    end

    if view then
        n.source, n.link = src, view.url
        if view == g and g.status == "prerelease" then
            n.prerelease, n.latest = true, g.prerelease.version
            n.link = g.prerelease.url
            n.text = string.format("Prerelease available on GitHub: %s (installed %s). Prereleases may be unstable.",
                n.latest, installed)
            n.key = "github:" .. n.latest
        elseif view == w and w.kind == "timestamp" then
            n.timestamp_only = true
            n.text = "The Steam Workshop item changed since your copy was published (detected by "
                .. "timestamp only; the new version number is not known)."
            n.key = "workshop:ts:" .. tostring(self.state.workshop and self.state.workshop.updated_at)
        else
            n.latest = view.latest
            n.text = string.format("Update available on %s: %s (installed %s).", src, n.latest, installed)
            n.key = update_key(view == g and "github" or "workshop", view)
            -- Deduplicate the same release found on both sources.
            if view == g and w.status == "update" and w.kind == "semver" and w.latest == g.latest then
                n.text = n.text .. " The same version is on the Steam Workshop."
            end
        end
        if view == g and g.prerelease and g.status == "update" then
            n.text = n.text .. " Newer prerelease: " .. g.prerelease.version .. "."
        end
        n.dismissed = self.state.dismissed == n.key
        n.snoozed = (self.state.snoozed_until or 0) > self:now()
        n.banner = self:enabled() and not n.dismissed and not n.snoozed
            and self.installed.channel ~= "dev"
    end

    if not n.status_text then
        if n.text then
            n.status_text = n.text
        elseif g.status == "current" then
            n.status_text = string.format("Up to date (GitHub %s).", g.latest)
        elseif g.status == "ahead" then
            n.status_text = string.format("Installed %s is newer than the latest GitHub release (%s).",
                installed, g.latest)
        elseif g.status == "no_release" then
            n.status_text = "No GitHub release is published yet."
        elseif g.status == "unavailable" then
            if g.reason == "rate_limited" then
                n.status_text = "Update check paused: GitHub rate limit reached. Try again later."
            elseif g.reason == "offline" then
                n.status_text = "Update check unavailable: no connection to GitHub."
            else
                n.status_text = "Update check unavailable: " .. tostring(g.message or "unknown error") .. "."
            end
        else
            n.status_text = "Not checked yet."
        end
        if g.stale and g.status ~= "unavailable" then
            n.status_text = n.status_text .. " (Last check failed: " .. tostring(g.reason) .. ".)"
        end
    end
    if self.installed.channel == "dev" then
        n.status_text = "Development build: update notices are off. " .. n.status_text
    end
    if w.status == "unavailable" then
        n.workshop_text = "Steam Workshop check unavailable (endpoint unverified)."
    end
    return n
end

--- One chat line announcing an update, once per release (host only; the
-- orchestrator prints it). Returns nil if nothing new to announce.
function Checker:take_announcement()
    local n = self:notice()
    if not n.banner or self.state.announced == n.key then return nil end
    self.state.announced = n.key
    return "[MeepleMesh] " .. n.text .. " Open the host settings for the link."
end

--- Hide the current notice until a different release appears.
function Checker:dismiss()
    local n = self:notice()
    if n.key then self.state.dismissed = n.key end
    notify(self)
end

--- Hide notices for `seconds` (default config.snooze_seconds).
function Checker:snooze(seconds)
    self.state.snoozed_until = self:now() + (num(seconds) or self.config.snooze_seconds)
    notify(self)
end

return M
