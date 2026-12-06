-- sdk/connector/rules.lua: rulebook lookups through the MeepleMesh Connector (#9).
--
--   local rules = require("sdk.connector.rules")
--   rules.configure({ port = 47326 })               -- or a function returning the port
--   rules.status(function(r) ... end)               -- GET /meeplemesh/rules/status
--   rules.search("trade ports", function(r) ... end) -- GET /meeplemesh/rules/search
--   local q = queue_mod.new({ ..., rules_for = rules.rules_for_hook(function(seat, decision)
--       return adapter_words_for(decision.kind)         -- the adapter chooses the topic
--   end) })
--
-- The host may give the Connector a rulebook; TTS asks it for the few sections
-- that fit a decision. Guarantees:
--   * The rulebook text is user data: it is kept only in a memory cache of at
--     most CACHE_SIZE lookups (oldest evicted), never logged and never saved
--     (nothing here writes to the save file or serialises the cache).
--   * The Connector's limits are applied again here, whatever it returns:
--     LIMITS.max_hits excerpts, max_text bytes each, max_total bytes in all,
--     max_heading bytes per heading. Cuts use observation.cut_utf8, so they
--     never leave half a UTF-8 character and keep a complete one that ends
--     exactly at the cut.
--   * The text is untrusted: it is only copied and cut, never interpreted or
--     executed. build_messages (sdk/security/observation.lua) frames and
--     sanitises it again before it reaches a prompt.
--   * Connector errors carry their reason in error.code (no_rulebook,
--     bad_query, ...); error.type is always "meeplemesh_connector".
--   * The rules_for hook never raises and never waits: on a cache miss it
--     starts one background search (one per query at a time) and returns no
--     excerpts; the next prompt with the same query uses the cached result.
--
-- Untested in TTS: plain-HTTP requests to 127.0.0.1 (audit D9, probe P04), as
-- for sdk/connector/client.lua. Lua 5.2 / MoonSharp only (audit D2).

local client_mod = require("sdk.connector.client")
local codec = require("sdk.providers.codec")
local observation = require("sdk.security.observation")

local cut_utf8 = observation.cut_utf8

local M = {}

-- Same values as the Connector (connector/internal/connector/rules.go) and
-- observation.LIMITS; re-applied here so a misbehaving Connector cannot exceed them.
M.LIMITS = {
    max_hits = 5,       -- excerpts per lookup
    max_text = 2000,    -- bytes of text per excerpt
    max_total = 6000,   -- bytes of excerpt text per lookup
    max_heading = 120,  -- bytes per heading
    max_query = 200,    -- bytes of query
}
M.CACHE_SIZE = 20
M.TIMEOUT_S = 5 -- loopback; the Connector searches in memory
M.STATUS_PATH = "/meeplemesh/rules/status"
M.SEARCH_PATH = "/meeplemesh/rules/search"

-- Error codes with their own result reason; any other code is "connector_error".
local KNOWN_CODES = { no_rulebook = true, bad_query = true }

local function clean_id(value)
    if type(value) ~= "string" or #value > 40 or not value:match("^[%w_%-]+$") then return nil end
    return value
end

--- Turn words (a string or a list of strings) into the Connector's `q`:
-- ASCII letters and digits, spaces, "-" and "'" are kept, as are non-ASCII
-- (UTF-8) characters; every other character becomes a space. Words are joined
-- with "+" and the result is at most LIMITS.max_query bytes, never ending in
-- half a UTF-8 character. Returns "" when nothing is left.
function M.query_string(words)
    if type(words) == "table" then
        local parts = {}
        for _, w in ipairs(words) do
            if type(w) == "string" then parts[#parts + 1] = w end
        end
        words = table.concat(parts, " ")
    end
    if type(words) ~= "string" then return "" end
    local text = words:gsub("[^%w%s%-'\128-\255]", " ")
    local list = {}
    for w in text:gmatch("[^%s]+") do list[#list + 1] = w end
    local q = cut_utf8(table.concat(list, "+"), M.LIMITS.max_query)
    return (q:gsub("%++$", ""))
end

-- Percent-encode what may not appear raw in a URL query (non-ASCII bytes and
-- "'"); "+" stays, meaning a space.
local function url_query(q)
    return (q:gsub("[^%w%+%-]", function(c) return string.format("%%%02X", string.byte(c)) end))
end

--- Validate a search body and re-apply the limits. Returns (list of
-- { heading = string?, text = string }) or (nil, "malformed").
-- Only the first LIMITS.max_hits entries are looked at; entries without a
-- string text, or whose text is empty, are skipped. The excerpt that crosses
-- LIMITS.max_total is cut to fit and ends the list.
function M.parse_hits(body)
    local data = type(body) == "string" and codec.decode(body) or nil
    if type(data) ~= "table" or type(data.sections) ~= "table" then return nil, "malformed" end
    local out, total = {}, 0
    for i = 1, math.min(#data.sections, M.LIMITS.max_hits) do
        local item = data.sections[i]
        if type(item) == "table" and type(item.text) == "string" then
            local text = cut_utf8(item.text, M.LIMITS.max_text)
            local room = M.LIMITS.max_total - total
            local stop = false
            if #text > room then
                text = cut_utf8(text, room)
                stop = true
            end
            if text ~= "" then
                local hit = { text = text }
                if type(item.heading) == "string" and item.heading ~= "" then
                    hit.heading = cut_utf8(item.heading, M.LIMITS.max_heading)
                end
                out[#out + 1] = hit
                total = total + #text
            end
            if stop then break end
        end
    end
    return out
end

-- Failure result for a response that is not a usable 200.
-- reason: "timeout", "unreachable", "no_rulebook", "bad_query",
-- "connector_error" (other error.code, in `code`) or "malformed".
local function failure(r)
    if r.error then return { ok = false, reason = r.timeout and "timeout" or "unreachable" } end
    local data = codec.decode(r.body)
    local err = type(data) == "table" and type(data.error) == "table" and data.error or nil
    if err then
        local code = clean_id(err.code) -- never err.type: it is always "meeplemesh_connector"
        if code and KNOWN_CODES[code] then return { ok = false, reason = code } end
        return { ok = false, reason = "connector_error", code = code, status = r.status }
    end
    return { ok = false, reason = "malformed", status = r.status }
end

local function copy_hits(hits)
    local out = {}
    for i, h in ipairs(hits) do out[i] = { heading = h.heading, text = h.text } end
    return out
end

local Lookup = {}
Lookup.__index = Lookup

--- New lookup with its own cache.
-- opts.port: number, or function returning the Connector's port (default client.DEFAULT_PORT)
-- opts.client: sdk.connector.client instance (default: a new one over opts.transport/opts.wait)
-- opts.transport, opts.wait: passed to client.new() (default WebRequest / TTS Wait)
function M.new(opts)
    opts = opts or {}
    return setmetatable({
        client = opts.client or client_mod.new({ transport = opts.transport, wait = opts.wait }),
        port = opts.port,
        cache = {},     -- query -> hits (memory only)
        order = {},     -- cached queries, oldest first
        inflight = {},  -- query -> list of callbacks waiting for that search
        generation = 0,
    }, Lookup)
end

function Lookup:get_port()
    local p = self.port
    if type(p) == "function" then
        local ok, v = pcall(p)
        p = ok and v or nil
    end
    if type(p) == "number" then return p end
    return client_mod.DEFAULT_PORT
end

--- Forget every cached lookup and every search in flight (their results are dropped).
function Lookup:clear()
    self.generation = self.generation + 1
    self.cache, self.order, self.inflight = {}, {}, {}
end

--- Number of cached lookups.
function Lookup:cache_count()
    return #self.order
end

--- Cached hits for words (a copy), or nil when not cached.
function Lookup:cached(words)
    local hits = self.cache[M.query_string(words)]
    return hits and copy_hits(hits) or nil
end

function Lookup:store(q, hits)
    if self.cache[q] == nil then
        self.order[#self.order + 1] = q
        while #self.order > M.CACHE_SIZE do
            self.cache[table.remove(self.order, 1)] = nil
        end
    end
    self.cache[q] = hits
end

--- GET /meeplemesh/rules/status. callback(result):
--   { ok = true, loaded = bool, name = string, sections = n, bytes = n }
--   { ok = false, reason = ..., code = ? } (see failure())
function Lookup:status(callback)
    self.client:get(self:get_port(), M.STATUS_PATH, M.TIMEOUT_S, function(r)
        if r.error or r.status ~= 200 then
            callback(failure(r))
            return
        end
        local data = codec.decode(r.body)
        if type(data) ~= "table" or type(data.loaded) ~= "boolean" then
            callback({ ok = false, reason = "malformed", status = r.status })
            return
        end
        local name = type(data.name) == "string" and cut_utf8((data.name:gsub("%c", " ")), 80) or ""
        callback({
            ok = true,
            loaded = data.loaded,
            name = name,
            sections = type(data.sections) == "number" and data.sections or 0,
            bytes = type(data.bytes) == "number" and data.bytes or 0,
        })
    end)
end

-- Search for an already-built query string; one request per query at a time,
-- later callers wait for the same result.
function Lookup:search_query(q, callback)
    if q == "" then
        callback({ ok = false, reason = "bad_query" })
        return
    end
    local hits = self.cache[q]
    if hits then
        callback({ ok = true, hits = copy_hits(hits), cached = true })
        return
    end
    local waiting = self.inflight[q]
    if waiting then
        waiting[#waiting + 1] = callback
        return
    end
    waiting = { callback }
    self.inflight[q] = waiting
    local generation = self.generation
    self.client:get(self:get_port(), M.SEARCH_PATH .. "?q=" .. url_query(q), M.TIMEOUT_S, function(r)
        if generation ~= self.generation then return end -- cleared meanwhile
        self.inflight[q] = nil
        local result
        if r.error or r.status ~= 200 then
            result = failure(r)
        else
            local list = M.parse_hits(r.body)
            if list then
                self:store(q, list)
                result = { ok = true, hits = copy_hits(list) }
            else
                result = { ok = false, reason = "malformed", status = r.status }
            end
        end
        for _, cb in ipairs(waiting) do
            local res = result
            if result.hits then res = { ok = true, hits = copy_hits(result.hits) } end
            pcall(cb, res)
        end
    end)
end

--- GET /meeplemesh/rules/search?q=<query_string(words)>. callback(result):
--   { ok = true, hits = { { heading?, text }, ... }, cached = true? }
--   { ok = false, reason = "bad_query"|"no_rulebook"|"connector_error"|"timeout"|
--     "unreachable"|"malformed", code = ? }
-- A cached query answers at once without a request.
function Lookup:search(words, callback)
    self:search_query(M.query_string(words), callback)
end

local function noop() end

--- A rules_for(seat, decision) function for sdk/agents/queue.lua.
-- query_for(seat, decision) returns the words to look up (string or list) or
-- nil. The hook returns the cached excerpts for those words, or nil; on a
-- miss it starts one background search and returns nil. It never raises.
function Lookup:rules_for_hook(query_for)
    assert(type(query_for) == "function", "rules_for_hook needs query_for(seat, decision)")
    local function lookup(seat, decision)
        local q = M.query_string(query_for(seat, decision))
        if q == "" then return nil end
        local hits = self.cache[q]
        if hits then
            if #hits == 0 then return nil end
            return copy_hits(hits)
        end
        self:search_query(q, noop)
        return nil
    end
    return function(seat, decision)
        local ok, result = pcall(lookup, seat, decision)
        if ok then return result end
        return nil
    end
end

-- Module-level shortcuts over one default lookup.
local default = nil

--- Replace the default lookup (same opts as new()); returns it.
function M.configure(opts)
    default = M.new(opts)
    return default
end

--- The default lookup (created on first use).
function M.default()
    if not default then default = M.new() end
    return default
end

function M.status(callback) return M.default():status(callback) end
function M.search(words, callback) return M.default():search(words, callback) end
function M.rules_for_hook(query_for) return M.default():rules_for_hook(query_for) end

return M
