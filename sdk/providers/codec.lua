-- sdk/providers/codec.lua: safe JSON encode/decode over the TTS `JSON` global.
--
-- TTS documents JSON.encode/JSON.decode (audit LUA-11) but not what decode
-- does with malformed input (error, nil or a logged warning). Both calls are
-- wrapped in pcall and a nil/non-table result is reported as a failure, so
-- callers get (value) or (nil, reason) and never a raised error.
--
-- The JSON implementation can be replaced with set_json() (tests, or a pure
-- Lua codec if probe P01 shows TTS's JSON is unsuitable).

local M = {}

local impl = nil

--- Use `json` (a table with encode/decode) instead of the TTS JSON global.
-- Pass nil to go back to the global.
function M.set_json(json)
    impl = json
end

local function current()
    local json = impl or rawget(_G, "JSON")
    if type(json) ~= "table" or type(json.encode) ~= "function" or type(json.decode) ~= "function" then
        return nil
    end
    return json
end

--- Encode `value` to a JSON string. Returns (string) or (nil, reason).
function M.encode(value)
    local json = current()
    if not json then return nil, "JSON is not available" end
    local ok, result = pcall(json.encode, value)
    if not ok or type(result) ~= "string" then
        return nil, "could not encode JSON"
    end
    return result
end

--- Decode a JSON string. Returns (value) or (nil, reason).
-- Any JSON value may be returned; JSON null and decode failure both give nil.
function M.decode(text)
    if type(text) ~= "string" then return nil, "not a string" end
    local json = current()
    if not json then return nil, "JSON is not available" end
    local ok, result = pcall(json.decode, text)
    if not ok then return nil, "invalid JSON" end
    if result == nil then return nil, "invalid JSON or null" end
    return result
end

return M
