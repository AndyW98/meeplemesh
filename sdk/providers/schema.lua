-- sdk/providers/schema.lua: validate decoded model output against an action
-- schema. Pure data checks; nothing in the value is ever executed.
--
-- Supported JSON Schema subset (the same table is sent to the model as the
-- tool's `parameters`, so keep schemas within it):
--   type: "object" | "array" | "string" | "number" | "integer" | "boolean"
--         (or a list of those)
--   properties, required, additionalProperties = false   (objects)
--   items, minItems, maxItems                            (arrays)
--   minLength, maxLength, enum, const                    (strings and scalars)
--   minimum, maximum                                     (numbers)
-- Unknown keywords (description, title, ...) are ignored.
--
-- Note: the TTS/stub JSON decoder turns JSON null into nil, so a property
-- that is null is treated as missing.

local M = {}

local MAX_ERRORS = 10
local MAX_DEPTH = 32

local function is_sequence(t)
    local n = 0
    for k in pairs(t) do
        if type(k) ~= "number" or k < 1 or k % 1 ~= 0 then return false end
        n = n + 1
    end
    return n == #t
end

local function json_type(value)
    local t = type(value)
    if t == "table" then
        if next(value) == nil then return "empty" end
        return is_sequence(value) and "array" or "object"
    end
    if t == "number" then return (value % 1 == 0) and "integer" or "number" end
    return t
end

local function type_matches(expected, actual)
    if expected == actual then return true end
    if expected == "number" and actual == "integer" then return true end
    if actual == "empty" and (expected == "object" or expected == "array") then return true end
    return false
end

local function show(value)
    if type(value) == "string" then
        if #value > 40 then value = string.sub(value, 1, 40) .. "..." end
        return string.format("%q", value)
    end
    return tostring(value)
end

local validate

local function check_type(s, value, path, out)
    local expected = s.type
    if expected == nil then return true end
    local actual = json_type(value)
    local list = type(expected) == "table" and expected or { expected }
    for _, e in ipairs(list) do
        if type_matches(e, actual) then return true end
    end
    local name = actual == "empty" and "empty table" or actual
    out[#out + 1] = path .. ": expected " .. table.concat(list, "|") .. ", got " .. name
    return false
end

local function check_object(s, value, path, out, depth)
    for _, key in ipairs(s.required or {}) do
        if value[key] == nil then out[#out + 1] = path .. "." .. key .. ": required" end
    end
    local props = s.properties or {}
    for key, v in pairs(value) do
        local sub = props[key]
        if sub then
            validate(sub, v, path .. "." .. tostring(key), out, depth + 1)
        elseif s.additionalProperties == false then
            out[#out + 1] = path .. "." .. tostring(key) .. ": not allowed"
        elseif type(s.additionalProperties) == "table" then
            validate(s.additionalProperties, v, path .. "." .. tostring(key), out, depth + 1)
        end
    end
end

local function check_array(s, value, path, out, depth)
    local n = #value
    if s.minItems and n < s.minItems then out[#out + 1] = path .. ": needs at least " .. s.minItems .. " items" end
    if s.maxItems and n > s.maxItems then out[#out + 1] = path .. ": allows at most " .. s.maxItems .. " items" end
    if s.items then
        for i = 1, n do validate(s.items, value[i], path .. "[" .. i .. "]", out, depth + 1) end
    end
end

function validate(s, value, path, out, depth)
    if #out >= MAX_ERRORS then return end
    if depth > MAX_DEPTH then
        out[#out + 1] = path .. ": nested too deeply"
        return
    end
    if type(s) ~= "table" then return end
    if value == nil then
        out[#out + 1] = path .. ": missing"
        return
    end
    if not check_type(s, value, path, out) then return end
    if s.const ~= nil and value ~= s.const then
        out[#out + 1] = path .. ": must be " .. show(s.const)
    end
    if s.enum then
        local found = false
        for _, allowed in ipairs(s.enum) do
            if allowed == value then found = true end
        end
        if not found then out[#out + 1] = path .. ": " .. show(value) .. " is not an allowed value" end
    end
    local t = type(value)
    if t == "string" then
        if s.minLength and #value < s.minLength then out[#out + 1] = path .. ": too short" end
        if s.maxLength and #value > s.maxLength then out[#out + 1] = path .. ": too long" end
    elseif t == "number" then
        if s.minimum and value < s.minimum then out[#out + 1] = path .. ": below minimum " .. s.minimum end
        if s.maximum and value > s.maximum then out[#out + 1] = path .. ": above maximum " .. s.maximum end
    elseif t == "table" then
        local kind = json_type(value)
        if kind == "object" or (kind == "empty" and s.type ~= "array") then
            check_object(s, value, path, out, depth)
        elseif kind == "array" then
            check_array(s, value, path, out, depth)
        end
        if kind == "empty" and s.type == "array" then check_array(s, value, path, out, depth) end
    end
end

--- Validate `value` against `schema`. Returns (true) or (false, {messages}).
-- Messages name paths and expected types, never echo long values.
function M.validate(schema, value)
    local out = {}
    validate(schema, value, "$", out, 0)
    if #out == 0 then return true end
    for i = #out, MAX_ERRORS + 1, -1 do out[i] = nil end
    return false, out
end

return M
