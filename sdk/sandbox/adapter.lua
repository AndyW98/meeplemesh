-- sdk/sandbox/adapter.lua: the generic-mode adapter (issues #14, #15, #16, #64).
--
--   local sandbox = require("sdk.sandbox.adapter")
--   local actions = require("sdk.sandbox.actions")
--   local adapter = assert(sandbox.new({
--       api = reader.live_api(),       -- or a fake table api in tests
--       exec = execute.live_exec(),    -- physical calls (#16); without it apply refuses
--       guard = guard,                 -- sdk/board/suppress, SHARED with sdk/board/reconcile
--       active_seat = "Red",           -- optional; or a function() -> seat; set_active_seat() later
--       private_areas = { ... },       -- optional, see sdk/sandbox/observe.lua (#61)
--       labels = { [guid] = "..." },   -- optional extra labels (#61)
--       allowed_buttons = { [guid] = true | "direct" | { [label or index] = true | "direct" } }
--                         or function(info) -> true | "direct" | false,   -- true = hand-off (#89)
--       on_announce = function(text, info) ... post text to chat ... end,
--       on_question = function(q) ... show the question to the host / players ... end,
--       event_log = state:log(),       -- optional sdk/state/eventlog: one entry per AI move
--       adjudicator = q,               -- optional sdk/board/adjudicate queue for objections
--       seats = { "White", "Red", ... }, -- optional: seats a private `say` may address (#18)
--       on_message = function(m) ... deliver a private say to a human / wake an AI seat ... end,
--   }))
--   queue_mod.new({ adapter = adapter, ... })
--   queue:add_seat("Red", { schema = actions.SCHEMA, system_prompt = actions.system_prompt(), ... })
--
-- Works with ANY existing TTS table and no game-specific code: observe(seat)
-- reads the live table (sdk/sandbox/reader), keeps stable handles
-- (sdk/sandbox/handles) and builds the seat's privacy-filtered view
-- (sdk/sandbox/observe). It has NO legalActions. Its validate is STRUCTURAL
-- only (sdk/sandbox/actions.check: schema, handles the seat can see, targets
-- exist, counts sane, buttons allowed), never a game rule, so a broken
-- action goes back to the model with feedback instead of to the host;
-- illegal moves are for the humans at the table to dispute. Do NOT pass this
-- adapter to sdk/board/reconcile or sdk/board/adjudicate: their adapter
-- contract is apply(tx, action); use dispute_hooks() for adjudication.
--
-- apply(envelope) re-checks the action on a fresh read and carries it out
-- as physical moves (sdk/sandbox/execute) inside the suppression guard,
-- records a revert snapshot, appends an event and announces it in plain
-- words (sdk/sandbox/announce). An `ask` is not a move: apply records the
-- question and returns false, QUESTION_PENDING, so the agent queue hands the
-- decision to a human (no new model call) until answer() or skip_question()
-- and the host's queue:retry(decision_id).
--
-- Presses (#89): TTS has no supported API to press a button as a player
-- colour (Object.call passes ONE table, so a click function
-- `function(obj, colour, alt)` gets no colour), and a button may check who
-- pressed it. So a press of an allowed button is HANDED to a person by
-- default: nothing is executed, chat names the button, the object and the
-- seat, the decision waits like an `ask` (kind "press") until a person
-- confirms it (press_done, or answer) or the host skips it, and the seat's
-- next observation says whether it happened. Only buttons the host marked
-- "direct" (allow_button(guid, button, "direct")) are pressed by
-- MeepleMesh itself, through execute.live_exec (never a getVar route).
--
-- Table talk and memory (#93, #18, #19; sdk/sandbox/talk, sdk/sandbox/memory):
-- the view adds table_talk (recent public chat and announced moves),
-- messages_for_you (messages addressed to this seat: "@Red ..." from public
-- chat, or a private say from another seat), your_private_messages (what this
-- seat said privately) and your_notes (its own bounded notes). `say` and
-- `note` are not moves: say posts filtered text (announce.filter, SA-11) to
-- everyone, or delivers it privately to ONE seat (on_message); note stores a
-- note only this seat sees. Both are MeepleMesh bookkeeping, never game rules.

local reader = require("sdk.sandbox.reader")
local handles_mod = require("sdk.sandbox.handles")
local observe_mod = require("sdk.sandbox.observe")
local actions = require("sdk.sandbox.actions")
local execute = require("sdk.sandbox.execute")
local announce = require("sdk.sandbox.announce")
local suppress_mod = require("sdk.board.suppress")
local talk_mod = require("sdk.sandbox.talk")
local memory_mod = require("sdk.sandbox.memory")
local codec = require("sdk.providers.codec")
local tts_api = require("sdk.tts_api")

local M = {}

M.QUESTION_PENDING = "question pending"
M.PRESS_PENDING = "press handed to a person"
M.PRESS_KIND = "press"   -- kind of a pending "question" that is a hand-off (#89)
M.PRESS_DONE = "done, it was pressed"
M.NO_EXEC = "no table access configured"
M.MAX_MOVES = 20        -- recent AI moves kept for objections (memory only)
M.MAX_ANSWERS = 3       -- answered questions kept per seat (shown in notes)
M.MAX_ANSWER = 300      -- bytes of one answer
M.MAX_ALLOWED = 200     -- allowed button entries
M.MOVE_ENTITY_PREFIX = "ai_move_"
M.DISPUTE_ACTION = "ai_move"
M.SAID = "said"              -- apply() result of a say/note: not a move, the seat may act again
M.REPLY_KIND = "reply"       -- decision kind off the seat's turn (#19): only say, note, pass

local function default_clock()
    local now = tts_api.field(rawget(_G, "Time"), "time")
    if type(now) == "number" then return now end
    return os.clock()
end

local function clean_text(s, max)
    if type(s) ~= "string" then return nil end
    s = string.gsub(s, "[%z\1-\31\127]", " ")
    s = string.gsub(s, "%s+", " ")
    s = string.gsub(s, "^ ", "")
    s = string.gsub(s, " $", "")
    if s == "" then return nil end
    if #s > max then s = string.sub(s, 1, max) end
    return s
end

local function valid_seat(s)
    return type(s) == "string" and #s >= 1 and #s <= 32
end

local function valid_guid(s)
    return type(s) == "string" and #s >= 1 and #s <= 32 and string.find(s, "^%w+$") ~= nil
end

-- Button press modes (#89). TTS has no supported way to press a button as
-- a player colour, so by default a press is HANDED to a person ("handoff");
-- only buttons the host marked "direct" are pressed by MeepleMesh itself.
M.HANDOFF = "handoff"
M.DIRECT = "direct"

-- true / "handoff" -> HANDOFF, "direct" -> DIRECT, else nil.
local function mode_of(v)
    if v == true or v == M.HANDOFF then return M.HANDOFF end
    if v == M.DIRECT then return M.DIRECT end
    return nil
end

local function valid_key(k)
    return type(k) == "string" or (type(k) == "number" and k % 1 == 0 and k >= 0)
end

--- New generic adapter. options: api (reader api, required); everything
-- else optional, see the header. Returns (adapter) or (nil, reason).
function M.new(options)
    options = options or {}
    local api = options.api
    if type(api) ~= "table" or type(api.objects) ~= "function" or type(api.hand_colors) ~= "function"
        or type(api.hand_objects) ~= "function" then
        return nil, "api needs objects, hand_colors and hand_objects"
    end
    local handles = options.handles
    if handles == nil then
        local err
        handles, err = handles_mod.new()
        if not handles then return nil, err end
    end
    local guard = options.guard
    if guard == nil then
        guard = assert(suppress_mod.new({ clock = options.clock or default_clock }))
    elseif type(guard) ~= "table" or type(guard.run) ~= "function" or type(guard.mark) ~= "function" then
        return nil, "guard must be a sdk/board/suppress guard"
    end
    local exec = options.exec
    if exec ~= nil and type(exec) ~= "table" then return nil, "exec must be a table" end
    local allow_fn = options.allowed_buttons
    -- guid -> { all = mode|nil, keys = { [label or index] = mode } };
    -- mode: HANDOFF (a person presses it, the default) or DIRECT (#89).
    local allowed = {}
    if type(allow_fn) == "table" then
        for guid, v in pairs(allow_fn) do
            if valid_guid(guid) then
                local entry = { keys = {} }
                if mode_of(v) then
                    entry.all = mode_of(v)
                elseif type(v) == "table" then
                    for k, on in pairs(v) do
                        if mode_of(on) and valid_key(k) then entry.keys[k] = mode_of(on) end
                    end
                end
                if entry.all or next(entry.keys) then allowed[guid] = entry end
            end
        end
        allow_fn = nil
    elseif allow_fn ~= nil and type(allow_fn) ~= "function" then
        return nil, "allowed_buttons must be a table or a function"
    end

    local active = options.active_seat
    local adjudicator = options.adjudicator
    local adapter = { handles = handles, mode = "generic", guard = guard }
    local moves, move_seq = {}, 0          -- recent moves, oldest first (memory only)
    local pending, answered = {}, {}      -- seat -> question; seat -> list of answered
    local question_seq = 0
    local last_error = nil
    local talk = talk_mod.new()
    local memory = memory_mod.new()

    local function seat_names()
        local list = options.seats
        if type(list) == "function" then
            local ok, v = pcall(list)
            list = ok and v or nil
        end
        local out = {}
        for _, x in ipairs(type(list) == "table" and list or {}) do
            if talk_mod.valid_seat(x) then out[#out + 1] = x end
        end
        return out
    end

    local function emit_announce(text, info)
        if type(options.on_announce) == "function" then pcall(options.on_announce, text, info) end
    end

    local function log_event(kind, fields)
        local log = options.event_log
        if type(log) == "table" and type(log.append) == "function" then pcall(log.append, log, kind, fields) end
    end

    --- Host control: set (or clear with nil) whose turn it is.
    function adapter.set_active_seat(seat)
        active = seat
    end

    local function active_seat()
        if type(active) == "function" then
            local ok, s = pcall(active)
            return ok and s or nil
        end
        return active
    end

    -- Buttons ------------------------------------------------------------

    -- The press mode for a button (info: { guid, index, label, ... }), or
    -- false. A per-button entry wins over the object's "every button" entry.
    local function button_allowed(info)
        local a = allowed[info.guid]
        if a then
            local m = a.keys[info.index] or (info.label ~= nil and a.keys[info.label]) or a.all
            if m then return m == M.DIRECT and M.DIRECT or true end
        end
        if allow_fn then
            local ok, v = pcall(allow_fn, info)
            if ok and v == M.DIRECT then return M.DIRECT end
            return ok and v == true
        end
        return false
    end

    local function allowed_count()
        local n = 0
        for _, v in pairs(allowed) do
            if v.all then n = n + 1 end
            for _ in pairs(v.keys) do n = n + 1 end
        end
        return n
    end

    --- Host control: allow the AI seats to press a button. button: its label
    -- (string), its 0-based index (number), or nil for every button of the
    -- object. how (#89): nil or "handoff" (default: a person is asked to
    -- press it) or "direct" (MeepleMesh presses it itself; only for buttons
    -- that do not depend on who presses them). Allowing an allowed button
    -- again changes its mode. Returns true or (nil, reason).
    function adapter.allow_button(guid, button, how)
        if not valid_guid(guid) then return nil, "bad guid" end
        if button ~= nil and not valid_key(button) then
            return nil, "button must be a label, a 0-based index or nil"
        end
        local mode = how == nil and M.HANDOFF or mode_of(how)
        if not mode or how == true then return nil, "how must be \"handoff\" or \"direct\"" end
        local entry = allowed[guid]
        local exists = entry and ((button == nil and entry.all) or (button ~= nil and entry.keys[button]))
        if not exists and allowed_count() >= M.MAX_ALLOWED then return nil, "too many allowed buttons" end
        entry = entry or { keys = {} }
        if button == nil then entry.all = mode else entry.keys[button] = mode end
        allowed[guid] = entry
        return true
    end

    --- Host control: withdraw a permission (button nil: every button of it).
    function adapter.disallow_button(guid, button)
        local entry = allowed[guid]
        if not entry then return true end
        if button == nil or entry.all then
            allowed[guid] = nil
        else
            entry.keys[button] = nil
            if next(entry.keys) == nil then allowed[guid] = nil end
        end
        return true
    end

    --- The press mode of an allowed button: "handoff", "direct", or nil when
    -- it is not allowed (for the panel). button: label, index or nil.
    function adapter.button_mode(guid, button)
        local entry = allowed[guid]
        if not entry then return nil end
        if button ~= nil and entry.keys[button] then return entry.keys[button] end
        return entry.all
    end

    --- NEW sorted list of { guid, button, direct } (button nil = every
    -- button; direct = true when MeepleMesh presses it itself).
    function adapter.allowed_buttons()
        local out = {}
        for guid, v in pairs(allowed) do
            if v.all then out[#out + 1] = { guid = guid, direct = v.all == M.DIRECT or nil } end
            for b, m in pairs(v.keys) do
                out[#out + 1] = { guid = guid, button = b, direct = m == M.DIRECT or nil }
            end
        end
        table.sort(out, function(a, b)
            if a.guid ~= b.guid then return a.guid < b.guid end
            return tostring(a.button) < tostring(b.button)
        end)
        return out
    end

    -- Observation --------------------------------------------------------------

    local function read()
        local records = reader.read(api)
        handles:sync(records, function(r) return observe_mod.is_public(r, options.private_areas) end)
        return records
    end

    local function zones()
        if not exec or type(exec.zones) ~= "function" then return {} end
        local ok, z = pcall(exec.zones)
        return ok and type(z) == "table" and z or {}
    end

    local function context(records, reaction)
        return actions.context({ records = records, handles = handles, zones = zones(),
            private_areas = options.private_areas, button_allowed = button_allowed,
            seats = seat_names(), reaction = reaction })
    end

    -- Text of the view for note relevance (handles, areas, chat), bounded.
    local function view_text(view)
        local ok, text = pcall(codec.encode, { view.areas, view.your_hand, view.table_talk, view.messages_for_you })
        return ok and type(text) == "string" and string.sub(text, 1, 20000) or ""
    end

    --- The seat's view (plain data). Reads the live table each call. Notes
    -- carry this seat's own questions and the answers it got.
    function adapter.observe(seat)
        local records = reader.read(api)
        local view, err = observe_mod.build(records, handles, {
            seat = seat,
            active_seat = active_seat(),
            private_areas = options.private_areas,
            labels = options.labels,
        })
        if not view then error(err, 0) end
        for _, a in ipairs(answered[seat] or {}) do
            if a.kind == M.PRESS_KIND then
                if a.answer then
                    view.notes[#view.notes + 1] = "You asked a person to " .. a.question .. ". Reply ("
                        .. a.from .. "): " .. a.answer
                else
                    view.notes[#view.notes + 1] = "You asked a person to " .. a.question
                        .. ". Nobody confirmed it (the host skipped it): assume it was NOT pressed."
                end
            elseif a.answer then
                view.notes[#view.notes + 1] = "You asked: " .. a.question .. " Answer (" .. a.from .. "): "
                    .. a.answer
            else
                view.notes[#view.notes + 1] = "You asked: " .. a.question
                    .. " The host skipped the question; decide without an answer."
            end
        end
        local q = pending[seat]
        if q and q.kind == M.PRESS_KIND then
            view.notes[#view.notes + 1] = "You asked a person to " .. q.question
                .. " (not confirmed yet: it may not have happened)"
        elseif q then
            view.notes[#view.notes + 1] = "You asked: " .. q.question .. " (still waiting for an answer)"
        end
        local said = talk:view(seat)
        view.table_talk = said.table_talk
        view.messages_for_you = said.messages_for_you
        view.your_private_messages = said.your_private_messages
        local recalled = memory:recall(seat, view_text(view))
        view.your_notes = recalled.notes
        if recalled.dropped > 0 or (recalled.more or 0) > 0 then
            view.notes[#view.notes + 1] = "Your notes: " .. #recalled.notes .. " shown"
                .. ((recalled.more or 0) > 0 and (", " .. recalled.more .. " less relevant not shown") or "")
                .. (recalled.dropped > 0 and (", " .. recalled.dropped .. " old notes dropped") or "") .. "."
        end
        return view
    end

    -- Actions ----------------------------------------------------------------

    --- STRUCTURAL check for the agent queue (no game rules): the action
    -- schema and sdk/sandbox/actions.check on a fresh read. Returns true or
    -- (false, feedback for this seat's own prompt).
    function adapter.validate(seat, envelope, _revision)
        if type(envelope) ~= "table" then return false, "no action" end
        local plan, why = actions.check(seat, envelope.params,
            context(read(), envelope.kind == M.REPLY_KIND))
        if not plan then return false, why end
        return true
    end

    local function words_for(plan)
        local private_areas = options.private_areas
        local w = { seat = plan.seat, objects = {} }
        for _, r in ipairs(plan.objects or {}) do
            w.objects[#w.objects + 1] = announce.label(r, handles, private_areas, plan.seat)
        end
        local t = plan.target
        if t and t.kind == "object" then w.target = announce.label(t.record, handles, private_areas, plan.seat) end
        if plan.source then w.source = announce.label(plan.source, handles, private_areas, plan.seat) end
        if plan.button then
            local public = t and t.record and observe_mod.is_public(t.record, private_areas)
            w.button = announce.button(plan.button, public)
        end
        return w
    end

    local function remember_move(move)
        moves[#moves + 1] = move
        while #moves > M.MAX_MOVES do table.remove(moves, 1) end
    end

    local function copy_question(q)
        return { id = q.id, seat = q.seat, question = q.question, to = q.to, decision_id = q.decision_id,
            kind = q.kind }
    end

    local function ask(plan, envelope, records)
        local private = announce.private_strings(records, options.private_areas)
        local text = announce.filter(plan.question, private) or announce.WITHHELD
        question_seq = question_seq + 1
        local q = { id = "q" .. question_seq, seat = plan.seat, question = text, to = plan.to,
            decision_id = type(envelope.id) == "string" and envelope.id or nil }
        pending[plan.seat] = q
        local words = words_for(plan)
        words.question = text
        local line = announce.move(plan, words)
        log_event("ai_question", { actor = plan.seat, question = q.id })
        emit_announce(line, { seat = plan.seat, verb = "ask", question_id = q.id,
            audience = plan.to == "players" and "all" or "host" })
        if type(options.on_question) == "function" then
            pcall(options.on_question, { id = q.id, seat = q.seat, question = q.question, to = q.to,
                decision_id = q.decision_id })
        end
        return false, M.QUESTION_PENDING
    end

    -- A press handed to a person (#89): nothing is executed. The hand-off is
    -- recorded like a question (kind "press", to the players), announced in
    -- chat, and the decision waits (no new model call) until a person
    -- confirms it (press_done / answer) or the host skips it; the seat's next
    -- observation says which.
    local function handoff(plan, envelope)
        local words = words_for(plan)
        question_seq = question_seq + 1
        local text = "press the \"" .. (clean_text(words.button, 40) or "?") .. "\" button on "
            .. (words.target or "an object") .. " for " .. plan.seat
        local q = { id = "q" .. question_seq, seat = plan.seat, question = text, to = "players",
            kind = M.PRESS_KIND, decision_id = type(envelope.id) == "string" and envelope.id or nil }
        pending[plan.seat] = q
        local line = announce.move({ verb = "press_handoff", seat = plan.seat }, words)
        log_event("ai_press_handoff", { actor = plan.seat, question = q.id })
        emit_announce(line, { seat = plan.seat, verb = "press_handoff", question_id = q.id, audience = "all" })
        if type(options.on_question) == "function" then
            pcall(options.on_question, copy_question(q))
        end
        return false, M.PRESS_PENDING
    end

    -- say (#93, #18): filtered text to everyone (chat + public log) or privately
    -- to one seat (its inbox; on_message delivers it to a human or wakes an AI).
    local function say(plan, envelope, records)
        local private = announce.private_strings(records, options.private_areas)
        local text, redacted = announce.filter(plan.message, private)
        text = talk_mod.clean(text, actions.MAX_MESSAGE) or announce.WITHHELD
        if plan.to == "all" then
            talk:public(plan.seat, text, "ai")
            emit_announce(plan.seat .. " says: " .. text, { seat = plan.seat, verb = "say", audience = "all" })
            log_event("ai_message", { actor = plan.seat, to = "all", redacted = redacted or nil })
        else
            talk:direct(plan.to, plan.seat, text, true)
            log_event("ai_message", { actor = plan.seat, to = plan.to, private = true, redacted = redacted or nil })
            if type(options.on_message) == "function" then
                pcall(options.on_message, { from = plan.seat, to = plan.to, text = text, private = true,
                    reaction = envelope.kind == M.REPLY_KIND })
            end
        end
        last_error = nil
        return true, M.SAID
    end

    -- note (#19): the seat's own memory; nobody else sees it.
    local function note(plan)
        local n, why = memory:add(plan.seat, plan.note, { pinned = plan.keep })
        if not n then
            last_error = "note: " .. tostring(why)
            return false, last_error
        end
        log_event("ai_note", { actor = plan.seat, kept = plan.keep or nil })
        last_error = nil
        return true, M.SAID
    end

    --- Carry out a queue envelope { id, actor, kind, expected_revision,
    -- idempotency_key, params } as physical moves. Returns true, or
    -- false plus a reason (nothing is left half-done on false).
    function adapter.apply(envelope)
        if type(envelope) ~= "table" then return false, "no action" end
        local seat = envelope.actor
        local records = read()
        local plan, why = actions.check(seat, envelope.params, context(records, envelope.kind == M.REPLY_KIND))
        if not plan then
            last_error = why
            return false, why
        end
        if plan.verb == "ask" then return ask(plan, envelope, records) end
        if plan.verb == "say" then return say(plan, envelope, records) end
        if plan.verb == "note" then return note(plan) end
        if plan.verb == "press" and not plan.button.direct then return handoff(plan, envelope) end
        local needs_table = plan.verb ~= "pass" and plan.verb ~= "end_turn"
        if needs_table and not exec then
            last_error = M.NO_EXEC
            return false, M.NO_EXEC
        end
        local words = words_for(plan) -- before the move: public facts as they were
        local entries, info = execute.perform(plan, { exec = exec, guard = guard, seat = seat })
        if not entries then
            last_error = info
            return false, info
        end
        words.count = info.count
        move_seq = move_seq + 1
        local move = { id = "m" .. move_seq, seat = seat, verb = plan.verb, entries = entries,
            text = announce.move(plan, words), state = "done" }
        remember_move(move)
        last_error = nil
        log_event("ai_move", { actor = seat, action = plan.verb, move = move.id, objects = #entries })
        talk:public(seat, move.text, "fact")
        emit_announce(move.text, { move_id = move.id, seat = seat, verb = plan.verb, audience = "all" })
        return true
    end

    --- The reason the last apply failed (seat-private feedback), or nil.
    function adapter.last_error()
        return last_error
    end

    -- Objections (#9) ------------------------------------------------------------

    local function find_move(id)
        for _, m in ipairs(moves) do
            if m.id == id then return m end
        end
        return nil
    end

    --- NEW list of recent AI moves, oldest first: { id, seat, verb, text,
    -- state = "done" | "disputed" | "accepted" | "reverted" }. Public text only.
    function adapter.recent_moves()
        local out = {}
        for _, m in ipairs(moves) do
            out[#out + 1] = { id = m.id, seat = m.seat, verb = m.verb, text = m.text, state = m.state }
        end
        return out
    end

    function adapter.set_adjudicator(q)
        adjudicator = q
    end

    --- Revert an AI move from its snapshot (best effort). Returns the report
    -- { restored, failed, total } or (nil, reason).
    function adapter.revert_move(id, reason)
        local m = find_move(id)
        if not m then return nil, "unknown move" end
        if m.state == "reverted" then return nil, "already reverted" end
        local report = execute.revert(m.entries, { exec = exec, guard = guard })
        m.state = "reverted"
        log_event("ai_move_reverted", { actor = "host", move = m.id, restored = report.restored,
            failed = report.failed })
        local line = "The host reverted " .. m.seat .. "'s move (" .. m.text .. ")"
        if report.failed > 0 or m.verb == "press" then
            line = line .. "; not everything could be put back, please fix the rest by hand."
        else
            line = line .. "."
        end
        emit_announce(line, { move_id = m.id, seat = m.seat, verb = "revert", audience = "all",
            reason = type(reason) == "string" and reason or nil })
        return report
    end

    --- Any player objects to AI move `id`: it goes to the host's disputed
    -- moves (sdk/board/adjudicate) as kind "objection". Returns the
    -- adjudication id, or (nil, reason). Objecting twice returns the same id.
    function adapter.object(id, player)
        if not valid_seat(player) then return nil, "bad player" end
        local m = find_move(id)
        if not m then return nil, "unknown move" end
        if m.state == "disputed" then return m.dispute end
        if m.state ~= "done" then return nil, "move already " .. m.state end
        if type(adjudicator) ~= "table" or type(adjudicator.submit) ~= "function" then
            return nil, "no disputes queue"
        end
        local first = m.entries[1]
        local guid = first and (first.guid or first.pressed or first.created_from) or m.id
        local dispute, why = adjudicator:submit({
            guid = guid,
            entity = M.MOVE_ENTITY_PREFIX .. m.id,
            seat = m.seat,
            kind = "objection",
            reason = player .. " objects: " .. m.text,
            action = { type = M.DISPUTE_ACTION, move = m.id },
        })
        if not dispute then return nil, why end
        m.state, m.dispute = "disputed", dispute
        log_event("ai_move_objection", { actor = player, move = m.id })
        emit_announce(player .. " objected to " .. m.seat .. "'s move; the host will decide.",
            { move_id = m.id, seat = m.seat, verb = "objection", audience = "all" })
        return dispute
    end

    --- The move id for an adjudication entity ("ai_move_m3" -> "m3"), or nil.
    function adapter.move_of_entity(entity)
        if type(entity) ~= "string" then return nil end
        return string.match(entity, "^" .. M.MOVE_ENTITY_PREFIX .. "(m%d+)$")
    end

    --- Hooks for the host's sdk/board/adjudicate queue: `adapter` (its
    -- apply(tx, action): Accept keeps the AI move) and `on_revert(guid,
    -- entity, reason)` (Revert restores it). For a queue that also holds
    -- human disputes, call these for entities move_of_entity() recognises.
    function adapter.dispute_hooks()
        return {
            adapter = {
                apply = function(_tx, action)
                    local m = type(action) == "table" and find_move(action.move)
                    if not m then error("unknown move", 0) end
                    m.state = "accepted"
                    emit_announce("The host accepted " .. m.seat .. "'s move.",
                        { move_id = m.id, seat = m.seat, verb = "accept", audience = "all" })
                end,
            },
            on_revert = function(_guid, entity, reason)
                local id = adapter.move_of_entity(entity)
                if id then adapter.revert_move(id, reason) end
            end,
        }
    end

    -- Questions --------------------------------------------------------------------


    --- The seat's open question { id, seat, question, to, decision_id, kind },
    -- or nil. kind "press": a press handed to a person (#89); otherwise nil.
    function adapter.pending_question(seat)
        local q = pending[seat]
        return q and copy_question(q) or nil
    end

    --- NEW list of every open question, sorted by seat.
    function adapter.pending_questions()
        local out = {}
        for _, q in pairs(pending) do out[#out + 1] = copy_question(q) end
        table.sort(out, function(a, b) return a.seat < b.seat end)
        return out
    end

    local function close(seat, answer, from)
        local q = pending[seat]
        if not q then return nil, "no open question" end
        pending[seat] = nil
        local list = answered[seat] or {}
        list[#list + 1] = { question = q.question, answer = answer, from = from, kind = q.kind }
        while #list > M.MAX_ANSWERS do table.remove(list, 1) end
        answered[seat] = list
        return true, q.decision_id
    end

    --- The host or a player answers `seat`'s open question. The answer goes
    -- into that seat's next observation (notes). Returns (true, decision_id)
    -- - the caller then calls queue:retry(decision_id) - or (nil, reason).
    function adapter.answer(seat, text, from)
        local a = clean_text(text, M.MAX_ANSWER)
        if not a then return nil, "empty answer" end
        local who = valid_seat(from) and from or "host"
        local ok, d = close(seat, a, who)
        if ok then log_event("ai_question_answered", { actor = who, seat = seat }) end
        return ok, d
    end

    --- A person confirms that the press handed off for `seat` happened
    -- (chat "!done", #89). Returns (true, decision_id) - the caller then
    -- calls queue:retry(decision_id) - or (nil, reason).
    function adapter.press_done(seat, from)
        local q = pending[seat]
        if not q or q.kind ~= M.PRESS_KIND then return nil, "no press waiting" end
        local who = valid_seat(from) and from or "host"
        local ok, d = close(seat, M.PRESS_DONE, who)
        if ok then log_event("ai_press_done", { actor = who, seat = seat }) end
        return ok, d
    end

    --- The host skips `seat`'s open question. Returns (true, decision_id) or
    -- (nil, reason); the caller then calls queue:retry(decision_id).
    function adapter.skip_question(seat)
        return close(seat, nil, "host")
    end

    -- Table talk and memory (#93, #18, #19) -------------------------------------

    --- A public chat line from a player at `colour`. "@Seat text" is also put
    -- in that seat's messages (still public: everyone saw it in chat). Returns
    -- the addressed seat (or nil) and whether anything was kept.
    function adapter.record_chat(colour, text)
        if not talk_mod.valid_seat(colour) or type(text) ~= "string" then return nil, false end
        local kept = talk:public(colour, text, "chat") ~= nil
        local name, rest = text:match("^%s*@([%a_%-]+)[%s,:]+(.+)$")
        local to = nil
        if name then
            for _, s in ipairs(seat_names()) do
                if string.lower(s) == string.lower(name) and s ~= colour then to = s end
            end
        end
        if to then talk:direct(to, colour, rest, false) end
        return to, kept
    end

    --- A public fact (for example a person's move) for every seat's table talk.
    function adapter.record_fact(text, from)
        return talk:public(talk_mod.valid_seat(from) and from or "Table", text, "fact") ~= nil
    end

    --- `seat` has seen its messages (after it acted): nothing is "new" next time.
    function adapter.mark_seen(seat) talk:seen(seat) end

    --- Unseen messages for `seat`.
    function adapter.unseen_messages(seat) return talk:unseen(seat) end

    --- A note MeepleMesh writes for `seat` (for example after a person played
    -- for it). Returns the note or (nil, reason).
    function adapter.add_note(seat, text, pinned)
        return memory:add(seat, text, { pinned = pinned == true, source = "meeplemesh" })
    end

    --- Public table talk after sequence `seq` (for a hand-back summary), and the current sequence.
    function adapter.public_since(seq) return talk:public_since(seq) end
    function adapter.talk_seq() return talk:last_seq() end

    --- A person moved an object (onObjectDrop from `colour`): a public fact for
    -- every seat's table talk (#20 manual correction), from public data only.
    -- Our own scripted moves (inside the suppression guard) are not facts.
    -- Returns the fact text, or nil when nothing was recorded.
    function adapter.human_move(colour, guid)
        if not talk_mod.valid_seat(colour) or not valid_guid(guid) then return nil end
        if guard:is_suppressed(guid) then return nil end
        local records = read()
        local r
        for _, x in ipairs(records) do if x.guid == guid then r = x end end
        if not r then return nil end
        local text
        if r.hand_owner ~= nil or not observe_mod.is_public(r, options.private_areas) then
            text = colour .. " moved " .. announce.label(r, handles, options.private_areas, nil) .. "."
        else
            text = colour .. " moved " .. announce.label(r, handles, options.private_areas, nil) .. " "
                .. require("sdk.sandbox.describe").location(r, nil) .. "."
        end
        if talk:public(colour, text, "fact") then return text end
        return nil
    end

    --- Number of notes `seat` keeps (tests, panel).
    function adapter.note_count(seat) return memory:count(seat) end

    -- Lifecycle ------------------------------------------------------------------

    --- A state change replaced an object (onObjectStateChange, audit OBJ-7).
    function adapter.on_state_change(old_guid, new_guid)
        if allowed[old_guid] ~= nil and valid_guid(new_guid) then
            allowed[new_guid], allowed[old_guid] = allowed[old_guid], nil
        end
        return handles:rebind(old_guid, new_guid)
    end

    --- Host data for onSave: handles, open and answered questions (the
    -- filtered question text and the humans' answers), allowed buttons
    -- (GUIDs and button labels/indexes) and counters. No names of private
    -- objects, no moves (objections are memory-only, like sdk/board/adjudicate).
    function adapter.serialize()
        local qs, ans = {}, {}
        for _, q in pairs(pending) do qs[#qs + 1] = copy_question(q) end
        table.sort(qs, function(a, b) return a.seat < b.seat end)
        local seats = {}
        for seat in pairs(answered) do seats[#seats + 1] = seat end
        table.sort(seats)
        for _, seat in ipairs(seats) do
            for _, a in ipairs(answered[seat]) do
                ans[#ans + 1] = { seat = seat, question = a.question, answer = a.answer, from = a.from,
                    kind = a.kind }
            end
        end
        -- Talk and notes (v3): every text through the hidden-name filter, so the
        -- save holds no hidden name even when a note mentioned one.
        local private = {}
        local okr, records = pcall(reader.read, api)
        if okr and type(records) == "table" then private = announce.private_strings(records, options.private_areas) end
        local function filter(t)
            local f = announce.filter(t, private)
            return f
        end
        return { version = 3, handles = handles:serialize(), questions = qs, answered = ans,
            allowed_buttons = adapter.allowed_buttons(), question_seq = question_seq, move_seq = move_seq,
            talk = talk:serialize(filter), memory = memory:serialize(filter) }
    end

    local function restore_extras(data)
        local qs, ans, allow = {}, {}, {}
        for _, q in ipairs(type(data.questions) == "table" and data.questions or {}) do
            if type(q) ~= "table" or not valid_seat(q.seat) or type(q.id) ~= "string"
                or type(q.question) ~= "string" or (q.to ~= "host" and q.to ~= "players")
                or (q.decision_id ~= nil and type(q.decision_id) ~= "string")
                or (q.kind ~= nil and q.kind ~= M.PRESS_KIND) then
                return nil, "invalid question"
            end
            qs[q.seat] = { id = q.id, seat = q.seat, question = clean_text(q.question, actions.MAX_QUESTION * 2)
                or announce.WITHHELD, to = q.to, decision_id = q.decision_id, kind = q.kind }
        end
        for _, a in ipairs(type(data.answered) == "table" and data.answered or {}) do
            if type(a) ~= "table" or not valid_seat(a.seat) or type(a.question) ~= "string"
                or (a.answer ~= nil and type(a.answer) ~= "string") or not valid_seat(a.from)
                or (a.kind ~= nil and a.kind ~= M.PRESS_KIND) then
                return nil, "invalid answer"
            end
            local list = ans[a.seat] or {}
            list[#list + 1] = { question = a.question, answer = a.answer and clean_text(a.answer, M.MAX_ANSWER),
                from = a.from, kind = a.kind }
            while #list > M.MAX_ANSWERS do table.remove(list, 1) end
            ans[a.seat] = list
        end
        for _, b in ipairs(type(data.allowed_buttons) == "table" and data.allowed_buttons or {}) do
            if type(b) ~= "table" or not valid_guid(b.guid) or (b.button ~= nil and not valid_key(b.button))
                or (b.direct ~= nil and type(b.direct) ~= "boolean") then
                return nil, "invalid allowed button"
            end
            allow[#allow + 1] = b
        end
        return qs, ans, allow
    end

    --- Restore from serialize() output (version 1: handles only, from #14;
    -- version 2: #16). Strict: anything malformed rejects the whole data and
    -- nothing changes. Returns true or (nil, reason).
    function adapter.restore(data)
        if type(data) ~= "table" or (data.version ~= 1 and data.version ~= 2 and data.version ~= 3) then
            return nil, "invalid sandbox data"
        end
        local h, err = handles_mod.restore(data.handles)
        if not h then return nil, err end
        local qs, ans, allow = {}, {}, {}
        if data.version >= 2 then
            qs, ans, allow = restore_extras(data)
            if not qs then return nil, ans end
        end
        local t, mem = talk_mod.new(), memory_mod.new()
        if data.version == 3 then
            t, err = talk_mod.restore(data.talk)
            if not t then return nil, err end
            mem, err = memory_mod.restore(data.memory)
            if not mem then return nil, err end
        end
        talk, memory = t, mem
        handles = h
        adapter.handles = h
        pending, answered = qs, ans
        allowed = {}
        for _, b in ipairs(allow) do adapter.allow_button(b.guid, b.button, b.direct and M.DIRECT or M.HANDOFF) end
        if data.version >= 2 then
            if type(data.question_seq) == "number" and data.question_seq >= 0 then question_seq = data.question_seq end
            if type(data.move_seq) == "number" and data.move_seq >= 0 then move_seq = data.move_seq end
        end
        moves = {}
        return true
    end

    return adapter
end

return M
