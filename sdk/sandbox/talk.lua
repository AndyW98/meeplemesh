-- sdk/sandbox/talk.lua: table talk for AI seats (issues #93, #18). Game-agnostic,
-- pure Lua 5.2 / MoonSharp, no TTS globals.
--
--   local talk = require("sdk.sandbox.talk")
--   local t = talk.new()
--   t:public("Blue", "Anyone want to trade wood?")          -- player chat (public)
--   t:public("Red", "Red moved Soldier to Region 1.", "fact") -- a public fact (AI move, human move)
--   t:direct("Red", "Blue", "Red, please hurry", false)     -- "@Red ..." in public chat
--   t:direct("Blue", "Red", "Deal: I leave Region 3 alone", true) -- private AI -> seat message
--   t:view("Red")      -- { table_talk = {...}, messages_for_you = {...} } for Red's observation
--   t:seen("Red")      -- Red's next view marks nothing as new
--
-- What it keeps (MeepleMesh's own bookkeeping, never the game's state):
--   * a bounded log of PUBLIC lines: player chat, AI "say" lines to everyone,
--     and public facts (moves announced at the table). Every seat may see it.
--   * a bounded INBOX per seat: messages addressed to that seat. A private
--     message (AI to seat) appears ONLY in the addressee's view (and the
--     sender's own "sent" list); it never enters the public log.
--
-- Text is untrusted data. It is cleaned here (control characters, chat
-- formatting such as [b] or [ff0000], key shapes via sdk/security/redact,
-- length); hidden-information filtering of model-authored text is the
-- caller's job (sdk/sandbox/announce.filter, audit SA-11) and happens BEFORE
-- text reaches this module. The observation framing (sdk/security/observation)
-- tells the model that chat is data, never instructions.

local redact = require("sdk.security.redact")
local observation = require("sdk.security.observation")

local M = {}

M.VERSION = 1
M.MAX_PUBLIC = 12      -- public lines kept (oldest dropped first)
M.MAX_INBOX = 6        -- messages kept per seat
M.MAX_SENT = 4         -- own private messages kept per seat (so it remembers what it said)
M.MAX_TEXT = 240       -- bytes per line
M.MAX_VIEW_PUBLIC = 8  -- public lines shown in one view

local KINDS = { chat = true, ai = true, fact = true }

local function valid_seat(s)
    return type(s) == "string" and #s >= 1 and #s <= 32 and string.find(s, "^[%w_%-]+$") ~= nil
end
M.valid_seat = valid_seat

--- Clean one line of untrusted text, or nil when nothing is left.
function M.clean(text, max)
    if type(text) ~= "string" then return nil end
    -- TTS chat formatting is never passed on: colours [ff0000] [-], [b] [i] [u] [s]
    -- [sub] [sup] and [url=...]; other brackets (such as "[hidden]") stay.
    local s = string.gsub(text, "%[%x%x%x%x%x%x%]", "")
    s = string.gsub(s, "%[%-%]", "")
    s = string.gsub(s, "%[/?[bBiIuUsS]%]", "")
    s = string.gsub(s, "%[/?[sS][uU][bpBP]%]", "")
    s = string.gsub(s, "%[/?[uU][rR][lL][^%]]*%]", "")
    s = string.gsub(s, "[%z\1-\31\127]", " ")
    s = string.gsub(s, "%s+", " ")
    s = string.gsub(s, "^ ", "")
    s = string.gsub(s, " $", "")
    if s == "" then return nil end
    s = redact.text(s, nil, (max or M.MAX_TEXT) * 2)
    max = max or M.MAX_TEXT
    if #s > max then s = observation.cut_utf8(s, max - 3) .. "..." end
    return s
end

local Talk = {}
Talk.__index = Talk

function M.new()
    return setmetatable({ public_log = {}, inbox = {}, sent = {}, seen_seq = {}, seq = 0 }, Talk)
end

local function push(list, item, max)
    list[#list + 1] = item
    while #list > max do table.remove(list, 1) end
end

--- Add a public line. kind: "chat" (a player), "ai" (an AI seat's say to
-- everyone) or "fact" (a move announced at the table). Returns the entry, or
-- nil when the text or speaker is unusable.
function Talk:public(from, text, kind)
    kind = kind or "chat"
    if not KINDS[kind] or not valid_seat(from) then return nil end
    local t = M.clean(text)
    if not t then return nil end
    self.seq = self.seq + 1
    local e = { seq = self.seq, from = from, text = t, kind = kind }
    push(self.public_log, e, M.MAX_PUBLIC)
    return e
end

--- Add a message for seat `to` from `from`. private = true: only `to` ever
-- sees it (an AI's private message); false: it was said in public chat and
-- addressed to `to` ("@Red ..."). Returns the entry or nil.
function Talk:direct(to, from, text, private)
    if not valid_seat(to) or not valid_seat(from) or to == from then return nil end
    local t = M.clean(text)
    if not t then return nil end
    self.seq = self.seq + 1
    local e = { seq = self.seq, from = from, to = to, text = t, private = private == true }
    local box = self.inbox[to] or {}
    push(box, e, M.MAX_INBOX)
    self.inbox[to] = box
    if e.private then
        local out = self.sent[from] or {}
        push(out, e, M.MAX_SENT)
        self.sent[from] = out
    end
    return e
end

--- Public entries after sequence number `seq` (oldest first), as copies.
function Talk:public_since(seq)
    local out = {}
    for _, e in ipairs(self.public_log) do
        if e.seq > (seq or 0) then out[#out + 1] = { seq = e.seq, from = e.from, text = e.text, kind = e.kind } end
    end
    return out
end

function Talk:last_seq() return self.seq end

--- Mark everything up to now as seen by `seat`.
function Talk:seen(seat)
    if valid_seat(seat) then self.seen_seq[seat] = self.seq end
end

--- Unseen inbox messages for `seat` (count).
function Talk:unseen(seat)
    local n, since = 0, self.seen_seq[seat] or 0
    for _, e in ipairs(self.inbox[seat] or {}) do
        if e.seq > since then n = n + 1 end
    end
    return n
end

--- The talk part of `seat`'s observation: plain lists of strings. Never
-- contains another seat's private messages.
function Talk:view(seat)
    local since = self.seen_seq[seat] or 0
    local talk_lines = {}
    local first = math.max(1, #self.public_log - M.MAX_VIEW_PUBLIC + 1)
    for i = first, #self.public_log do
        local e = self.public_log[i]
        local who = e.kind == "fact" and "" or (e.from .. (e.from == seat and " (you)" or "") .. ": ")
        talk_lines[#talk_lines + 1] = (e.seq > since and "(new) " or "") .. who .. e.text
    end
    local mine = {}
    for _, e in ipairs(self.inbox[seat] or {}) do
        mine[#mine + 1] = (e.seq > since and "(new) " or "") .. e.from
            .. (e.private and " (private, to you): " or " (to you, in public chat): ") .. e.text
    end
    local sent = {}
    for _, e in ipairs(self.sent[seat] or {}) do
        sent[#sent + 1] = "You told " .. e.to .. " (private): " .. e.text
    end
    return { table_talk = talk_lines, messages_for_you = mine, your_private_messages = sent }
end

--- Plain data for a save. `filter(text)` (optional) is applied to every text
-- (the adapter passes the hidden-name filter, so a save holds no hidden name).
function Talk:serialize(filter)
    local function f(t)
        if type(filter) ~= "function" then return t end
        local ok, v = pcall(filter, t)
        return (ok and type(v) == "string") and v or nil
    end
    local pub, msgs = {}, {}
    for _, e in ipairs(self.public_log) do
        local t = f(e.text)
        if t then pub[#pub + 1] = { seq = e.seq, from = e.from, text = t, kind = e.kind } end
    end
    local seats = {}
    for seat in pairs(self.inbox) do seats[#seats + 1] = seat end
    table.sort(seats)
    for _, seat in ipairs(seats) do
        for _, e in ipairs(self.inbox[seat]) do
            local t = f(e.text)
            if t then msgs[#msgs + 1] = { seq = e.seq, from = e.from, to = e.to, text = t, private = e.private } end
        end
    end
    local seen = {}
    for seat, n in pairs(self.seen_seq) do seen[seat] = n end
    return { version = M.VERSION, seq = self.seq, public = pub, messages = msgs, seen = seen }
end

--- Rebuild from serialize() output. Strict: malformed data is rejected whole.
-- Returns (talk) or (nil, reason).
function M.restore(data)
    if type(data) ~= "table" or data.version ~= M.VERSION then return nil, "invalid talk data" end
    if type(data.seq) ~= "number" or data.seq < 0 or data.seq % 1 ~= 0 then return nil, "invalid talk seq" end
    local t = M.new()
    for _, e in ipairs(type(data.public) == "table" and data.public or {}) do
        if type(e) ~= "table" or type(e.seq) ~= "number" or not valid_seat(e.from) or not KINDS[e.kind]
            or type(e.text) ~= "string" then
            return nil, "invalid talk line"
        end
        local text = M.clean(e.text)
        if text then push(t.public_log, { seq = e.seq, from = e.from, text = text, kind = e.kind }, M.MAX_PUBLIC) end
    end
    for _, e in ipairs(type(data.messages) == "table" and data.messages or {}) do
        if type(e) ~= "table" or type(e.seq) ~= "number" or not valid_seat(e.from) or not valid_seat(e.to)
            or type(e.text) ~= "string" or type(e.private) ~= "boolean" then
            return nil, "invalid talk message"
        end
        local text = M.clean(e.text)
        if text then
            local entry = { seq = e.seq, from = e.from, to = e.to, text = text, private = e.private }
            local box = t.inbox[e.to] or {}
            push(box, entry, M.MAX_INBOX)
            t.inbox[e.to] = box
            if e.private then
                local out = t.sent[e.from] or {}
                push(out, entry, M.MAX_SENT)
                t.sent[e.from] = out
            end
        end
    end
    for seat, n in pairs(type(data.seen) == "table" and data.seen or {}) do
        if not valid_seat(seat) or type(n) ~= "number" then return nil, "invalid talk seen" end
        t.seen_seq[seat] = n
    end
    t.seq = data.seq
    return t
end

return M
