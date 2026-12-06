-- Unit tests for sdk/updates/checker.lua, github.lua and workshop.lua.
-- MOCK: WebRequest and JSON come from tests/stubs/tts.lua; the clock is a
-- fake. Nothing here talks to GitHub or Steam.

local tts = require("tts")
local checker_mod = require("sdk.updates.checker")
local github = require("sdk.updates.github")
local workshop = require("sdk.updates.workshop")

local NOW = 1700000000

local function release(tag, extra)
    local r = {
        tag_name = tag, name = "Release " .. tag, draft = false, prerelease = false,
        html_url = "https://github.com/AndyW98/meeplemesh/releases/tag/" .. tag,
        published_at = "2026-01-01T00:00:00Z",
    }
    for k, v in pairs(extra or {}) do r[k] = v end
    return r
end

describe("sdk.updates.checker", function()
    local env, clock

    before_each(function()
        env = tts.install()
        clock = { t = NOW }
    end)

    after_each(function() tts.uninstall() end)

    local function new(opts)
        opts = opts or {}
        local c = checker_mod.new({
            installed = opts.installed or { version = "1.0.0", channel = "stable" },
            config = opts.config, state = opts.state,
            now = function() return clock.t end,
            workshop_fetch = opts.workshop_fetch,
        })
        return c
    end

    local function answer(index, code, body, headers)
        local text = body
        if type(body) == "table" then text = JSON.encode(body) end
        env:respond(index, { response_code = code, text = text, response_headers = headers })
    end

    it("reports a newer stable release with source, versions and a link", function()
        local c = new()
        local done
        local summary = c:check({ on_done = function(s) done = s end })
        assert.same({ "github" }, summary.ran)
        assert.equal(1, #env.requests)
        assert.equal(github.LATEST_URL, env.requests[1].url)
        assert.equal("GET", env.requests[1].method)
        assert.is_nil(env.requests[1].headers["Authorization"]) -- no API key
        answer(1, 200, release("v1.2.0"))
        local n = c:notice()
        assert.is_true(n.banner)
        assert.equal("GitHub", n.source)
        assert.equal("1.2.0", n.latest)
        assert.equal("1.0.0", n.installed)
        assert.is_truthy(n.link:find("releases/tag/v1.2.0", 1, true))
        assert.is_truthy(n.text:find("1.2.0", 1, true))
        assert.is_truthy(done)
        assert.is_false(c:checking())
    end)

    it("says up to date for an equal version and ahead for an older release", function()
        local c = new()
        c:check({})
        answer(1, 200, release("v1.0.0"))
        local n = c:notice()
        assert.is_false(n.banner)
        assert.is_truthy(n.status_text:find("Up to date", 1, true))

        clock.t = clock.t + 7 * 3600
        c:check({})
        answer(2, 200, release("v0.9.0"))
        n = c:notice()
        assert.is_false(n.banner)
        assert.is_truthy(n.status_text:find("newer than the latest", 1, true))
    end)

    it("fetches the release list only on non-stable channels and separates prereleases", function()
        local c = new({ installed = { version = "1.0.0", channel = "stable" } })
        c:check({})
        answer(1, 200, release("v1.0.0"))
        assert.equal(1, #env.requests) -- stable users: no list request

        local b = new({ installed = { version = "1.1.0-beta.1", channel = "beta" } })
        b:check({})
        answer(2, 200, release("v1.0.0"))
        assert.equal(3, #env.requests)
        assert.equal(github.LIST_URL, env.requests[3].url)
        answer(3, 200, {
            release("v1.1.0-beta.2", { prerelease = true }),
            release("v1.1.0-beta.1", { prerelease = true }),
            release("v1.0.0"),
            release("v9.9.9", { draft = true }),
        })
        local n = b:notice()
        assert.is_true(n.banner)
        assert.is_true(n.prerelease)
        assert.equal("1.1.0-beta.2", n.latest)
        assert.is_truthy(n.text:find("Prerelease", 1, true))
    end)

    it("does not offer a prerelease as the update for stable users unless asked", function()
        local c = new({ config = { include_prereleases = true } })
        c:check({})
        answer(1, 200, release("v1.0.0"))
        answer(2, 200, { release("v1.1.0-rc.1", { prerelease = true }), release("v1.0.0") })
        local n = c:notice()
        assert.is_true(n.prerelease)
        assert.equal("1.1.0-rc.1", n.latest)

        local stable_only = new()
        stable_only:check({})
        answer(3, 200, release("v1.0.0"))
        assert.is_false(stable_only:notice().banner)
    end)

    it("handles malformed JSON, empty bodies and non-version tags without raising", function()
        for _, text in ipairs({ "{not json", "", "[1,2", '"just a string"' }) do
            clock.t = clock.t + 7 * 3600
            local c = new()
            assert.has_no.errors(function() c:check({}) end)
            local index = #env.requests
            assert.has_no.errors(function() env:respond(index, { response_code = 200, text = text }) end)
            local n = c:notice()
            assert.is_false(n.banner)
            assert.is_truthy(n.status_text:find("unavailable", 1, true))
        end
        local c = new()
        c:check({})
        answer(#env.requests, 200, { tag_name = "latest" })
        assert.is_false(c:notice().banner)
        c = new()
        c:check({})
        answer(#env.requests, 200, { tag_name = 42 })
        assert.is_truthy(c:notice().status_text:find("unavailable", 1, true))
    end)

    it("treats HTTP errors as unavailable and keeps the last good result", function()
        local c = new()
        c:check({})
        answer(1, 200, release("v1.5.0"))
        assert.is_true(c:notice().banner)
        for i, code in ipairs({ 500, 503, 401 }) do
            clock.t = clock.t + 7 * 3600
            c:check({})
            answer(1 + i, code, "oops")
            local n = c:notice()
            assert.is_truthy(n.status_text:find("1.5.0", 1, true)) -- cached result still shown
            assert.is_truthy(n.status_text:find("Last check failed", 1, true))
        end
    end)

    it("reports offline when the request fails to complete", function()
        local c = new()
        c:check({})
        env:respond(1, { is_error = true, error = "Cannot resolve destination host" })
        local n = c:notice()
        assert.is_false(n.banner)
        assert.is_truthy(n.status_text:find("no connection", 1, true))
    end)

    it("reports offline when the request cannot even start", function()
        _G.WebRequest = { custom = function() error("boom") end }
        local c = new()
        assert.has_no.errors(function() c:check({}) end)
        assert.is_truthy(c:notice().status_text:find("no connection", 1, true))
        assert.is_false(c:checking())
    end)

    it("does not raise into the caller when a callback or on_done errors", function()
        local c = new()
        c:subscribe(function() error("subscriber boom") end)
        c:check({ on_done = function() error("done boom") end })
        assert.has_no.errors(function() answer(1, 200, release("v2.0.0")) end)
        assert.is_true(c:notice().banner)
    end)

    it("backs off after a rate-limit response (403 with headers, 429)", function()
        local c = new()
        c:check({})
        answer(1, 403, '{"message":"API rate limit exceeded"}',
            { ["X-RateLimit-Remaining"] = "0", ["X-RateLimit-Reset"] = tostring(NOW + 1800) })
        local n = c:notice()
        assert.is_truthy(n.status_text:find("rate limit", 1, true))
        assert.equal(NOW + 1800, c.state.blocked_until.github)

        -- Even "check now" respects the back-off.
        clock.t = NOW + 900
        local s = c:check({ manual = true })
        assert.equal("rate_limited", s.skipped.github)
        assert.equal(1, #env.requests)

        -- After the reset time a manual check goes through again.
        clock.t = NOW + 1801
        c:check({ manual = true })
        assert.equal(2, #env.requests)

        local d = new()
        clock.t = NOW + 100000
        d:check({})
        answer(#env.requests, 429, "", { ["Retry-After"] = "120" })
        assert.equal(clock.t + 120, d.state.blocked_until.github)
    end)

    it("treats a plain 403 without rate-limit headers as an ordinary HTTP error", function()
        local c = new()
        c:check({})
        answer(1, 403, "forbidden")
        assert.is_nil(c.state.blocked_until.github)
        assert.is_truthy(c:notice().status_text:find("HTTP 403", 1, true))
    end)

    it("throttles automatic and manual checks per source", function()
        local c = new()
        c:check({})
        answer(1, 200, release("v1.0.0"))
        clock.t = NOW + 30
        assert.equal("throttled", c:check({ manual = true }).skipped.github)
        clock.t = NOW + 61
        local s = c:check({ manual = true })
        assert.same({ "github" }, s.ran)
        answer(2, 200, release("v1.0.0"))
        -- Automatic checks use the longer interval and the persisted timestamp.
        clock.t = NOW + 3600
        assert.equal("throttled", c:check({}).skipped.github)
        assert.equal(2, #env.requests)

        local reloaded = new({ state = c:export_state() })
        clock.t = NOW + 3700
        assert.is_false(reloaded:on_load())
        assert.equal(2, #env.requests)
        clock.t = NOW + 7 * 3600
        assert.is_true(reloaded:on_load())
        assert.equal(3, #env.requests)
    end)

    it("counts failed attempts toward the interval so offline play does not spam", function()
        local c = new()
        c:check({})
        env:respond(1, { is_error = true })
        clock.t = NOW + 10
        c:check({})
        assert.equal(1, #env.requests)
    end)

    it("ignores a second check while one is in flight", function()
        local c = new()
        c:check({})
        local s = c:check({ manual = true })
        assert.equal("busy", s.skipped.all)
        assert.equal(1, #env.requests)
    end)

    it("makes no request when opted out, but 'check now' still works", function()
        local c = new()
        c:set_opt_out(true)
        assert.is_false(c:on_load())
        assert.equal("opted_out", c:check({}).skipped.all)
        assert.equal(0, #env.requests)
        assert.is_truthy(c:notice().status_text:find("off", 1, true))
        c:check({ manual = true })
        assert.equal(1, #env.requests)
        answer(1, 200, release("v3.0.0"))
        assert.is_false(c:notice().banner) -- opted out: no banner
        assert.is_true(c:export_state().opt_out)
    end)

    it("makes no request when disabled by the mod config", function()
        local c = new({ config = { enabled = false } })
        assert.is_false(c:on_load())
        assert.equal("opted_out", c:check({ manual = true }).skipped.all)
        assert.equal(0, #env.requests)
    end)

    it("skips the automatic load check on a development build", function()
        local c = new({ installed = { version = "0.0.0-dev", channel = "dev" } })
        assert.is_false(c:on_load())
        assert.equal(0, #env.requests)
        c:check({ manual = true })
        answer(1, 200, release("v1.0.0"))
        local n = c:notice()
        assert.is_false(n.banner)
        assert.is_truthy(n.status_text:find("Development build", 1, true))
    end)

    it("dismisses one release and shows the next; snooze hides all until it expires", function()
        local c = new()
        c:check({})
        answer(1, 200, release("v1.1.0"))
        assert.is_true(c:notice().banner)
        c:dismiss()
        local n = c:notice()
        assert.is_false(n.banner)
        assert.is_true(n.dismissed)
        local saved = c:export_state()
        assert.equal("github:1.1.0", saved.dismissed)

        clock.t = NOW + 7 * 3600
        local again = new({ state = saved })
        again:check({})
        answer(2, 200, release("v1.2.0"))
        assert.is_true(again:notice().banner)

        again:snooze(3600)
        n = again:notice()
        assert.is_false(n.banner)
        assert.is_true(n.snoozed)
        clock.t = clock.t + 3601
        assert.is_true(again:notice().banner)
    end)

    it("announces each release in chat only once", function()
        local c = new()
        c:check({})
        answer(1, 200, release("v1.1.0"))
        local line = c:take_announcement()
        assert.is_truthy(line:find("1.1.0", 1, true))
        assert.is_nil(c:take_announcement())
        assert.is_nil(new({ state = c:export_state() }):take_announcement())
    end)

    it("ignores late responses after dispose (rewind/reload)", function()
        local c = new()
        c:check({})
        c:dispose()
        assert.has_no.errors(function() answer(1, 200, release("v5.0.0")) end)
        assert.is_nil(c.state.github)
    end)

    it("exports only plain data and survives garbage saved state", function()
        local c = new()
        c:check({})
        answer(1, 200, release("v1.1.0"))
        local s = c:export_state()
        local function plain(t)
            for _, v in pairs(t) do
                local ty = type(v)
                assert.is_true(ty == "string" or ty == "number" or ty == "boolean" or ty == "table")
                if ty == "table" then plain(v) end
            end
        end
        plain(s)
        assert.is_falsy(JSON.encode(s):find("key", 1, true))
        for _, junk in ipairs({ "x", 5, { github = "bad", last_request = 3, dismissed = 7 },
            { github = { stable = { version = "nope" } } } }) do
            local d = new({ state = junk })
            assert.has_no.errors(function() d:notice() end)
        end
    end)

    describe("Steam Workshop (off by default, unverified)", function()
        it("never makes a request or calls a fetcher without an item id", function()
            local called = false
            local c = new({ workshop_fetch = function() called = true end })
            local s = c:check({})
            assert.equal("no_item_id", s.skipped.workshop)
            answer(1, 200, release("v1.0.0"))
            assert.equal(1, #env.requests) -- only GitHub
            assert.is_false(called)
            assert.equal("disabled", c:notice().workshop.status)
            assert.equal("", workshop.PUBLISHED_ITEM_ID)
            assert.is_false(workshop.ENDPOINT_VERIFIED)
        end)

        it("does nothing with an item id but no fetcher (endpoint unverified)", function()
            local c = new({ config = { workshop_item_id = "123456" } })
            local s = c:check({})
            assert.equal("unverified_endpoint", s.skipped.workshop)
            assert.equal(1, #env.requests)
            local n = c:notice()
            assert.is_truthy(n.workshop_text:find("unverified", 1, true))
        end)

        it("rejects non-numeric item ids", function()
            assert.is_false(workshop.enabled(""))
            assert.is_false(workshop.enabled("abc"))
            assert.is_false(workshop.enabled("12 34"))
            assert.is_false(workshop.enabled(nil))
            assert.is_true(workshop.enabled("123456"))
        end)

        it("uses semver when the fetcher provides a version and dedups the same release", function()
            local fetcher = function(id, cb)
                assert.equal("123456", id)
                cb({ version = "1.2.0", updated_at = NOW })
            end
            local c = new({ config = { workshop_item_id = "123456" }, workshop_fetch = fetcher })
            c:check({})
            answer(1, 200, release("v1.2.0"))
            local n = c:notice()
            assert.is_true(n.banner)
            assert.equal("GitHub", n.source)
            assert.is_truthy(n.text:find("also", 1, true) or n.text:find("same version", 1, true))
        end)

        it("flags timestamp-only detection as such", function()
            local fetcher = function(_, cb) cb({ updated_at = NOW + 500 }) end
            local c = new({ config = { workshop_item_id = "123456", installed_published_at = NOW },
                workshop_fetch = fetcher })
            c:check({})
            answer(1, 200, release("v1.0.0"))
            local n = c:notice()
            assert.is_true(n.timestamp_only)
            assert.is_true(n.banner)
            assert.is_truthy(n.text:find("timestamp only", 1, true))
            assert.is_nil(n.latest)
        end)

        it("survives a failing or erroring fetcher", function()
            local c = new({ config = { workshop_item_id = "1" }, workshop_fetch = function() error("x") end })
            assert.has_no.errors(function() c:check({}) end)
            answer(1, 200, release("v1.0.0"))
            assert.is_false(c:checking())
            local d = new({ config = { workshop_item_id = "1" },
                workshop_fetch = function(_, cb) cb({ error = "nope" }) end })
            clock.t = clock.t + 100000
            d:check({})
            answer(#env.requests, 200, release("v1.0.0"))
            assert.equal("unavailable", d:notice().workshop.status)
        end)

        it("compares semver and timestamps per the interface", function()
            local installed = { version = "1.0.0", published_at = 100 }
            assert.same({ kind = "semver", newer = true, equal = false },
                workshop.compare(installed, { version = "1.0.1", updated_at = 1 }))
            assert.same({ kind = "semver", newer = false, equal = true },
                workshop.compare(installed, { version = "1.0.0" }))
            assert.same({ kind = "timestamp", newer = true, equal = false },
                workshop.compare(installed, { updated_at = 200 }))
            assert.same({ kind = "timestamp", newer = false, equal = false },
                workshop.compare(installed, { updated_at = 50 }))
            assert.is_nil(workshop.compare(installed, {}))
            assert.is_nil(workshop.compare(nil, {}))
        end)
    end)
end)

describe("sdk.updates.github", function()
    it("parses releases defensively", function()
        assert.is_nil(github.parse_release("x"))
        assert.is_nil(github.parse_release({ tag_name = "v1.0.0", draft = true }))
        assert.is_nil(github.parse_release({ tag_name = "nightly" }))
        local r = github.parse_release({ tag_name = "v1.0.0", html_url = "http://evil.example/x" })
        assert.equal("1.0.0", r.version)
        assert.is_truthy(r.url:find("^https://github%.com/AndyW98/meeplemesh/"))
        assert.is_true(github.parse_release({ tag_name = "v1.0.0-rc.1" }).prerelease)
    end)

    it("picks the highest stable and prerelease and rejects non-lists", function()
        local best = github.pick({
            { tag_name = "v1.0.0" }, { tag_name = "v1.2.0" }, { tag_name = "v1.10.0" },
            { tag_name = "v2.0.0-beta.1", prerelease = true }, { tag_name = "junk" },
        })
        assert.equal("1.10.0", best.stable.version)
        assert.equal("2.0.0-beta.1", best.prerelease.version)
        assert.is_nil(github.pick("x"))
    end)

    it("classifies 404 as not_found (no release yet)", function()
        local res = github.classify({ response_code = 404, text = "{}" }, function() return {} end, 0)
        assert.equal("not_found", res.reason)
    end)
end)
