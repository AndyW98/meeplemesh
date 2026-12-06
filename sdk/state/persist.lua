-- sdk/state/persist.lua: the save-file envelope for Global script_state (issue #8).
--
--   local persist = require("sdk.state.persist")
--   local text, report = persist.encode(sections, { encode = JSON.encode, secrets = keys })
--   local sections, report = persist.decode(text, { decode = JSON.decode })
--
-- Builds and reads the single Global `script_state` string. Sections are named
-- plain tables (host_config, connector, later state/board/queue snapshots),
-- stored in one envelope:
--   { format = "meeplemesh", version = 1, sections = { <name> = <plain data> } }.
--
-- Before anything is written, EVERY string inside a section - table keys AND
-- values, recursively - is scanned for secrets (audit D12: secrets are
-- memory-only). A section holding one is DROPPED, never written, and the
-- offending string never reaches the report or any reason. A byte budget
-- (options.max_bytes, default DEFAULT_MAX_BYTES) protects the undocumented
-- script_state limit (audit SP-5, decision D3): oversized text drops the
-- sections listed in options.drop_order, in order, until it fits; with nothing
-- left to drop the save fails with "too large" instead of overflowing an
-- unknown limit. onSave runs on every rewind checkpoint (~10 s, audit SP-3),
-- so the scan and the size loop stay bounded, small, host-only work.
--
-- Saves written by the earlier format (JSON.encode({ host_config = ...,
-- connector = ... }), no envelope - mod/global.lua) still load: decode()
-- recognises them and reports legacy = true. A save with a version newer than
-- M.VERSION reports "newer save version" so the caller never overwrites it
-- blindly; nil/"" script_state is a fresh game (audit SP-4).
--
-- The JSON encoder/decoder are injected (TTS passes JSON.encode / JSON.decode)
-- so this module is pure and testable. Pure Lua 5.2 / MoonSharp safe: only
-- string/table/math, pairs/ipairs, type/tostring/error/pcall/assert.

local observation = require("sdk.security.observation")
local errors = require("sdk.providers.errors")

local M = {}

M.FORMAT = "meeplemesh"
M.VERSION = 1
M.DEFAULT_MAX_BYTES = 60000
M.MAX_BYTES_CAP = 1048576

local function valid_name(name)
    return type(name) == "string" and #name >= 1 and #name <= 32
        and string.find(name, "^[%w_]+$") ~= nil
end

-- True if `s` matches a listed secret (errors.redact removes it) or the
-- caller's extra detector says so. A detector that raises counts as "not a
-- secret"; the secret string itself is never returned or stored anywhere.
local function contains_secret(s, secrets, is_secret)
    if errors.redact(s, secrets) ~= s then return true end
    if type(is_secret) == "function" then
        local ok, hit = pcall(is_secret, s)
        if ok and hit then return true end
    end
    return false
end

-- Recursively scan a plain copy (no cycles, bounded depth: it came from
-- observation.plain_copy) for secrets in every string, keys included.
local function copy_has_secret(value, secrets, is_secret)
    local t = type(value)
    if t == "string" then return contains_secret(value, secrets, is_secret) end
    if t ~= "table" then return false end
    for k, v in pairs(value) do
        if type(k) == "string" and contains_secret(k, secrets, is_secret) then
            return true
        end
        if copy_has_secret(v, secrets, is_secret) then return true end
    end
    return false
end

--- Build the script_state text. sections maps section names to plain data;
-- options: encode (REQUIRED table -> string), decode-free; secrets (list of
-- strings), is_secret (function(string) -> boolean), max_bytes (integer
-- 1..MAX_BYTES_CAP, default DEFAULT_MAX_BYTES), drop_order (section names
-- dropped, in order, when the text is too large). Returns (text, report) or
-- (nil, reason, report); report = { bytes, kept, dropped = { [name] = reason } }.
function M.encode(sections, options)
    options = options or {}
    if type(options.encode) ~= "function" then return nil, "encode must be a function" end
    local max_bytes = options.max_bytes or M.DEFAULT_MAX_BYTES
    if type(max_bytes) ~= "number" or max_bytes ~= math.floor(max_bytes)
        or max_bytes < 1 or max_bytes > M.MAX_BYTES_CAP then
        return nil, "bad max_bytes"
    end
    if type(sections) ~= "table" then return nil, "sections must be a table" end

    local report = { kept = {}, dropped = {} }
    local names = {}
    for name in pairs(sections) do names[#names + 1] = name end
    table.sort(names, function(a, b) return tostring(a) < tostring(b) end)

    local kept, kept_set = {}, {}
    for _, name in ipairs(names) do
        local value = sections[name]
        if value ~= nil then -- nil/absent values are simply skipped
            if not valid_name(name) then
                report.dropped[name] = "bad name"
            else
                local copy, err = observation.plain_copy(value)
                if err then
                    report.dropped[name] = "invalid"
                elseif copy_has_secret(copy, options.secrets, options.is_secret) then
                    report.dropped[name] = "secret"
                else
                    kept[name] = copy
                    kept_set[name] = true
                    report.kept[#report.kept + 1] = name
                end
            end
        end
    end

    local function build_text()
        local ok, text = pcall(options.encode, {
            format = M.FORMAT,
            version = M.VERSION,
            sections = kept,
        })
        if ok and type(text) == "string" then return text end
        return nil
    end

    local text = build_text()
    if not text then return nil, "encode failed", report end

    while #text > max_bytes do
        local candidate
        for _, name in ipairs(options.drop_order or {}) do
            if kept_set[name] then
                candidate = name
                break
            end
        end
        if not candidate then return nil, "too large", report end
        kept[candidate] = nil
        kept_set[candidate] = nil
        for i, kept_name in ipairs(report.kept) do
            if kept_name == candidate then
                table.remove(report.kept, i)
                break
            end
        end
        report.dropped[candidate] = "size"
        local rebuilt = build_text()
        if not rebuilt then return nil, "encode failed", report end
        text = rebuilt
    end

    report.bytes = #text
    return text, report
end

--- Read the script_state text. options.decode (REQUIRED string -> table) is
-- injected. nil/"" text is a fresh game: ({}, { fresh = true }). Envelope
-- saves return only entries with valid names and table values; the earlier
-- format loads as { host_config, connector } with { legacy = true }.
-- Returns (sections, report) or (nil, reason).
function M.decode(text, options)
    options = options or {}
    if type(options.decode) ~= "function" then return nil, "decode must be a function" end
    if text == nil or text == "" then return {}, { fresh = true } end
    if type(text) ~= "string" then return nil, "corrupt save" end

    local ok, data = pcall(options.decode, text)
    if not ok or type(data) ~= "table" then return nil, "corrupt save" end

    if data.format == M.FORMAT then
        local version = data.version
        if type(version) ~= "number" or version ~= math.floor(version) or version < 1 then
            return nil, "corrupt save"
        end
        if version > M.VERSION then return nil, "newer save version" end
        if type(data.sections) ~= "table" then return nil, "corrupt save" end
        local sections = {}
        for name, value in pairs(data.sections) do
            if valid_name(name) and type(value) == "table" then sections[name] = value end
        end
        return sections, { version = version }
    end

    -- The earlier save format (mod/global.lua): no envelope, just the two
    -- settings tables. Anything else is not ours to read.
    if data.format == nil and (type(data.host_config) == "table" or type(data.connector) == "table") then
        return {
            host_config = type(data.host_config) == "table" and data.host_config or nil,
            connector = type(data.connector) == "table" and data.connector or nil,
        }, { legacy = true }
    end

    return nil, "unrecognized save"
end

return M
