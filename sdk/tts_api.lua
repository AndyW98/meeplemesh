-- Checks for Tabletop Simulator API values.
--
-- In TTS (MoonSharp), the API globals WebRequest, Wait, Time, UI and Player,
-- and player and object instances, are userdata, not Lua tables. JSON and
-- Vector are tables. Seen in TTS beta v20.0.2 by printing type() for each
-- global (docs/developer/tts-api-audit.md LUA-12). A `type(x) == "table"`
-- check therefore rejects the real API, so SDK code uses is_api() instead.
-- Unit tests imitate this with userdata stubs (tests/stubs/tts.lua).

local M = {}

--- True if `value` can hold API fields: a table (tests, plain data) or a
-- userdata (the real TTS API). Fields still need their own type checks.
function M.is_api(value)
    local t = type(value)
    return t == "table" or t == "userdata"
end

--- `value[key]` if `value` is an API value, else nil. Never raises: a
-- userdata without that member may raise on access in MoonSharp.
function M.field(value, key)
    if not M.is_api(value) then return nil end
    local ok, result = pcall(function() return value[key] end)
    if ok then return result end
    return nil
end

return M
