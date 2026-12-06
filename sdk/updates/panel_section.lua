-- sdk/updates/panel_section.lua: host-panel section for update notices (#33).
--
-- Builds the table that sdk/ui/host_panel.lua's controller:add_section{...}
-- expects (owns, on_click, on_end_edit, render). No TTS globals. The XML it
-- drives is in sdk/updates/section.xml; element ids all start with "mm_upd_".
-- The notice is plain text inside the host panel, so it never blocks play,
-- and it only reports: nothing is downloaded, run or replaced, and the link
-- is copyable text (opening URLs from TTS is unverified).
--
-- Lua 5.2 / MoonSharp only.

local M = {}

M.PREFIX = "mm_upd_"
M.IDS = {
    root = "mm_upd_root",
    status = "mm_upd_status",
    note = "mm_upd_note",
    link_row = "mm_upd_link_row",
    link = "mm_upd_link",
    check = "mm_upd_check",
    dismiss = "mm_upd_dismiss",
    snooze = "mm_upd_snooze",
    optout = "mm_upd_optout",
}

M.COLORS = { info = "#FFFFFF", update = "#FFD966", warn = "#FF9E64" }

local function set(d, id, attr, value)
    d[id] = d[id] or {}
    d[id][attr] = value
end

--- Create the section. `checker` is an sdk.updates.checker instance.
function M.new(opts)
    assert(type(opts) == "table" and type(opts.checker) == "table", "panel_section needs a checker")
    local checker = opts.checker
    local section = {}
    local attached = nil

    -- Re-render the panel when a check finishes (async), once per controller.
    local function attach(ctrl)
        if attached == ctrl then return end
        attached = ctrl
        checker:subscribe(function() pcall(ctrl.render, ctrl) end)
    end

    function section.owns(id)
        return type(id) == "string" and id:sub(1, #M.PREFIX) == M.PREFIX
    end

    function section.on_click(ctrl, _, id)
        attach(ctrl)
        local ids = M.IDS
        if id == ids.check then
            checker:check({ manual = true })
        elseif id == ids.dismiss then
            checker:dismiss()
        elseif id == ids.snooze then
            checker:snooze()
        elseif id == ids.optout then
            checker:set_opt_out(not checker.state.opt_out)
        end
        pcall(ctrl.render, ctrl)
    end

    -- The link field is read-only; edits are ignored (the next render restores it).
    function section.on_end_edit(ctrl, _, _, id)
        if id == M.IDS.link then pcall(ctrl.render, ctrl) end
    end

    function section.render(ctrl, d)
        attach(ctrl)
        local ids = M.IDS
        local ok, n = pcall(checker.notice, checker)
        if not ok then
            set(d, ids.status, "value", "Update check unavailable.")
            return
        end
        local text = n.status_text
        if n.workshop_text then text = text .. " " .. n.workshop_text end
        set(d, ids.status, "value", text)
        set(d, ids.status, "color", n.banner and M.COLORS.update or M.COLORS.info)
        local note = ""
        if n.banner then
            note = "From " .. tostring(n.source) .. ". Copy the link below to read the notes. "
                .. "MeepleMesh never downloads or installs updates itself."
        elseif n.snoozed then
            note = "Update notice snoozed."
        elseif n.dismissed then
            note = "Update notice dismissed for this release."
        end
        set(d, ids.note, "value", note)
        set(d, ids.note, "active", note ~= "" and "true" or "false")
        set(d, ids.link_row, "active", (n.link and n.banner) and "true" or "false")
        set(d, ids.link, "text", n.link or "")
        set(d, ids.check, "interactable", checker:checking() and "false" or "true")
        set(d, ids.dismiss, "active", n.banner and "true" or "false")
        set(d, ids.snooze, "active", n.banner and "true" or "false")
        set(d, ids.optout, "value", checker.state.opt_out and "Turn update checks on" or "Turn update checks off")
    end

    return section
end

return M
