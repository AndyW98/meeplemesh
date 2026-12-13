-- sdk/host/generic_mode.lua: the "generic" game mode for an existing mod (issues #15, #16, #66).
--
--   local generic_mode = require("sdk.host.generic_mode")
--   runtime.new({ mode = generic_mode.new(), ... })
--   generic_mode.new({ api = fake.api, exec = fake.exec })  -- tests: a fake table (tests/fixtures/fake_table.lua)
--
-- The controller object's default mode: no game-specific code, no rules,
-- no board. The existing mod stays the source of truth for the table (#64).
--
--   * Seats are the TTS player colours. Each AI seat observes the live table
--     through the sandbox adapter (sdk/sandbox/adapter.lua): observe(seat) is
--     the seat's privacy-filtered view (#14/#15).
--   * The model answers with ONE generic physical action (sdk/sandbox/actions:
--     SCHEMA, system_prompt()), parsed as data and checked structurally; the
--     adapter carries it out with execute.live_exec() inside the suppression
--     guard and announces it in chat in plain words (#16).
--   * Whose turn: the host sets it in the panel (Next seat / No one). While it
--     is an AI seat's turn the seat acts again after every move until it
--     passes or ends its turn (the turn then goes to the next seat that is
--     not Empty), or until MAX_ACTIONS_PER_TURN actions (the host presses
--     Continue or Next seat). The AI never acts before the host presses
--     Start AI, also after a load (the runtime keeps the queue paused).
--   * Objections: the host (panel) or ANY player (chat "!object" / "!object
--     N", see on_chat) sends an AI move to Disputed moves
--     (sdk/board/adjudicate with the adapter's dispute_hooks()); the AI is
--     paused until the host accepted or reverted it.
--   * Questions: an `ask` waits for an answer in the panel (host) or in chat
--     ("!answer <text>" for questions to the table); the answer goes into the
--     seat's next view and the decision is asked again.
--   * Table talk (#93, #18): ordinary player chat goes into every seat's view
--     (table_talk); "@Red text" also into Red's messages. An AI seat may `say`
--     something to everyone or privately to one seat: a private message to a
--     human seat goes to that player only (printToColor), to an AI seat into
--     its messages; the host only learns that a private message was sent.
--   * Off-turn replies (#19): a message to an AI seat that does not have the
--     turn gives it one "reply" decision (say, note or pass only). A reply
--     sent in a reply decision does not wake the next seat, so two AI seats
--     cannot keep each other talking.
--   * Takeover (#20): when the host makes an AI seat Human, a person plays it
--     (its decisions are cancelled, its memory kept); when it becomes AI again
--     the seat gets a note with what was said and done at the table meanwhile.
--     A person's moves are public facts in every seat's table talk.
--   * Rulebook (#9/#15): in Connector mode the queue's rules_for hook asks the
--     Connector for excerpts on a generic topic (the seat's last question,
--     else "turn"); no rulebook means no excerpts and no error.
--
-- Chat: announcements with audience "all" go to printToAll (public facts
-- only: the adapter builds them from public data and filters model text,
-- SA-11), "host" ones to print() (host only, audit UI-8).
--
-- Saved (host save, secret-safe rules of sdk/host/save.lua): the sandbox
-- (serialize v2: handles, questions, answers, allowed buttons) under
-- "sandbox", whose turn and the action count under "generic". AI moves,
-- disputes and the event log are memory-only.

local sandbox = require("sdk.sandbox.adapter")
local reader = require("sdk.sandbox.reader")
local actions = require("sdk.sandbox.actions")
local execute = require("sdk.sandbox.execute")
local observe_mod = require("sdk.sandbox.observe")
local describe_mod = require("sdk.sandbox.describe")
local suppress_mod = require("sdk.board.suppress")
local adjudicate_mod = require("sdk.board.adjudicate")
local state_mod = require("sdk.state.state")
local rules_mod = require("sdk.connector.rules")
local client_mod = require("sdk.connector.client")
local seats = require("sdk.ui.seats")
local generic_section = require("sdk.ui.generic_section")
local adjudication_section = require("sdk.ui.adjudication_section")
local agent_messages = require("sdk.agents.messages")
local host_panel_mod = require("sdk.ui.host_panel")
local tts_api = require("sdk.tts_api")

local M = {}

M.NAME = "generic"
M.MAX_ACTIONS_PER_TURN = 8
M.PREFIX = "[MeepleMesh] "
M.SAVE_VERSION = 1

M.ACTION_SCHEMA = actions.SCHEMA
M.SYSTEM_PROMPT = actions.system_prompt()

M.TURN_INSTRUCTION = "It is your turn. Look at your view and choose ONE action. You may act several times; "
    .. "use end_turn when your turn is over, pass to pass, or ask if the table or the rules are unclear."
M.REPLY_INSTRUCTION = "It is NOT your turn. Someone spoke to you (see messages_for_you). You may answer with "
    .. "say (to everyone, or privately to one seat), write a note for yourself, or pass. Do not move anything."
M.MAX_HANDBACK_LINES = 4

local function chat_all(text)
    local f = rawget(_G, "printToAll")
    if type(f) == "function" then
        pcall(f, M.PREFIX .. text)
    else
        local p = rawget(_G, "print")
        if type(p) == "function" then p(M.PREFIX .. text) end
    end
end

local function chat_host(text)
    local p = rawget(_G, "print") -- host only (audit UI-8)
    if type(p) == "function" then p(M.PREFIX .. text) end
end

local function chat_to(colour, text)
    local f = rawget(_G, "printToColor")
    if type(colour) == "string" and type(f) == "function" then
        pcall(f, M.PREFIX .. text, colour)
    end
end

local function move_number(id)
    return type(id) == "string" and id:match("^m(%d+)$") or nil
end

--- Parse a chat line into a MeepleMesh command, or nil.
--   "!object"         -> { cmd = "object" }
--   "!object 3" / "!object m3" -> { cmd = "object", move = "m3" }
--   "!answer [Seat] text" -> { cmd = "answer", words = "..." }
--   "!done [Seat]"        -> { cmd = "done", seat = "Seat" | nil }  (a handed-off press happened, #89)
function M.parse_chat(message)
    if type(message) ~= "string" then return nil end
    local line = message:gsub("^%s+", ""):gsub("%s+$", "")
    local word, rest = line:match("^!(%a+)%s*(.*)$")
    if not word then return nil end
    word = word:lower()
    if word == "object" then
        if rest == "" then return { cmd = "object" } end
        local n = rest:match("^[mM]?(%d+)$")
        if not n then return { cmd = "object", bad = true } end
        return { cmd = "object", move = "m" .. n }
    elseif word == "answer" then
        return { cmd = "answer", words = rest }
    elseif word == "done" then
        local seat = rest:match("^(%a+)$")
        if rest ~= "" and not seat then return { cmd = "done", bad = true } end
        return { cmd = "done", seat = seat }
    end
    return nil
end

--- New generic mode. options: api (sdk/sandbox/reader api; default the live
-- TTS table), exec (sdk/sandbox/execute api; default execute.live_exec()),
-- seat_list (default the TTS colours), private_areas, labels (passed to the
-- sandbox adapter), rules (an sdk/connector/rules lookup; default a new one
-- on the Connector port of the panel settings), rules_client (tests: the
-- Connector client for that default lookup), max_actions_per_turn.
function M.new(options)
    options = options or {}
    local mode = { name = M.NAME }

    function mode.build(sections, api)
        local table_api = options.api or reader.live_api()
        local max_actions = options.max_actions_per_turn or M.MAX_ACTIONS_PER_TURN
        local seat_list = {}
        for i, s in ipairs(options.seat_list or seats.DEFAULT_SEATS) do seat_list[i] = s end
        local is_seat = {}
        for _, s in ipairs(seat_list) do is_seat[s] = true end

        local saved = type(sections.generic) == "table" and sections.generic or {}
        local active = is_seat[saved.active] and saved.active or nil
        local actions_this_turn = (type(saved.actions) == "number" and saved.actions >= 0
            and saved.actions % 1 == 0) and saved.actions or 0
        local paused_for_dispute = false
        local reply_pending = {}   -- seat -> true: one off-turn reply decision is due (#19)
        local taken = {}           -- seat -> talk sequence when a person took the seat over (#20)
        local last_kind = {}       -- seat -> kind seen on the last check
        for seat, n in pairs(type(saved.taken) == "table" and saved.taken or {}) do
            if is_seat[seat] and type(n) == "number" then taken[seat] = n end
        end
        local last_question = {}   -- seat -> filtered question text (memory only, rulebook topic)
        local disputes = {}        -- move id -> adjudication id (memory only)
        local button_rows, button_page, buttons_found = {}, 1, nil

        local state = assert(state_mod.new({ clock = api.clock }))
        local guard = assert(suppress_mod.new({ clock = api.clock }))
        local adapter -- forward: callbacks below run only after build
        local on_message -- forward (#18)

        local function render()
            if api.render then api.render() end
        end

        local function on_announce(text, info)
            info = type(info) == "table" and info or {}
            local line = text
            local n = move_number(info.move_id)
            if info.audience == "all" and n and info.verb ~= "objection" and info.verb ~= "accept"
                and info.verb ~= "revert" then
                line = line .. " (to object, type !object " .. n .. ")"
            end
            if info.audience == "all" then chat_all(line) else chat_host(line) end
        end

        local function on_question(q)
            if q.kind == "press" then
                -- #89: a press handed to a person. The button may check who
                -- pressed it, so whoever presses should do it as that seat.
                chat_all("The button may check who presses it: press it as " .. q.seat
                    .. " if you can (the host can change to " .. q.seat .. "), then type !done " .. q.seat .. ".")
                chat_host(q.seat .. "'s AI waits for a button press: when it is done, type !done " .. q.seat
                    .. " or answer it in the MeepleMesh panel; Skip if nobody presses it.")
                return
            end
            last_question[q.seat] = q.question
            if q.to == "players" then
                chat_all(q.seat .. "'s AI waits for an answer: type !answer " .. q.seat .. " <your answer>.")
            end
            chat_host(q.seat .. "'s AI asked a question: answer it or skip it in the MeepleMesh panel.")
        end

        -- A private say (#18): to a human seat, that player only; to an AI seat,
        -- its messages and (unless it was itself a reply) one reply decision.
        function on_message(m)
            local kind = api.seat_kind(m.to)
            if kind == "human" then
                local f = rawget(_G, "printToColor")
                if type(f) == "function" then
                    pcall(f, M.PREFIX .. m.from .. " (private, only you see this): " .. m.text, m.to)
                end
            elseif kind == "ai" and m.to ~= active and not m.reaction then
                reply_pending[m.to] = true
            end
            chat_host(m.from .. "'s AI sent " .. m.to .. " a private message.")
            if api.tick then api.tick() end
        end

        adapter = assert(sandbox.new({
            api = table_api,
            exec = options.exec or execute.live_exec(),
            guard = guard,
            active_seat = function() return active end,
            private_areas = options.private_areas,
            labels = options.labels,
            on_announce = on_announce,
            on_question = on_question,
            event_log = state:log(),
            seats = function()
                local out = {}
                for _, seat in ipairs(seat_list) do
                    if api.seat_kind(seat) ~= "empty" then out[#out + 1] = seat end
                end
                return out
            end,
            on_message = function(m) on_message(m) end,
        }))
        if sections.sandbox ~= nil then
            if not adapter.restore(sections.sandbox) then
                api.print(M.PREFIX .. "The saved generic-mode data could not be read; starting with fresh handles.")
            end
        end
        local hooks = adapter.dispute_hooks()
        local adjudicator = assert(adjudicate_mod.new({ state = state, adapter = hooks.adapter,
            on_revert = hooks.on_revert }))
        adapter.set_adjudicator(adjudicator)

        local g = {
            name = M.NAME,
            adapter = adapter,
            adjudicator = adjudicator,
            revision = state:counter(),
            state = state,
        }

        function g.seat_list()
            local copy = {}
            for i, s in ipairs(seat_list) do copy[i] = s end
            return copy
        end

        function g.seat_config(seat)
            return { schema = M.ACTION_SCHEMA, system_prompt = M.SYSTEM_PROMPT, color = seat }
        end

        -- Turn ---------------------------------------------------------------

        local function set_turn(seat, quiet)
            active = seat
            actions_this_turn = 0
            adapter.set_active_seat(seat)
            if not quiet then
                if seat then chat_all("It is now " .. seat .. "'s turn.") else chat_all("No seat has the turn now.") end
            end
        end

        --- Host control: whose turn it is (nil: no one).
        function g.set_active_seat(seat)
            if seat ~= nil and not is_seat[seat] then return nil, "unknown seat" end
            set_turn(seat, true)
            return true
        end

        function g.active_seat() return active end

        local function next_seat_after(seat)
            local start = 0
            for i, s in ipairs(seat_list) do if s == seat then start = i end end
            for k = 1, #seat_list do
                local s = seat_list[(start + k - 1) % #seat_list + 1]
                if api.seat_kind(s) ~= "empty" then return s end
            end
            return nil
        end

        -- Takeover and hand-back (#20): seen as a seat changing between AI and
        -- Human in the host panel (checked whenever the runtime asks for work).
        local function check_kinds()
            for _, seat in ipairs(seat_list) do
                local kind = api.seat_kind(seat)
                local was = last_kind[seat]
                last_kind[seat] = kind
                if was == "ai" and kind ~= "ai" then
                    taken[seat] = taken[seat] or adapter.talk_seq()
                    reply_pending[seat] = nil
                end
                if was ~= nil and was ~= "human" and kind == "human" and taken[seat] then
                    adapter.record_fact("A person now plays " .. seat .. " instead of the AI.", seat)
                    chat_all("A person now plays " .. seat .. "; the AI keeps its notes for later.")
                elseif was ~= "ai" and kind == "ai" and taken[seat] then
                    local lines = adapter.public_since(taken[seat])
                    local parts = {}
                    for i = math.max(1, #lines - M.MAX_HANDBACK_LINES + 1), #lines do
                        parts[#parts + 1] = (lines[i].kind == "fact" and "" or (lines[i].from .. ": ")) .. lines[i].text
                    end
                    adapter.add_note(seat, "A person played for you for a while. Since then"
                        .. (#parts > 0 and (": " .. table.concat(parts, " / ")) or " nothing was announced")
                        .. ". Look at the table before you act.", false)
                    adapter.record_fact("The AI plays " .. seat .. " again.", seat)
                    chat_all("The AI plays " .. seat .. " again; it was told what happened meanwhile.")
                    taken[seat] = nil
                end
            end
        end

        function g.pending()
            check_kinds()
            local out = {}
            if active ~= nil and actions_this_turn < max_actions then
                out[#out + 1] = { seat = active, kind = "turn", instruction = M.TURN_INSTRUCTION }
            end
            for _, seat in ipairs(seat_list) do
                if reply_pending[seat] and seat ~= active and api.seat_kind(seat) == "ai" then
                    out[#out + 1] = { seat = seat, kind = sandbox.REPLY_KIND, instruction = M.REPLY_INSTRUCTION }
                end
            end
            return out
        end

        -- After a successful AI action (queue event "applied").
        function g.on_applied(event)
            local action = type(event) == "table" and event.action or nil
            local params = type(action) == "table" and action.params or nil
            local verb = type(params) == "table" and params.verb or nil
            local seat = type(event) == "table" and event.seat or nil
            if seat then adapter.mark_seen(seat) end
            if type(action) == "table" and action.kind == sandbox.REPLY_KIND then
                reply_pending[seat] = nil
                return
            end
            if seat ~= active then return end
            if verb == "end_turn" or verb == "pass" then
                set_turn(next_seat_after(active))
            else
                actions_this_turn = actions_this_turn + 1
                if actions_this_turn >= max_actions then
                    chat_host(tostring(active) .. "'s AI made " .. max_actions .. " actions this turn and waits: "
                        .. "press Continue or Next seat in the MeepleMesh panel.")
                end
            end
        end

        -- Questions ----------------------------------------------------------

        local function retry_decision(decision_id)
            local agents = api.agents()
            if agents and decision_id then agents:retry(decision_id) end
        end

        local function answer(seat, text, from)
            local ok, decision_or_why = adapter.answer(seat, text, from)
            if not ok then return nil, "Could not answer: " .. tostring(decision_or_why) end
            retry_decision(decision_or_why)
            return true
        end

        -- A decision waiting for an answer is not retried by Start AI / Retry.
        function g.hold_retry(decision_id)
            for _, q in ipairs(adapter.pending_questions()) do
                if q.decision_id == decision_id then return true end
            end
            return false
        end

        -- Host chat line for a decision that waits for the host.
        function g.awaiting_text(event)
            if g.hold_retry(event.decision_id) then return false end -- on_question said it
            local seat = type(event.seat) == "string" and event.seat or nil
            if event.reason == "apply_failed" then
                return (seat and (seat .. "'s AI action") or "An AI action")
                    .. " could not be carried out; see the MeepleMesh panel, then Retry AI move or Next seat."
            end
            return agent_messages.awaiting(seat, event.reason)
        end

        -- Objections ---------------------------------------------------------

        local function pause_for_dispute()
            local agents = api.agents()
            if agents and not agents:status().paused then
                agents:pause()
                paused_for_dispute = true
            end
        end

        local function latest_move()
            local moves = adapter.recent_moves()
            for i = #moves, 1, -1 do
                if moves[i].state == "done" or moves[i].state == "disputed" then return moves[i] end
            end
            return nil
        end

        local function object(move_id, player)
            local id, why = adapter.object(move_id, player)
            if not id then return nil, "Could not object: " .. tostring(why) end
            disputes[move_id] = id
            pause_for_dispute()
            return id
        end

        local function revert(move_id)
            local dispute = disputes[move_id]
            if dispute and adjudicator:revert(dispute) then
                disputes[move_id] = nil
                return true
            end
            local report, why = adapter.revert_move(move_id, "host reverted")
            if not report then return nil, "Could not revert: " .. tostring(why) end
            return true
        end

        -- Settle after a host UI action: disputes resolved -> AI goes on.
        function g.on_ui_settle()
            for move_id, dispute in pairs(disputes) do
                local still = false
                for _, item in ipairs(adjudicator:pending()) do
                    if item.id == dispute then still = true end
                end
                if not still then disputes[move_id] = nil end
            end
            if paused_for_dispute and adjudicator:count() == 0 then
                paused_for_dispute = false
                local agents = api.agents()
                if agents then agents:resume() end
            end
        end

        --- A chat line from a player (mod/controller.lua onChat, UNVERIFIED in
        -- an object script). Handles "!object [N]" and "!answer [Seat] text".
        function g.on_chat(message, colour)
            local c = M.parse_chat(message)
            if not c then
                -- Ordinary chat (#93): table talk for every seat; "@Seat ..." also
                -- reaches that seat (a reply decision when it is an AI off its turn).
                if type(colour) == "string" and is_seat[colour] then
                    local to = adapter.record_chat(colour, message)
                    if to and to ~= active and api.seat_kind(to) == "ai" then
                        reply_pending[to] = true
                        if api.tick then api.tick() end
                    end
                end
                return false
            end
            if type(colour) ~= "string" or colour == "" or colour == "Grey" then
                return true -- spectators: ignored
            end
            if c.cmd == "object" then
                if c.bad then
                    chat_to(colour, "Type !object for the latest AI move, or !object N for move N.")
                    return true
                end
                local move = c.move and { id = c.move } or latest_move()
                if not move then
                    chat_to(colour, "There is no AI move to object to.")
                    return true
                end
                local ok, why = object(move.id, colour)
                if not ok then chat_to(colour, tostring(why)) end
            elseif c.cmd == "done" then
                local open = {}
                for _, q in ipairs(adapter.pending_questions()) do
                    if q.kind == "press" and (c.seat == nil or q.seat:lower() == c.seat:lower()) then
                        open[#open + 1] = q
                    end
                end
                if c.bad or #open ~= 1 then
                    chat_to(colour, (not c.bad and #open == 0) and "No AI seat waits for a button press."
                        or "Type !done <Seat> for the seat whose button you pressed.")
                    return true
                end
                local ok, decision_or_why = adapter.press_done(open[1].seat, colour)
                if ok then
                    chat_all(colour .. " pressed the button for " .. open[1].seat .. ".")
                    retry_decision(decision_or_why)
                else
                    chat_to(colour, "Could not confirm: " .. tostring(decision_or_why))
                end
            elseif c.cmd == "answer" then
                local open = {}
                for _, q in ipairs(adapter.pending_questions()) do
                    if q.to == "players" then open[#open + 1] = q end
                end
                local first, rest = c.words:match("^(%S+)%s+(.+)$")
                local target, text = nil, c.words
                for _, q in ipairs(open) do
                    if first and q.seat:lower() == first:lower() then target, text = q, rest end
                end
                if not target and #open == 1 then target = open[1] end
                if not target then
                    chat_to(colour, #open == 0 and "No AI question to the table is open."
                        or "Several AI seats asked: type !answer <Seat> <your answer>.")
                    return true
                end
                local ok, why = answer(target.seat, text, colour)
                if ok then
                    chat_all(colour .. " answered " .. target.seat .. "'s question.")
                else
                    chat_to(colour, tostring(why))
                end
            end
            render()
            return true
        end

        -- Rulebook (#9, #15) -------------------------------------------------

        local function connector_port()
            local panel = api.panel and api.panel()
            local cfg = panel and panel.config
            if type(cfg) ~= "table" or cfg.mode ~= "connector" then return nil end
            return client_mod.parse_base_url(cfg.base_url) or client_mod.DEFAULT_PORT
        end

        local lookup = options.rules or rules_mod.new({ port = connector_port, client = options.rules_client })

        -- Generic topic only: the seat's last question, else "turn". Never a
        -- game word and never the seat's private view.
        local function rules_topic(seat, _decision)
            if connector_port() == nil then return nil end -- no Connector, no rulebook
            local q = adapter.pending_question(seat)
            if q and q.kind == "press" then q = nil end -- a hand-off is no rules topic
            local words = q and q.question or last_question[seat]
            if type(words) == "string" and words:find("%w") then return words end
            return "turn"
        end

        g.rules_for = lookup:rules_for_hook(rules_topic)

        -- Buttons ------------------------------------------------------------

        -- A button row's key: its label, or its 0-based index when it has
        -- no label (#90).
        local function is_allowed(guid, key)
            return adapter.button_mode(guid, key) ~= nil
        end

        local function scan_buttons()
            local records = reader.read(table_api)
            local function public(r) return observe_mod.is_public(r, options.private_areas) end
            adapter.handles:sync(records, public)
            button_rows = {}
            for _, r in ipairs(records) do
                if type(r.buttons) == "table" and #r.buttons > 0 and public(r) then
                    local handle = adapter.handles:handle(r.guid) or r.guid
                    for i, b in ipairs(r.buttons) do
                        if type(b) == "string" then b = { label = b, index = i - 1 } end
                        button_rows[#button_rows + 1] = { guid = r.guid, handle = handle,
                            key = b.label or b.index, label = "#" .. tostring(b.index) .. " "
                            .. describe_mod.button_words(b) }
                    end
                end
            end
            table.sort(button_rows, function(a, b)
                if a.handle ~= b.handle then return a.handle < b.handle end
                return a.label < b.label
            end)
            buttons_found = #button_rows
            button_page = 1
            return true
        end

        local function pages()
            return math.max(1, math.ceil(#button_rows / generic_section.BUTTON_ROWS))
        end

        local function button_at(row)
            return button_rows[(button_page - 1) * generic_section.BUTTON_ROWS + row]
        end

        -- Panel ---------------------------------------------------------------

        local function status()
            local agents = api.agents()
            if not agents then return nil end
            local s = agents:status()
            local turn
            if active then
                local kind = api.seat_kind(active)
                turn = "Whose turn: " .. active .. " (" .. (kind == "ai" and "AI" or kind == "human" and "Human"
                    or "Empty") .. ")"
                if kind == "ai" then turn = turn .. ", " .. actions_this_turn .. " of " .. max_actions .. " actions" end
            else
                turn = "Whose turn: no one. Press Next seat to give a seat the turn."
            end
            local panel = api.panel()
            local ready, reasons = true, nil
            if panel then ready, reasons = panel:can_start() end
            local any_ai = false
            for _, seat in ipairs(seat_list) do
                if api.seat_kind(seat) == "ai" then any_ai = true end
            end
            local held = 0
            for _, id in ipairs(s.awaiting) do if g.hold_retry(id) then held = held + 1 end end
            local ai, level = "AI running.", "info"
            if not any_ai then
                ai = "No AI seat: set a seat to AI above."
            elseif paused_for_dispute and s.paused then
                ai, level = "AI paused until the disputed moves are settled.", "warning"
            elseif not ready then
                ai, level = "AI can't start yet: " .. tostring(reasons and reasons[1] or "check the settings above")
                    .. ".", "error"
            elseif held > 0 then
                ai, level = "An AI seat waits for the answer to its question (below).", "warning"
            elseif s.paused and #s.awaiting > 0 then
                ai, level = "AI paused. An AI action did not go through: press Start AI to ask the model again.",
                    "warning"
            elseif s.paused then
                ai, level = "AI ready: press Start AI to let the AI seats play.", "warning"
                if panel and panel.paused_ready_text then ai, level = panel:paused_ready_text() end
            elseif #s.awaiting > 0 then
                ai, level = "An AI action could not be carried out: Retry AI move, or Next seat.", "error"
            elseif active and actions_this_turn >= max_actions then
                ai, level = active .. " reached " .. max_actions .. " actions this turn: Continue or Next seat.",
                    "warning"
            elseif s.current then
                local endpoint = panel and host_panel_mod.endpoint_label(panel.config and panel.config.base_url)
                ai = agent_messages.thinking(s.current.seat, s.current.waited_s, endpoint)
            end
            return {
                turn = turn, ai = ai, ai_level = level, ai_running = not s.paused,
                can_retry = not s.paused and #s.awaiting > held,
                can_continue = active ~= nil and actions_this_turn >= max_actions,
                error = adapter.last_error(),
            }
        end

        local controls = {
            status = status,
            questions = function() return adapter.pending_questions() end,
            moves = function()
                local list, out = adapter.recent_moves(), {}
                for i = #list, 1, -1 do out[#out + 1] = list[i] end
                return out
            end,
            buttons = function()
                local rows = {}
                for i = 1, generic_section.BUTTON_ROWS do
                    local b = button_at(i)
                    if b then
                        local m = adapter.button_mode(b.guid, b.key)
                        rows[i] = { text = b.handle .. ": " .. b.label, allowed = m ~= nil,
                            direct = m == sandbox.DIRECT }
                    end
                end
                return { rows = rows, page = button_page, pages = pages(), found = buttons_found }
            end,
            next_seat = function()
                set_turn(next_seat_after(active))
                api.tick()
                return true
            end,
            clear_turn = function()
                set_turn(nil)
                api.tick()
                return true
            end,
            toggle_ai = function()
                local agents = api.agents()
                if agents and agents:status().paused then paused_for_dispute = false end
                api.toggle_ai()
                return true
            end,
            retry = function()
                api.retry_ai()
                return true
            end,
            continue_turn = function()
                actions_this_turn = 0
                api.tick()
                return true
            end,
            answer = answer,
            skip = function(seat)
                local ok, decision_or_why = adapter.skip_question(seat)
                if not ok then return nil, "Could not skip: " .. tostring(decision_or_why) end
                retry_decision(decision_or_why)
                return true
            end,
            object = object,
            revert = revert,
            scan_buttons = scan_buttons,
            toggle_button = function(row)
                local b = button_at(row)
                if not b then return nil, "No button in that row." end
                if is_allowed(b.guid, b.key) then
                    adapter.disallow_button(b.guid, b.key)
                    return true
                end
                local ok, why = adapter.allow_button(b.guid, b.key)
                if not ok then return nil, "Could not allow: " .. tostring(why) end
                return true
            end,
            -- #89: switch an allowed button between "a person presses it"
            -- (default) and "the AI presses it directly" (the panel's
            -- per-row "Ask a person" / "AI presses" button).
            toggle_button_direct = function(row)
                local b = button_at(row)
                if not b then return nil, "No button in that row." end
                local m = adapter.button_mode(b.guid, b.key)
                local ok, why = adapter.allow_button(b.guid, b.key,
                    m == sandbox.DIRECT and sandbox.HANDOFF or sandbox.DIRECT)
                if not ok then return nil, "Could not change: " .. tostring(why) end
                return true
            end,
            next_button_page = function()
                button_page = button_page % pages() + 1
                return true
            end,
        }
        g.controls = controls

        function g.sections()
            return {
                adjudication_section.new({ get_queue = function() return adjudicator end }),
                generic_section.new({ game = controls }),
            }
        end

        function g.serialize(out)
            out.sandbox = adapter.serialize()
            out.generic = { version = M.SAVE_VERSION, active = active, actions = actions_this_turn,
                taken = next(taken) and taken or nil }
        end

        function g.on_object_event(kind, player_color, object_ref, old_guid)
            if kind == "onObjectDrop" and object_ref ~= nil and type(player_color) == "string"
                and is_seat[player_color] then
                -- #20: a person's move is a public fact the AI seats see in table talk.
                local guid = tts_api.call(object_ref, "getGUID")
                if type(guid) == "string" then adapter.human_move(player_color, guid) end
                return
            end
            if kind ~= "onObjectStateChange" or object_ref == nil or type(old_guid) ~= "string" then return end
            local guid = tts_api.call(object_ref, "getGUID")
            if type(guid) == "string" then adapter.on_state_change(old_guid, guid) end
        end

        function g.dispose()
            if lookup.clear then lookup:clear() end
        end

        return g
    end

    return mode
end

return M
