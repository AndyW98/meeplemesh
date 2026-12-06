-- sdk/state/eventlog.lua: the bounded, redacted event log of the canonical
-- state (issue #6).
--
--   local eventlog = require("sdk.state.eventlog")
--   local log = eventlog.new({ max_entries = 500, secrets = host_secrets })
--   log:append("transaction", { actor = "Red", revision = 12, changes = 2 })
--   log:entries()          -- copies, oldest first
--   log:serialize()        -- bounded tail for snapshots/onSave
--   log2 = assert(eventlog.restore(saved))
--
-- Privacy by construction (docs/ARCHITECTURE.md "Security and limits"):
--   * Entries hold scalars only (string/number/boolean); tables, functions
--     and userdata are dropped, so no entity data or hand can ride along.
--   * Every string (event type and field values) is redacted through
--     sdk/security/redact.lua (explicit secret list, key shapes, bearer
--     tokens, control characters) and truncated.
--   * The log is bounded: oldest entries are dropped past max_entries, and
--     serialize() keeps only the most recent tail (max_saved), so a save
--     can never grow without limit (audit D3: keep the onSave payload small).
--
-- The log records METADATA about committed transactions (who, what kind,
-- which revision, how many changes) - never full state and never private
-- game data the adapter did not explicitly pass as a bounded scalar.

local redact = require("sdk.security.redact")

local M = {}

M.DEFAULT_MAX_ENTRIES = 500
M.MAX_ENTRIES_CAP = 10000
M.DEFAULT_MAX_SAVED = 100
M.MAX_FIELDS = 16
M.MAX_EVENT_TYPE = 64
M.MAX_FIELD_NAME = 40
M.MAX_FIELD_TEXT = 120

local function valid_name(name)
    return type(name) == "string" and name ~= "" and #name <= M.MAX_FIELD_NAME
        and string.find(name, "^[%w_]+$") ~= nil
end

local function valid_count(value, cap)
    return type(value) == "number" and value == math.floor(value) and value >= 0 and value <= cap
end

--- Sanitize one field value. Returns the sanitized value or nil to drop it.
local function scalar(value, secrets)
    local t = type(value)
    if t == "number" then
        if value ~= value or value == math.huge or value == -math.huge then return nil end
        return value
    end
    if t == "boolean" then return value end
    if t == "string" then return redact.text(value, secrets, M.MAX_FIELD_TEXT) end
    return nil -- tables, functions, userdata: dropped, never stored
end

--- Sanitize a field table. Returns a new table with at most M.MAX_FIELDS
-- conforming scalar entries; anything else is dropped.
local function sanitize_fields(fields, secrets)
    local out = {}
    local n = 0
    if type(fields) ~= "table" then return out end
    for k, v in pairs(fields) do
        if n >= M.MAX_FIELDS then break end
        if valid_name(k) then
            local cleaned = scalar(v, secrets)
            if cleaned ~= nil then
                out[k] = cleaned
                n = n + 1
            end
        end
    end
    return out
end

local Log = {}
Log.__index = Log

--- New event log. options: max_entries (default 500, cap 10000), max_saved
-- (default 100, for serialize), secrets (list of strings to redact),
-- clock() (seconds; entries get t when provided - pass a fake clock in
-- tests). Returns the log or raises on a programming error.
function M.new(options)
    options = options or {}
    local max_entries = options.max_entries or M.DEFAULT_MAX_ENTRIES
    if not valid_count(max_entries, M.MAX_ENTRIES_CAP) or max_entries < 1 then
        error("max_entries must be an integer 1.." .. M.MAX_ENTRIES_CAP, 2)
    end
    -- An explicit max_saved must fit; the default is clamped to the bound.
    local max_saved = options.max_saved or math.min(M.DEFAULT_MAX_SAVED, max_entries)
    if not valid_count(max_saved, max_entries) then
        error("max_saved must be an integer 0..max_entries", 2)
    end
    return setmetatable({
        max_entries = max_entries,
        max_saved = max_saved,
        secrets = options.secrets,
        clock = options.clock,
        items = {},
        seq = 0,
    }, Log)
end

--- Append one event. Returns the stored entry. `fields` keeps at most
-- M.MAX_FIELDS conforming scalars (everything else is dropped, see above).
function Log:append(event_type, fields)
    if type(event_type) ~= "string" or event_type == "" then
        error("event type must be a non-empty string", 2)
    end
    event_type = redact.text(event_type, self.secrets, M.MAX_EVENT_TYPE)
    self.seq = self.seq + 1
    local entry = { seq = self.seq, type = event_type }
    if self.clock then entry.t = self.clock() end
    for k, v in pairs(sanitize_fields(fields, self.secrets)) do entry[k] = v end
    self.items[#self.items + 1] = entry
    while #self.items > self.max_entries do table.remove(self.items, 1) end
    return entry
end

local function copy(entry)
    local out = {}
    for k, v in pairs(entry) do out[k] = v end
    return out
end

--- Copies of every kept entry, oldest first (empty list when nothing was
-- logged or everything was trimmed).
function Log:entries()
    local out = {}
    for i, e in ipairs(self.items) do out[i] = copy(e) end
    return out
end

--- Copies of the n most recent entries, oldest first (n <= 0 -> empty).
function Log:last(n)
    if type(n) ~= "number" or n <= 0 then return {} end
    local out = {}
    local first = math.max(1, #self.items - math.floor(n) + 1)
    for i = first, #self.items do out[#out + 1] = copy(self.items[i]) end
    return out
end

function Log:count()
    return #self.items
end

function Log:clear()
    self.items = {}
end

--- Bounded snapshot: the most recent max_saved entries plus the sequence
-- number, so a restored log continues numbering and reports how much
-- history was dropped (`truncated`).
function Log:serialize()
    local first = math.max(1, #self.items - self.max_saved + 1)
    local out = {}
    for i = first, #self.items do out[#out + 1] = copy(self.items[i]) end
    return { version = 1, seq = self.seq, truncated = first > 1, entries = out }
end

--- Rebuild from serialize() output. Returns (log) or (nil, reason).
-- options is optional and takes M.new's runtime keys (max_entries, secrets,
-- clock); they are never stored in the snapshot, so callers must pass them
-- again here to re-apply them. Entries are re-sanitized through the same
-- rules as append(), so a corrupted or hand-edited save cannot smuggle
-- unbounded data back in.
function M.restore(data, options)
    if type(data) ~= "table" or data.version ~= 1 or type(data.entries) ~= "table" then
        return nil, "invalid event log data"
    end
    if not valid_count(data.seq, math.huge) then return nil, "invalid event log data" end
    options = options or {}
    local log = M.new({
        max_entries = options.max_entries or M.DEFAULT_MAX_ENTRIES,
        secrets = options.secrets,
        clock = options.clock,
    })
    for _, item in ipairs(data.entries) do
        if type(item) ~= "table" or type(item.type) ~= "string" then
            return nil, "invalid event log data"
        end
        -- Keep only the payload fields; type/seq/t are managed here so they
        -- cannot re-enter as unredacted fields (append() redacts item.type).
        local fields = {}
        for k, v in pairs(item) do
            if k ~= "type" and k ~= "seq" and k ~= "t" then fields[k] = v end
        end
        local entry = log:append(item.type, fields)
        if valid_count(item.t, math.huge) then entry.t = item.t end
        if valid_count(item.seq, math.huge) then entry.seq = item.seq end
        log.seq = math.max(log.seq, valid_count(item.seq, math.huge) and item.seq or 0)
    end
    return log
end

return M
