-- Unit tests for sdk/updates/panel_section.lua against a fake controller.
-- MOCK: the controller stands in for sdk/ui/host_panel.lua (owned elsewhere);
-- WebRequest/JSON come from tests/stubs/tts.lua.

local tts = require("tts")
local checker_mod = require("sdk.updates.checker")
local panel_section = require("sdk.updates.panel_section")

local IDS = panel_section.IDS

describe("sdk.updates.panel_section", function()
    local env, clock, checker, section, ctrl

    before_each(function()
        env = tts.install()
        clock = { t = 1700000000 }
        checker = checker_mod.new({
            installed = { version = "1.0.0", channel = "stable" },
            now = function() return clock.t end,
        })
        section = panel_section.new({ checker = checker })
        -- MOCK: records render() calls like host_panel's controller would.
        ctrl = { renders = 0 }
        function ctrl.render(self) self.renders = self.renders + 1 end
    end)

    after_each(function() tts.uninstall() end)

    local function desired()
        local d = {}
        section.render(ctrl, d)
        return d
    end

    local function release(tag)
        return JSON.encode({ tag_name = tag, html_url = "https://github.com/AndyW98/meeplemesh/releases/tag/" .. tag })
    end

    it("owns exactly the mm_upd_ ids", function()
        assert.is_true(section.owns("mm_upd_check"))
        assert.is_false(section.owns("mm_connect_x"))
        assert.is_false(section.owns(nil))
        for _, id in pairs(IDS) do assert.is_true(section.owns(id)) end
    end)

    it("shows 'not checked yet' with no banner controls initially", function()
        local d = desired()
        assert.equal("Not checked yet.", d[IDS.status].value)
        assert.equal("false", d[IDS.dismiss].active)
        assert.equal("false", d[IDS.link_row].active)
        assert.equal("Turn update checks off", d[IDS.optout].value)
    end)

    it("check now starts a manual check and re-renders when the response arrives", function()
        section.on_click(ctrl, { color = "White" }, IDS.check)
        assert.equal(1, #env.requests)
        local before = ctrl.renders
        env:respond(1, { response_code = 200, text = release("v1.4.0") })
        assert.is_true(ctrl.renders > before)
        local d = desired()
        assert.is_truthy(d[IDS.status].value:find("1.4.0", 1, true))
        assert.equal("true", d[IDS.dismiss].active)
        assert.equal("true", d[IDS.snooze].active)
        assert.equal("true", d[IDS.link_row].active)
        assert.is_truthy(d[IDS.link].text:find("releases/tag/v1.4.0", 1, true))
        assert.is_truthy(d[IDS.note].value:find("never downloads", 1, true))
    end)

    it("disables the check button while a check is running", function()
        section.on_click(ctrl, nil, IDS.check)
        assert.equal("false", desired()[IDS.check].interactable)
        env:respond(1, { response_code = 200, text = release("v1.0.0") })
        assert.equal("true", desired()[IDS.check].interactable)
    end)

    it("dismiss and snooze hide the banner and keep the status line", function()
        section.on_click(ctrl, nil, IDS.check)
        env:respond(1, { response_code = 200, text = release("v1.4.0") })
        section.on_click(ctrl, nil, IDS.dismiss)
        local d = desired()
        assert.equal("false", d[IDS.dismiss].active)
        assert.equal("false", d[IDS.link_row].active)
        assert.is_truthy(d[IDS.note].value:find("dismissed", 1, true))

        checker:snooze(100)
        section.on_click(ctrl, nil, IDS.snooze)
        assert.is_truthy(desired()[IDS.note].value:find("snoozed", 1, true))
    end)

    it("opt-out toggles and stops automatic checks", function()
        section.on_click(ctrl, nil, IDS.optout)
        local d = desired()
        assert.equal("Turn update checks on", d[IDS.optout].value)
        assert.equal("Update checks are off.", d[IDS.status].value)
        assert.is_false(checker:on_load())
        section.on_click(ctrl, nil, IDS.optout)
        assert.equal("Turn update checks off", desired()[IDS.optout].value)
    end)

    it("shows offline and rate-limit states without raising", function()
        section.on_click(ctrl, nil, IDS.check)
        assert.has_no.errors(function() env:respond(1, { is_error = true }) end)
        assert.is_truthy(desired()[IDS.status].value:find("no connection", 1, true))
        clock.t = clock.t + 120
        section.on_click(ctrl, nil, IDS.check)
        env:respond(2, { response_code = 429, text = "", response_headers = { ["Retry-After"] = "60" } })
        assert.is_truthy(desired()[IDS.status].value:find("rate limit", 1, true))
    end)

    it("ignores unknown ids and link edits, and survives a broken checker", function()
        assert.has_no.errors(function()
            section.on_click(ctrl, nil, "mm_upd_unknown")
            section.on_end_edit(ctrl, nil, "edited", IDS.link)
        end)
        checker.notice = function() error("boom") end
        local d = desired()
        assert.equal("Update check unavailable.", d[IDS.status].value)
    end)

    it("attaches to a controller only once", function()
        desired()
        desired()
        section.on_click(ctrl, nil, IDS.check)
        assert.equal(1, #checker.subscribers)
    end)
end)
