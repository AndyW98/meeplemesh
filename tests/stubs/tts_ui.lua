-- MOCK: Tabletop Simulator UI, Player and JSON stubs for unit tests. NOT the real TTS API.
--
-- Companion to tests/stubs/tts.lua (which stubs print/log/broadcast, Wait and
-- WebRequest). Tests that pass against these stubs are "mocked": they do not
-- show how TTS renders the panel, who can see it, or whether values sync.
--
-- Usage:
--   local tts = require("tts"); local tts_ui = require("tts_ui")
--   local env = tts.install(); local ui = tts_ui.install()
--   ui.calls, ui.attributes["id"].text, ui.values["id"], ui.players ...
--   tts_ui.uninstall(); tts.uninstall()
--
-- Imitates (audit IDs in docs/developer/tts-api-audit.md):
--   UI.setAttribute / UI.getAttribute / UI.setValue / UI.getValue: runtime UI
--     only (UI-6); records every call in order.
--   Player.getPlayers(): list of player instances {color, steam_name, host}
--     (Player instance docs). Tests edit ui.players.
--   JSON.encode / JSON.decode (LUA-11): a minimal encoder/decoder for tables
--     of strings, numbers, booleans and nested tables. Unlike TTS it sorts
--     object keys (deterministic tests); TTS key order is unspecified. It is
--     installed only if no JSON global exists yet (another stub may add one).

local userdata = require("tts").userdata -- UI, Player and players are userdata in TTS

local M = { MOCK = true }

local GLOBAL_NAMES = { "UI", "Player", "JSON" }
local saved = nil

---------------------------------------------------------------------------
-- Minimal JSON (MOCK)

local function encode_string(s)
    return '"' .. s:gsub('[%c"\\]', function(c)
        local map = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }
        return map[c] or string.format("\\u%04x", c:byte())
    end) .. '"'
end

local function encode(value)
    local t = type(value)
    if value == nil then return "null"
    elseif t == "boolean" then return tostring(value)
    elseif t == "number" then
        if value ~= value or value == math.huge or value == -math.huge then error("cannot encode " .. value) end
        if value == math.floor(value) then return string.format("%d", value) end
        return string.format("%.14g", value)
    elseif t == "string" then return encode_string(value)
    elseif t == "table" then
        local n = 0
        for _ in pairs(value) do n = n + 1 end
        if n > 0 and n == #value then
            local parts = {}
            for i = 1, n do parts[i] = encode(value[i]) end
            return "[" .. table.concat(parts, ",") .. "]"
        end
        local keys = {}
        for k in pairs(value) do
            if type(k) ~= "string" then error("cannot encode non-string key") end
            keys[#keys + 1] = k
        end
        table.sort(keys)
        local parts = {}
        for i, k in ipairs(keys) do parts[i] = encode_string(k) .. ":" .. encode(value[k]) end
        return "{" .. table.concat(parts, ",") .. "}"
    end
    error("cannot encode " .. t)
end

local function decode(text)
    local pos = 1
    local function ws() pos = text:find("[^ \t\r\n]", pos) or #text + 1 end
    local function fail(msg) error("JSON decode error at " .. pos .. ": " .. msg, 0) end
    local value
    local function str()
        local out = {}
        pos = pos + 1
        while true do
            local c = text:sub(pos, pos)
            if c == "" then fail("unterminated string") end
            if c == '"' then pos = pos + 1; break end
            if c == "\\" then
                local e = text:sub(pos + 1, pos + 1)
                local map = { n = "\n", r = "\r", t = "\t", ['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b", f = "\f" }
                if e == "u" then
                    out[#out + 1] = string.char(tonumber(text:sub(pos + 2, pos + 5), 16) % 256)
                    pos = pos + 6
                elseif map[e] then
                    out[#out + 1] = map[e]
                    pos = pos + 2
                else
                    fail("bad escape")
                end
            else
                out[#out + 1] = c
                pos = pos + 1
            end
        end
        return table.concat(out)
    end
    value = function()
        ws()
        local c = text:sub(pos, pos)
        if c == "{" then
            local obj = {}
            pos = pos + 1
            ws()
            if text:sub(pos, pos) == "}" then pos = pos + 1; return obj end
            while true do
                ws()
                if text:sub(pos, pos) ~= '"' then fail("expected key") end
                local k = str()
                ws()
                if text:sub(pos, pos) ~= ":" then fail("expected ':'") end
                pos = pos + 1
                obj[k] = value()
                ws()
                local d = text:sub(pos, pos)
                pos = pos + 1
                if d == "}" then return obj end
                if d ~= "," then fail("expected ',' or '}'") end
            end
        elseif c == "[" then
            local arr = {}
            pos = pos + 1
            ws()
            if text:sub(pos, pos) == "]" then pos = pos + 1; return arr end
            while true do
                arr[#arr + 1] = value()
                ws()
                local d = text:sub(pos, pos)
                pos = pos + 1
                if d == "]" then return arr end
                if d ~= "," then fail("expected ',' or ']'") end
            end
        elseif c == '"' then return str()
        elseif text:sub(pos, pos + 3) == "true" then pos = pos + 4; return true
        elseif text:sub(pos, pos + 4) == "false" then pos = pos + 5; return false
        elseif text:sub(pos, pos + 3) == "null" then pos = pos + 4; return nil
        end
        local num = text:match("^-?%d+%.?%d*[eE]?[-+]?%d*", pos)
        if not num or num == "" then fail("unexpected character") end
        pos = pos + #num
        return tonumber(num)
    end
    local result = value()
    ws()
    if pos <= #text then fail("trailing characters") end
    return result
end

M.json = { encode = encode, decode = decode }

---------------------------------------------------------------------------
-- UI and Player

local function new_ui(env)
    local ui = {}
    function ui.setAttribute(id, attr, value)
        env.calls[#env.calls + 1] = { fn = "setAttribute", id = id, attr = attr, value = value }
        env.attributes[id] = env.attributes[id] or {}
        env.attributes[id][attr] = value
        return true
    end
    function ui.getAttribute(id, attr)
        return env.attributes[id] and env.attributes[id][attr]
    end
    function ui.setValue(id, value)
        env.calls[#env.calls + 1] = { fn = "setValue", id = id, value = value }
        env.values[id] = value
        return true
    end
    function ui.getValue(id)
        return env.values[id]
    end
    return ui
end

--- A player instance (MOCK): color, steam_name, host. A userdata, as in TTS.
function M.player(color, steam_name, host)
    return userdata({ color = color, steam_name = steam_name or (color .. " player"), host = host == true })
end

--- Install UI, Player and (if absent) JSON into _G. Returns an env with
-- env.calls (UI calls in order), env.attributes, env.values, env.players.
function M.install()
    if not saved then
        saved = {}
        for _, name in ipairs(GLOBAL_NAMES) do saved[name] = { value = rawget(_G, name) } end
    end
    local env = { calls = {}, attributes = {}, values = {}, players = {} }
    _G.UI = userdata(new_ui(env))
    _G.Player = userdata({
        getPlayers = function()
            local copy = {}
            for i, p in ipairs(env.players) do copy[i] = p end
            return copy
        end,
    })
    if rawget(_G, "JSON") == nil then
        _G.JSON = M.json
    end
    return env
end

function M.uninstall()
    if not saved then return end
    for name, entry in pairs(saved) do rawset(_G, name, entry.value) end
    saved = nil
end

return M
