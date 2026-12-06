-- sdk/agents/log.lua: per-seat, redacted agent log (issue #5, audit D14).
--
--   local agent_log = require("sdk.agents.log")
--   local log = agent_log.new({ max_per_seat = 200, sink = agent_log.color_sink(color_of_seat) })
--   log:record("Red", "timeout", { decision_id = "d3", attempt = 2 })
--   log:entries("Red")   -- copies, oldest first
--
-- Entries hold only metadata from a fixed field list (decision and request
-- ids, attempt numbers, error classes, revisions, short reason codes). Prompt
-- text, observations, model output and validation feedback are never logged,
-- so private game data cannot reach a log by construction. String fields are
-- additionally redacted (keys, bearer tokens) and truncated.
--
-- Output to TTS is optional and goes through a sink. Per audit D14, private or
-- seat-related lines go only to `printToColor` (the seat's player) or to the
-- host via `print` (host chat, UI-8); never `log()` or `printToAll`, which
-- may be public (UI-9).

local redact = require("sdk.security.redact")

local M = {}

M.FIELDS = {
    "decision_id", "request_id", "attempt", "class", "reason", "revision",
    "expected_revision", "epoch", "source", "latency_ms", "kind",
}
local FIELD_SET = {}
for _, f in ipairs(M.FIELDS) do FIELD_SET[f] = true end

local MAX_FIELD = 80

local Log = {}
Log.__index = Log

--- New log. options: max_per_seat (default 200), sink(entry, line) (optional),
-- clock() (seconds, optional), secrets (list of strings to redact, optional).
function M.new(options)
    options = options or {}
    return setmetatable({
        max_per_seat = options.max_per_seat or 200,
        sink = options.sink,
        clock = options.clock,
        secrets = options.secrets,
        seats = {},
        seq = 0,
    }, Log)
end

local function scalar(value, secrets)
    local t = type(value)
    if t == "number" or t == "boolean" then return value end
    if t == "string" then return redact.text(value, secrets, MAX_FIELD) end
    return nil -- tables, functions: dropped
end

--- Record `event` for `seat`. Fields outside M.FIELDS are dropped.
function Log:record(seat, event, fields)
    seat = redact.text(seat or "-", self.secrets, 32)
    self.seq = self.seq + 1
    local entry = { seq = self.seq, seat = seat, event = redact.text(event, self.secrets, 40) }
    if self.clock then entry.t = self.clock() end
    for k, v in pairs(fields or {}) do
        if FIELD_SET[k] then entry[k] = scalar(v, self.secrets) end
    end
    local list = self.seats[seat]
    if not list then
        list = {}
        self.seats[seat] = list
    end
    list[#list + 1] = entry
    while #list > self.max_per_seat do table.remove(list, 1) end
    if self.sink then pcall(self.sink, entry, M.format(entry)) end
    return entry
end

local function copy(entry)
    local out = {}
    for k, v in pairs(entry) do out[k] = v end
    return out
end

--- Copies of the entries for `seat`, oldest first (empty if none).
function Log:entries(seat)
    local out = {}
    for i, e in ipairs(self.seats[seat] or {}) do out[i] = copy(e) end
    return out
end

--- Every entry of every seat, in record order.
function Log:all()
    local out = {}
    for _, list in pairs(self.seats) do
        for _, e in ipairs(list) do out[#out + 1] = copy(e) end
    end
    table.sort(out, function(a, b) return a.seq < b.seq end)
    return out
end

--- One-line text form: "[MeepleMesh][Red] timeout decision_id=d3 attempt=2".
function M.format(entry)
    local parts = { "[MeepleMesh][" .. tostring(entry.seat) .. "] " .. tostring(entry.event) }
    for _, f in ipairs(M.FIELDS) do
        if entry[f] ~= nil then parts[#parts + 1] = f .. "=" .. tostring(entry[f]) end
    end
    return table.concat(parts, " ")
end

--- Sink that sends each line privately to the seat's player with
-- printToColor (D14). `color_of(seat)` returns a TTS player color or nil
-- (nil = not shown). Unverified in TTS: what printToColor does for a color
-- with no seated player.
function M.color_sink(color_of)
    return function(entry, line)
        local color = color_of and color_of(entry.seat)
        local print_to_color = rawget(_G, "printToColor")
        if color and type(print_to_color) == "function" then print_to_color(line, color) end
    end
end

--- Sink that prints to the host's chat only (print, audit UI-8).
function M.host_sink()
    return function(_, line)
        local p = rawget(_G, "print")
        if type(p) == "function" then p(line) end
    end
end

return M
