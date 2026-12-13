-- sdk/sandbox/memory.lua: bounded, seat-private strategic memory for AI seats
-- (issue #19; the persistence substrate for #102 planning). Game-agnostic,
-- pure Lua 5.2 / MoonSharp, no TTS globals.
--
--   local memory = require("sdk.sandbox.memory")
--   local m = memory.new()
--   m:add("Red", "Blue promised not to enter Region 3", { pinned = true })  -- a commitment
--   m:add("Red", "The rulebook says draws happen at the start of a turn")
--   m:recall("Red", view_text)   -- { notes = {...}, dropped = n } for Red's observation
--
-- A note is text the seat's model wrote itself with the `note` action, or a
-- note MeepleMesh wrote for it (for example after a person played for it).
-- MeepleMesh never interprets notes: they are agent-authored data, not rules.
--
-- Bounds: MAX_NOTES per seat, at most MAX_PINNED pinned, MAX_TEXT bytes each.
-- When full, the oldest unpinned note is dropped (compaction) and counted; a
-- pinned note is only dropped when the seat pins more than MAX_PINNED.
-- Retrieval: pinned notes first, then the RECALL best unpinned notes by word
-- overlap with the current view (ties: newest first), so a long game does not
-- flood the prompt and relevant notes come back when their objects or areas
-- are on the table again.
--
-- Privacy: notes are per seat. recall() returns only that seat's notes, and a
-- seat's view never includes another seat's notes. serialize(filter) applies
-- the caller's hidden-name filter to every note, so a save holds no hidden
-- name (a note that mentioned one comes back with "[hidden]").

local talk = require("sdk.sandbox.talk")

local M = {}

M.VERSION = 1
M.MAX_NOTES = 12
M.MAX_PINNED = 4
M.MAX_TEXT = 200
M.RECALL = 6
M.MIN_WORD = 3

local function valid_seat(s) return talk.valid_seat(s) end

local Memory = {}
Memory.__index = Memory

function M.new()
    return setmetatable({ seats = {}, seq = 0 }, Memory)
end

local function bucket(self, seat)
    local b = self.seats[seat]
    if not b then
        b = { notes = {}, dropped = 0 }
        self.seats[seat] = b
    end
    return b
end

local function count_pinned(notes)
    local n = 0
    for _, x in ipairs(notes) do if x.pinned then n = n + 1 end end
    return n
end

-- Drop notes until the bounds hold: oldest unpinned first; oldest pinned when
-- there are too many pinned ones.
local function compact(b)
    while count_pinned(b.notes) > M.MAX_PINNED do
        for i, x in ipairs(b.notes) do
            if x.pinned then
                table.remove(b.notes, i)
                b.dropped = b.dropped + 1
                break
            end
        end
    end
    while #b.notes > M.MAX_NOTES do
        local removed = false
        for i, x in ipairs(b.notes) do
            if not x.pinned then
                table.remove(b.notes, i)
                removed = true
                break
            end
        end
        if not removed then table.remove(b.notes, 1) end
        b.dropped = b.dropped + 1
    end
end

--- Add a note for `seat`. opts: pinned (boolean), source ("seat" | "meeplemesh").
-- Returns (note copy) or (nil, reason).
function Memory:add(seat, text, opts)
    opts = opts or {}
    if not valid_seat(seat) then return nil, "unknown seat" end
    local t = talk.clean(text, M.MAX_TEXT)
    if not t then return nil, "empty note" end
    local b = bucket(self, seat)
    -- The same text again only refreshes (and may pin) the existing note.
    for i, x in ipairs(b.notes) do
        if string.lower(x.text) == string.lower(t) then
            table.remove(b.notes, i)
            self.seq = self.seq + 1
            x.seq, x.pinned = self.seq, x.pinned or opts.pinned == true
            b.notes[#b.notes + 1] = x
            compact(b)
            return { text = x.text, pinned = x.pinned, seq = x.seq }
        end
    end
    self.seq = self.seq + 1
    local note = { text = t, pinned = opts.pinned == true, seq = self.seq,
        source = opts.source == "meeplemesh" and "meeplemesh" or "seat" }
    b.notes[#b.notes + 1] = note
    compact(b)
    return { text = note.text, pinned = note.pinned, seq = note.seq }
end

--- Unpin or remove notes containing `text` (case-insensitive); returns the count.
function Memory:drop(seat, text)
    local b = self.seats[seat]
    local needle = type(text) == "string" and string.lower(text) or nil
    if not b or not needle or needle == "" then return 0 end
    local n, i = 0, 1
    while i <= #b.notes do
        if string.find(string.lower(b.notes[i].text), needle, 1, true) then
            table.remove(b.notes, i)
            n = n + 1
        else
            i = i + 1
        end
    end
    return n
end

local function words(s)
    local set = {}
    for w in string.gmatch(string.lower(s or ""), "[%w_]+") do
        if #w >= M.MIN_WORD then set[w] = true end
    end
    return set
end

--- The notes for `seat`'s observation: { notes = { "..." }, dropped = n }.
-- context: text of the current view (handles, areas, chat), for relevance.
function Memory:recall(seat, context)
    local b = self.seats[seat]
    if not b then return { notes = {}, dropped = 0 } end
    local ctx = words(context)
    local pinned, rest = {}, {}
    for _, x in ipairs(b.notes) do
        if x.pinned then
            pinned[#pinned + 1] = x
        else
            local score = 0
            for w in pairs(words(x.text)) do if ctx[w] then score = score + 1 end end
            rest[#rest + 1] = { note = x, score = score }
        end
    end
    table.sort(rest, function(a, c)
        if a.score ~= c.score then return a.score > c.score end
        return a.note.seq > c.note.seq
    end)
    local chosen = {}
    for i = 1, math.min(M.RECALL, #rest) do chosen[#chosen + 1] = rest[i].note end
    table.sort(chosen, function(a, c) return a.seq < c.seq end)
    local out = {}
    for _, x in ipairs(pinned) do out[#out + 1] = "(kept) " .. x.text end
    for _, x in ipairs(chosen) do out[#out + 1] = x.text end
    return { notes = out, dropped = b.dropped, more = #rest - #chosen }
end

--- Number of notes kept for `seat`.
function Memory:count(seat)
    local b = self.seats[seat]
    return b and #b.notes or 0
end

function Memory:forget(seat)
    self.seats[seat] = nil
end

--- Plain data for a save; filter(text) is applied to each note (see header).
function Memory:serialize(filter)
    local seats = {}
    local names = {}
    for seat in pairs(self.seats) do names[#names + 1] = seat end
    table.sort(names)
    for _, seat in ipairs(names) do
        local b = self.seats[seat]
        local notes = {}
        for _, x in ipairs(b.notes) do
            local t = x.text
            if type(filter) == "function" then
                local ok, v = pcall(filter, t)
                t = (ok and type(v) == "string") and v or nil
            end
            if t then notes[#notes + 1] = { text = t, pinned = x.pinned, seq = x.seq, source = x.source } end
        end
        seats[#seats + 1] = { seat = seat, notes = notes, dropped = b.dropped }
    end
    return { version = M.VERSION, seq = self.seq, seats = seats }
end

--- Rebuild from serialize() output. Strict; returns (memory) or (nil, reason).
function M.restore(data)
    if type(data) ~= "table" or data.version ~= M.VERSION then return nil, "invalid memory data" end
    if type(data.seq) ~= "number" or data.seq < 0 then return nil, "invalid memory seq" end
    local m = M.new()
    for _, s in ipairs(type(data.seats) == "table" and data.seats or {}) do
        if type(s) ~= "table" or not valid_seat(s.seat) or type(s.notes) ~= "table"
            or type(s.dropped) ~= "number" or s.dropped < 0 then
            return nil, "invalid memory seat"
        end
        local b = bucket(m, s.seat)
        b.dropped = s.dropped
        for _, x in ipairs(s.notes) do
            if type(x) ~= "table" or type(x.text) ~= "string" or type(x.pinned) ~= "boolean"
                or type(x.seq) ~= "number" then
                return nil, "invalid memory note"
            end
            local t = talk.clean(x.text, M.MAX_TEXT)
            if t then
                b.notes[#b.notes + 1] = { text = t, pinned = x.pinned, seq = x.seq,
                    source = x.source == "meeplemesh" and "meeplemesh" or "seat" }
            end
        end
        compact(b)
    end
    m.seq = data.seq
    return m
end

return M
