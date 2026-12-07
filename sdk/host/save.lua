-- sdk/host/save.lua: the host's script_state rules (issue #8, moved here by #66).
--
--   local save_mod = require("sdk.host.save")
--   local saver = save_mod.new({ print = print })
--   local sections = saver:load(script_state, JSON.decode)   -- in onLoad
--   local text = saver:save(sections, JSON.encode, is_secret)  -- in onSave
--
-- Shared by every host of MeepleMesh: the Global script (games built for
-- MeepleMesh) and the controller object script (an existing mod, #66). The
-- rules are the same for both, because both return their state from onSave
-- (audit SP-1, SP-3; an object's onSave works like Global's, EVT/P12 C6):
--   * the envelope and the secret scan are sdk/state/persist.lua: a section
--     holding the in-memory key is dropped, never written (D12, D13);
--   * the untouched text of a save written by a newer MeepleMesh is returned
--     as is, never overwritten;
--   * a failed save keeps the last good text (seeded from the text that
--     loaded, so a failed first save cannot wipe the save file);
--   * the drop and error warnings go to the host's chat only (print, UI-8),
--     once per distinct problem, never with the offending text.
--
-- Pure Lua; the JSON functions and print are injected.

local persist = require("sdk.state.persist")

local M = {}

local Saver = {}
Saver.__index = Saver

--- New saver. options: print (function(text), host chat; default the global
-- print), drop_order (sections persist may drop when the save is too large,
-- default { "agents" }).
function M.new(options)
    options = options or {}
    local self = setmetatable({}, Saver)
    self.print = options.print or function(text) print(text) end
    self.drop_order = options.drop_order or { "agents" }
    self:reset()
    return self
end

--- Forget everything about the previous load (rewind, reload).
function Saver:reset()
    self.newer_save = nil
    self.last_good = ""
    self.warned_drop = nil
    self.warned_error = nil
end

--- Decode script_state into sections ({} for a fresh, foreign or unreadable
-- save). `decode` is JSON.decode; without it nothing is read.
function Saver:load(script_state, decode)
    self:reset()
    if type(decode) ~= "function" then return {} end
    local decoded, why = persist.decode(script_state, { decode = decode })
    if decoded then
        if type(script_state) == "string" and script_state ~= "" then
            self.last_good = script_state -- a failed first save keeps this text
        end
        return decoded
    end
    if why == "newer save version" then
        self.newer_save = script_state
        self.print("[MeepleMesh] This save was made by a newer MeepleMesh version. Its settings were not "
            .. "loaded and will be kept unchanged when the game saves. Update MeepleMesh to use them.")
    elseif why == "corrupt save" then
        self.print("[MeepleMesh] The saved MeepleMesh settings could not be read; starting with defaults.")
    end
    -- "unrecognized save": a foreign script_state; start with defaults silently.
    return {}
end

--- The untouched text of a newer save, or nil.
function Saver:newer()
    return self.newer_save
end

--- Encode `sections` for onSave. Returns the text to return from onSave:
-- the newer save untouched, the new text, or the last good text on failure.
function Saver:save(sections, encode, is_secret)
    if self.newer_save then return self.newer_save end
    local text, why, report = persist.encode(sections,
        { encode = encode, is_secret = is_secret, drop_order = self.drop_order })
    if text then report = why end -- success: (text, report); failure: (nil, reason, report)
    local dropped = report and report.dropped
    local names = {}
    for name in pairs(dropped or {}) do names[#names + 1] = name end
    table.sort(names)
    local signature = table.concat(names, ",")
    if signature ~= "" then
        if signature ~= self.warned_drop then
            self.print("[MeepleMesh] Some settings were not saved because they look like an API key: "
                .. signature .. ". Keys are never saved; re-enter them after loading.")
            self.warned_drop = signature
        end
    else
        self.warned_drop = nil
    end
    if text then
        self.warned_error = nil -- a good save clears the error-warning state
        self.last_good = text
        return text
    end
    if why ~= self.warned_error then
        self.print("[MeepleMesh] Settings could not be saved (" .. tostring(why) .. "); keeping the previous save.")
        self.warned_error = why
    end
    return self.last_good
end

return M
