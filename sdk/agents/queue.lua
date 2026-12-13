-- sdk/agents/queue.lua: the agent decision queue (issue #5).
--
--   local queue_mod = require("sdk.agents.queue")
--   local q = queue_mod.new({ adapter = adapter, revision = rev, on_event = fn })
--   q:add_seat("Red", { provider = p, schema = action_schema, color = "Red" })
--   local id = q:enqueue({ seat = "Red", kind = "turn", instruction = "Take your turn." })
--   q:pause() / q:resume() / q:cancel(id) / q:pause_seat("Red") / q:invalidate("load")
--
-- Contract (full description in docs/developer/agents.md):
--   * One authoritative decision at a time (`current`). Two FIFO lanes: the
--     priority lane (reserved for reaction windows) is served first.
--   * Each model request is tagged { request_id, seat, decision_id,
--     expected_revision, idempotency_key, epoch, attempt }. A reply is used
--     only if its tag is the live request of the current decision in the
--     current epoch; anything else (late, duplicate, cancelled, from before a
--     restore) is discarded without touching the game or the queue.
--   * Decision timeouts are Lua timers (audit D7). A late reply after a
--     timeout is ignored even if the transport could not be cancelled.
--   * Invalid or malformed actions are retried with validation feedback up to
--     max_invalid_retries; timeouts and provider failures up to
--     max_failure_retries. On exhaustion the seat pauses and the decision
--     waits for a human (submit_human) or a retry; other seats continue, so
--     the queue never hangs.
--   * Prompts are built only by sdk/security/observation.lua from
--     adapter.observe(seat) and, when present, adapter.legalActions(seat).
--     Nothing here takes a state table.
--   * Adapter contract (issue #64: game-agnostic by default): observe(seat)
--     and apply(envelope) ("carry out the action") are REQUIRED;
--     legalActions(seat) and validate(seat, envelope, revision) are OPTIONAL
--     adapter features. Without validate, an action (model or human) is
--     checked only against the seat's action schema (sdk/providers/schema,
--     again here even though the provider checks it too) and the structural
--     checks below (revision, idempotency); it is then applied and recorded.
--     Illegal moves are for the humans at the table to dispute.
--   * The optional rules_for(seat, { id, kind, instruction }) hook (issue #9)
--     may return bounded rulebook excerpts, a list of { heading?, text }. The
--     hook sees only the seat and those decision fields, never the state or
--     the observation, and the rulebook text is untrusted: build_messages
--     frames it as reference only and sanitises/bounds it.
--   * Before applying, the revision must still equal the expected revision
--     and the idempotency key must be new. The queue bumps the counter
--     (sdk/state/revision.lua) after every applied action; when an adapter
--     applies through a state transaction (sdk/state/state.lua, #6) the
--     transaction owns the bump instead (see sdk/state/README.md).

local session_mod = require("sdk.agents.session")
local tts_api = require("sdk.tts_api")
local agent_log = require("sdk.agents.log")
local observation = require("sdk.security.observation")
local redact = require("sdk.security.redact")
local codec = require("sdk.providers.codec")
local schema_mod = require("sdk.providers.schema")

local M = {}

M.MAX_INSTRUCTION = 2000
M.MAX_APPLIED_KEYS = 500

-- Provider error classes that mean "the answer was unusable": retried with feedback.
local INVALID_CLASSES = { malformed = true, empty = true, refusal = true }
-- Provider error classes worth another request (the provider already retried them).
local FAILURE_CLASSES = { network = true, timeout = true, rate_limit = true, server = true }

local Queue = {}
Queue.__index = Queue

local function default_timer()
    local wait = rawget(_G, "Wait")
    if type(tts_api.field(wait, "time")) ~= "function" then return nil end -- userdata in TTS
    return {
        after = function(seconds, fn) return wait.time(fn, seconds) end,
        cancel = function(id) if id ~= nil and type(wait.stop) == "function" then wait.stop(id) end end,
    }
end

local function default_clock()
    local time = rawget(_G, "Time")
    local now = tts_api.field(time, "time") -- Time is userdata in TTS
    if type(now) == "number" then return now end
    return os.time()
end

--- New queue. Returns (queue) or raises on a programming error.
-- options: adapter (observe and apply required; legalActions and validate
-- optional, see the contract above), revision
-- (get/bump/set; see sdk/state/revision.lua), on_event(event) (optional),
-- log (sdk/agents/log.lua instance, optional), timer ({ after(seconds, fn) -> id,
-- cancel(id) }, default TTS Wait; false = no decision timeouts), clock() (seconds, default Time.time/os.time),
-- rules_for(seat, { id, kind, instruction }) (optional; returns a list of
-- { heading?, text } rulebook excerpts for the prompt, or nothing; untrusted).
function M.new(options)
    options = options or {}
    local adapter = options.adapter
    assert(type(adapter) == "table", "queue needs an adapter")
    for _, f in ipairs({ "observe", "apply" }) do
        assert(type(adapter[f]) == "function", "adapter needs " .. f .. "()")
    end
    for _, f in ipairs({ "legalActions", "validate" }) do
        assert(adapter[f] == nil or type(adapter[f]) == "function",
            "adapter " .. f .. " must be a function or absent")
    end
    local timer = options.timer
    if timer == nil then timer = default_timer() elseif timer == false then timer = nil end
    local rev = options.revision
    assert(type(rev) == "table" and type(rev.get) == "function" and type(rev.bump) == "function",
        "queue needs a revision with get() and bump()")
    local rules_for = options.rules_for
    assert(rules_for == nil or type(rules_for) == "function", "queue needs rules_for() or nil")
    return setmetatable({
        adapter = adapter,
        revision = rev,
        on_event = options.on_event,
        log = options.log or agent_log.new({ clock = options.clock }),
        timer = timer,
        clock = options.clock or default_clock,
        rules_for = rules_for,
        sessions = {},
        lanes = { priority = {}, normal = {} },
        decisions = {},   -- id -> decision (pending, in flight or awaiting a human)
        awaiting = {},    -- ids, oldest first
        applied = {},     -- idempotency key -> true
        applied_order = {},
        current = nil,
        paused = false,
        epoch = 1,
        next_decision = 0,
        next_request = 0,
        pumping = false,
        repump = false,
    }, Queue)
end

-- Events ------------------------------------------------------------------

function Queue:emit(event)
    if self.on_event then pcall(self.on_event, event) end
end

function Queue:note(decision, event_type, fields)
    fields = fields or {}
    local seat = decision and decision.seat or fields.seat
    fields.decision_id = fields.decision_id or (decision and decision.id)
    self.log:record(seat, event_type, fields)
    local event = { type = event_type, seat = seat }
    for k, v in pairs(fields) do event[k] = v end
    self:emit(event)
end

-- Seats -------------------------------------------------------------------

--- Register a seat. Returns (session) or (nil, reason).
function Queue:add_seat(seat, config)
    if self.sessions[seat] then return nil, "seat already registered" end
    local s, err = session_mod.new(seat, config)
    if not s then return nil, err end
    self.sessions[seat] = s
    return s
end

function Queue:session(seat)
    return self.sessions[seat]
end

--- Attach a provider to a seat (e.g. after load). Starts work if possible.
function Queue:set_provider(seat, provider)
    local s = assert(self.sessions[seat], "unknown seat")
    s:set_provider(provider)
    self:pump()
end

--- Change a seat's decision timeout (seconds per attempt). Applies from the
-- next attempt; the one in flight keeps its timer. Returns true or (false, reason).
function Queue:set_timeout(seat, seconds)
    local s = assert(self.sessions[seat], "unknown seat")
    return s:set_timeout(seconds)
end

-- Enqueue -----------------------------------------------------------------

--- Queue a decision. spec: seat (string, registered), kind (string, default
-- "decision"), instruction (string <= 2000 chars, optional; sent only in this
-- seat's prompt and saved with pending decisions, so keep other seats' private
-- data out of it), timeout_s (number, optional), priority (boolean: reaction
-- window lane). Returns (decision_id) or (nil, reason).
function Queue:enqueue(spec)
    if type(spec) ~= "table" then return nil, "spec must be a table" end
    local allowed = { seat = true, kind = true, instruction = true, timeout_s = true, priority = true }
    for k in pairs(spec) do
        if not allowed[k] then return nil, "unsupported field " .. tostring(k) end
    end
    if not self.sessions[spec.seat] then return nil, "unknown seat" end
    local kind = spec.kind or "decision"
    if type(kind) ~= "string" or #kind > 64 then return nil, "kind must be a short string" end
    if spec.instruction ~= nil and (type(spec.instruction) ~= "string" or #spec.instruction > M.MAX_INSTRUCTION) then
        return nil, "instruction must be a string of at most 2000 characters"
    end
    if spec.timeout_s ~= nil and (type(spec.timeout_s) ~= "number" or spec.timeout_s <= 0 or spec.timeout_s > 3600) then
        return nil, "timeout_s must be in (0, 3600]"
    end
    if spec.priority ~= nil and type(spec.priority) ~= "boolean" then return nil, "priority must be a boolean" end

    self.next_decision = self.next_decision + 1
    local d = {
        id = "d" .. self.next_decision,
        seat = spec.seat,
        kind = kind,
        instruction = spec.instruction,
        timeout_s = spec.timeout_s,
        priority = spec.priority == true,
        state = "pending",
        invalid = 0,
        failures = 0,
        feedback = {},
    }
    self.decisions[d.id] = d
    local lane = d.priority and self.lanes.priority or self.lanes.normal
    lane[#lane + 1] = d
    self:note(d, "queued", { kind = kind, source = d.priority and "priority" or "fifo" })
    self:pump()
    return d.id
end

-- Scheduling --------------------------------------------------------------

function Queue:eligible(d)
    local s = self.sessions[d.seat]
    return s ~= nil and not s.paused and s.provider ~= nil
end

function Queue:take_next()
    for _, lane in ipairs({ self.lanes.priority, self.lanes.normal }) do
        for i, d in ipairs(lane) do
            if self:eligible(d) then
                table.remove(lane, i)
                return d
            end
        end
    end
    return nil
end

--- Start the next eligible decision if none is in flight. Called
-- automatically; safe to call any time. Re-entrant calls (from synchronous
-- replies) are folded into a loop instead of recursing.
function Queue:pump()
    if self.pumping then
        self.repump = true
        return
    end
    self.pumping = true
    repeat
        self.repump = false
        if not self.paused and not self.current then
            local d = self:take_next()
            if d then
                local ok = pcall(self.start, self, d)
                if not ok and d.state == "in_flight" then
                    self:await_human(d, "internal_error")
                end
            end
        end
    until not self.repump
    self.pumping = false
end

function Queue:start(d)
    d.state = "in_flight"
    self.current = d
    if d.expected_revision == nil then
        d.expected_revision = self.revision:get()
        d.idempotency_key = d.seat .. ":" .. d.id .. ":r" .. tostring(d.expected_revision)
    elseif self.revision:get() ~= d.expected_revision then
        self:finish(d, "stale", { reason = "revision_changed" })
        return
    end
    self:send(d)
end

function Queue:clear_request(d)
    if d.timer_id ~= nil and self.timer then pcall(self.timer.cancel, d.timer_id) end
    d.timer_id = nil
    local handle = d.handle
    d.handle = nil
    d.request = nil
    if handle and type(handle.cancel) == "function" then pcall(handle.cancel) end
end

function Queue:is_live(tag)
    local d = self.current
    return d ~= nil and d.state == "in_flight" and d.request == tag and tag.epoch == self.epoch
end

-- Send the next attempt of `d`. Errors (adapter or provider misuse) put the
-- decision in front of a human instead of escaping into a TTS callback.
function Queue:send(d)
    local ok = pcall(self.send_attempt, self, d)
    if not ok and self.current == d and d.state == "in_flight" then
        self:await_human(d, "internal_error")
    end
end

-- Cheap shape check for a rules_for() result (issue #9) so a malformed hook
-- output cannot make build_messages raise (which would hand the decision to a
-- human): every item must be a table with a string text and a heading that is
-- nil or a string.
local function usable_rules(r)
    if type(r) ~= "table" then return false end
    for _, item in ipairs(r) do
        if type(item) ~= "table" or type(item.text) ~= "string"
            or not (item.heading == nil or type(item.heading) == "string") then
            return false
        end
    end
    return true
end

function Queue:send_attempt(d)
    local s = self.sessions[d.seat]
    local view = observation.capture(self.adapter, d.seat)
    if not view then
        self:await_human(d, "observe_failed")
        return
    end
    -- Optional, untrusted rulebook excerpts (issue #9). The hook receives only
    -- the seat and this decision's id/kind/instruction, never the state.
    local rules = nil
    if self.rules_for then
        local ok, r = pcall(self.rules_for, d.seat, { id = d.id, kind = d.kind, instruction = d.instruction })
        if ok and usable_rules(r) then rules = r end
    end
    local messages = observation.build_messages(view, {
        system_prompt = s.system_prompt,
        kind = d.kind,
        instruction = d.instruction,
        feedback = d.feedback,
        memory = s:memory(),
        rules = rules,
    })

    self.next_request = self.next_request + 1
    local tag = {
        request_id = "q" .. self.next_request,
        seat = d.seat,
        decision_id = d.id,
        expected_revision = d.expected_revision,
        idempotency_key = d.idempotency_key,
        epoch = self.epoch,
        attempt = d.invalid + d.failures + 1,
    }
    d.request = tag
    d.started_at = self.clock()
    local timeout_s = d.timeout_s or s.timeout_s
    if self.timer then
        d.timer_id = self.timer.after(timeout_s, function() self:on_timeout(tag) end)
    end
    self:note(d, "request", { request_id = tag.request_id, attempt = tag.attempt,
        expected_revision = tag.expected_revision, epoch = tag.epoch })

    local opts = { schema = s.schema }
    if s.provider_retries ~= nil then opts.max_retries = s.provider_retries end
    local handle = s.provider:request(messages, opts, function(result) self:on_result(tag, result) end)
    -- A synchronous reply may already have moved on; keep the handle only if
    -- this request is still the live one.
    if d.request == tag then d.handle = handle end
end

local function envelope_of(d, params)
    return {
        id = d.id,
        actor = d.seat,
        kind = d.kind,
        expected_revision = d.expected_revision,
        idempotency_key = d.idempotency_key,
        params = params,
    }
end

-- Replies -----------------------------------------------------------------

function Queue:discard(tag, reason)
    self.log:record(tag.seat, "discarded", { decision_id = tag.decision_id, request_id = tag.request_id,
        reason = reason, epoch = tag.epoch })
    self:emit({ type = "discarded", seat = tag.seat, decision_id = tag.decision_id,
        request_id = tag.request_id, reason = reason })
end

function Queue:on_timeout(tag)
    if not self:is_live(tag) then return end
    local d = self.current
    d.timer_id = nil -- fired
    self:clear_request(d)
    self:note(d, "timeout", { request_id = tag.request_id, attempt = tag.attempt })
    self:failure(d, "timeout")
end

function Queue:on_result(tag, result)
    if not self:is_live(tag) then
        local reason = tag.epoch ~= self.epoch and "invalidated" or "late_or_duplicate"
        self:discard(tag, reason)
        return
    end
    local d = self.current
    local latency = math.floor((self.clock() - (d.started_at or self.clock())) * 1000 + 0.5)
    self:clear_request(d)
    if self.revision:get() ~= d.expected_revision then
        self:finish(d, "stale", { reason = "revision_changed", request_id = tag.request_id })
        return
    end
    if type(result) ~= "table" then
        self:failure(d, "network")
        return
    end
    if not result.ok then
        local err = type(result.error) == "table" and result.error or {}
        local class = tostring(err.class or "network")
        self:note(d, "provider_error", { request_id = tag.request_id, class = class, latency_ms = latency })
        if INVALID_CLASSES[class] then
            self:invalid(d, err.details or err.message or class)
        elseif FAILURE_CLASSES[class] then
            self:failure(d, class)
        else
            self:await_human(d, class) -- auth, invalid_config: retrying cannot help
        end
        return
    end
    if type(result.action) ~= "table" then
        self:invalid(d, "no action was submitted in the required format")
        return
    end
    self:note(d, "reply", { request_id = tag.request_id, latency_ms = latency, source = result.source })
    local envelope = envelope_of(d, result.action)
    local ok, valid, reason = self:check(d, envelope)
    if not ok then
        self:await_human(d, "validate_failed")
        return
    end
    if not valid then
        self:invalid(d, reason or "illegal action")
        return
    end
    self:commit(d, envelope, "model")
end

-- Check an envelope before commit. With adapter.validate: exactly the old
-- behaviour (validate decides). Without it (generic mode): only the seat's
-- action schema. Returns (ok, valid, reason) like pcall(validate, ...):
-- ok == false means the check itself raised.
function Queue:check(d, envelope)
    if self.adapter.validate then
        return pcall(self.adapter.validate, d.seat, envelope, d.expected_revision)
    end
    local s = self.sessions[d.seat]
    local ok, valid, problems = pcall(schema_mod.validate, s.schema, envelope.params)
    if not ok then return false end
    if not valid then
        return true, false, "the action does not match the action schema: "
            .. tostring(type(problems) == "table" and problems[1] or "invalid")
    end
    return true, true
end

local function feedback_text(reason)
    if type(reason) == "table" then
        local parts = {}
        for i, v in ipairs(reason) do
            if i > 5 then break end
            parts[#parts + 1] = tostring(v)
        end
        reason = table.concat(parts, "; ")
    end
    return redact.text(reason, nil, observation.LIMITS.max_feedback)
end

function Queue:invalid(d, reason)
    d.invalid = d.invalid + 1
    -- The reason text is seat-private (it may describe the seat's own hand):
    -- it goes only into this seat's next prompt, never into logs or events.
    self:note(d, "invalid", { attempt = d.invalid })
    if d.invalid > self.sessions[d.seat].max_invalid_retries then
        self:await_human(d, "invalid_exhausted")
        return
    end
    d.feedback[#d.feedback + 1] = feedback_text(reason)
    self:send(d)
end

function Queue:failure(d, class)
    d.failures = d.failures + 1
    if d.failures > self.sessions[d.seat].max_failure_retries then
        local reason = "provider_failed"
        if class == "timeout" then
            reason = "timeout_exhausted"
        elseif class == "rate_limit" then
            reason = "rate_limited" -- HTTP 429: the service answered, it is busy
        end
        self:await_human(d, reason)
        return
    end
    self:send(d)
end

function Queue:remember_applied(key)
    self.applied[key] = true
    self.applied_order[#self.applied_order + 1] = key
    while #self.applied_order > M.MAX_APPLIED_KEYS do
        self.applied[table.remove(self.applied_order, 1)] = nil
    end
end

-- Returns true, or false plus a reason code (no mutation on failure).
function Queue:commit(d, envelope, source)
    if self.applied[envelope.idempotency_key] then
        self:finish(d, "duplicate", { source = source })
        return false, "duplicate"
    end
    if self.revision:get() ~= envelope.expected_revision then
        self:finish(d, "stale", { reason = "revision_changed", source = source })
        return false, "stale"
    end
    local ok, applied = pcall(self.adapter.apply, envelope)
    if not ok or applied == false then
        self:await_human(d, "apply_failed")
        return false, "apply_failed"
    end
    self:remember_applied(envelope.idempotency_key)
    local new_revision = self.revision:bump()
    local summary = codec.encode(envelope.params)
    if summary then self.sessions[d.seat]:remember(d.kind .. ": " .. summary) end
    self:finish(d, "applied", { source = source, revision = new_revision, action = envelope })
    return true
end

-- Terminal states and human hand-off ---------------------------------------

local function remove_from(list, d)
    for i, x in ipairs(list) do
        if x == d then
            table.remove(list, i)
            return true
        end
    end
    return false
end

function Queue:detach(d)
    if self.current == d then
        self:clear_request(d)
        self.current = nil
    end
    remove_from(self.lanes.priority, d)
    remove_from(self.lanes.normal, d)
    for i, id in ipairs(self.awaiting) do
        if id == d.id then
            table.remove(self.awaiting, i)
            break
        end
    end
end

-- outcome: applied | stale | duplicate | cancelled
function Queue:finish(d, outcome, fields)
    local was_awaiting = d.state == "awaiting_human"
    self:detach(d)
    d.state = outcome
    -- A seat paused only because this decision waited for the host is free
    -- again once the decision is gone (cancelled, or the move was made
    -- another way); otherwise it would never be asked again.
    self:release_seat(d.seat, was_awaiting)
    self.decisions[d.id] = nil
    fields = fields or {}
    local action = fields.action
    fields.action = nil
    self.log:record(d.seat, outcome, { decision_id = d.id, source = fields.source, reason = fields.reason,
        revision = fields.revision, request_id = fields.request_id })
    local event = { type = outcome, seat = d.seat, decision_id = d.id }
    for k, v in pairs(fields) do event[k] = v end
    -- The applied action can be seat-private (e.g. a hidden card); it is in
    -- the event for the orchestrator, never in the log.
    event.action = action
    self:emit(event)
    self:pump()
end

-- Unpause `seat` if it was paused only for a decision waiting for the host
-- and none is waiting any more. `was_awaiting`: the decision that just
-- ended was one of those.
function Queue:release_seat(seat, was_awaiting)
    local s = self.sessions[seat]
    if was_awaiting and s and s.pause_reason == "awaiting_human" and not self:has_awaiting(seat) then
        s.paused = false
        s.pause_reason = nil
    end
end

function Queue:await_human(d, reason)
    self:detach(d)
    d.state = "awaiting_human"
    d.reason = reason
    self.awaiting[#self.awaiting + 1] = d.id
    local s = self.sessions[d.seat]
    if s and not s.paused then
        s.paused = true
        s.pause_reason = "awaiting_human"
    end
    self:note(d, "awaiting_human", { reason = reason })
    self:pump()
end

--- Apply a human decision for `decision_id` (awaiting a human, or pending:
-- manual override). The action is validated against the CURRENT revision
-- (by adapter.validate when present, else only against the action schema).
-- Returns true, or false plus a reason ("unknown_decision", "in_flight",
-- "invalid", "stale", "duplicate", "apply_failed", ...). On "invalid" the
-- decision keeps waiting.
function Queue:submit_human(decision_id, params)
    local d = self.decisions[decision_id]
    if not d then return false, "unknown_decision" end
    if d.state == "in_flight" then return false, "in_flight" end
    if type(params) ~= "table" then return false, "invalid" end
    local copy, err = observation.plain_copy(params)
    if not copy then return false, "invalid", err end
    d.expected_revision = self.revision:get()
    d.idempotency_key = d.seat .. ":" .. d.id .. ":r" .. tostring(d.expected_revision)
    local envelope = envelope_of(d, copy)
    local ok, valid, reason = self:check(d, envelope)
    if not ok then return false, "validate_failed" end
    if not valid then return false, "invalid", reason end
    local s = self.sessions[d.seat]
    local committed, why = self:commit(d, envelope, "human")
    if committed and s.pause_reason == "awaiting_human" and not self:has_awaiting(d.seat) then
        s.paused = false
        s.pause_reason = nil
        self:pump()
    end
    return committed, why
end

function Queue:has_awaiting(seat)
    for _, id in ipairs(self.awaiting) do
        if self.decisions[id] and self.decisions[id].seat == seat then return true end
    end
    return false
end

--- Send a decision that is waiting for a human back to the model (front of
-- its lane, counters reset) and unpause its seat. Returns true or false.
function Queue:retry(decision_id)
    local d = self.decisions[decision_id]
    if not d or d.state ~= "awaiting_human" then return false end
    self:detach(d)
    self:reset(d)
    local s = self.sessions[d.seat]
    if s.pause_reason == "awaiting_human" then
        s.paused = false
        s.pause_reason = nil
    end
    self:note(d, "retry")
    self:pump()
    return true
end

-- Back to pending at the front of its lane.
function Queue:reset(d, keep_counters)
    d.state = "pending"
    d.expected_revision = nil
    d.idempotency_key = nil
    if not keep_counters then
        d.invalid, d.failures, d.feedback = 0, 0, {}
    end
    local lane = d.priority and self.lanes.priority or self.lanes.normal
    table.insert(lane, 1, d)
end

-- Stop the in-flight request and put its decision back (front of lane).
function Queue:interrupt(reason, keep_counters)
    local d = self.current
    if not d then return end
    self:detach(d)
    self:reset(d, keep_counters)
    self:note(d, "interrupted", { reason = reason })
end

-- Controls ------------------------------------------------------------------

--- Pause the whole queue: the in-flight request is cancelled (its late reply
-- is discarded) and its decision goes back to the front of its lane.
function Queue:pause()
    if self.paused then return end
    self.paused = true
    self:interrupt("paused", true)
    self.log:record("queue", "paused")
    self:emit({ type = "paused" })
end

function Queue:resume()
    if not self.paused then return end
    self.paused = false
    self.log:record("queue", "resumed")
    self:emit({ type = "resumed" })
    self:pump()
end

function Queue:pause_seat(seat)
    local s = assert(self.sessions[seat], "unknown seat")
    s.paused = true
    s.pause_reason = "host"
    if self.current and self.current.seat == seat then self:interrupt("seat_paused", true) end
    self.log:record(seat, "seat_paused")
    self:emit({ type = "seat_paused", seat = seat })
    self:pump()
end

function Queue:resume_seat(seat)
    local s = assert(self.sessions[seat], "unknown seat")
    s.paused = false
    s.pause_reason = nil
    self.log:record(seat, "seat_resumed")
    self:emit({ type = "seat_resumed", seat = seat })
    self:pump()
end

--- Cancel one decision (pending, in flight or awaiting a human). Returns true if found.
function Queue:cancel(decision_id)
    local d = self.decisions[decision_id]
    if not d then return false end
    self:finish(d, "cancelled")
    return true
end

local function ids_where(self, pred)
    local ids = {}
    for id, d in pairs(self.decisions) do
        if pred(d) then ids[#ids + 1] = id end
    end
    table.sort(ids, function(a, b) return tonumber(string.sub(a, 2)) < tonumber(string.sub(b, 2)) end)
    return ids
end

--- Cancel every decision of `seat`. Returns the number cancelled.
function Queue:cancel_seat(seat)
    local ids = ids_where(self, function(d) return d.seat == seat end)
    for _, id in ipairs(ids) do self:cancel(id) end
    return #ids
end

--- Cancel every decision. Returns the number cancelled.
function Queue:cancel_all()
    local ids = ids_where(self, function() return true end)
    for _, id in ipairs(ids) do self:cancel(id) end
    return #ids
end

--- Invalidate in-flight work (audit D15: call from Global onLoad, which also
-- runs on rewind, and on any restore). Bumps the epoch so every reply to an
-- older request is discarded, cancels the in-flight request and puts its
-- decision back as pending with fresh counters. Pending and human-awaiting
-- decisions are kept.
function Queue:invalidate(reason)
    self.epoch = self.epoch + 1
    self:interrupt(reason or "invalidated", false)
    self.log:record("queue", "invalidated", { reason = reason, epoch = self.epoch })
    self:emit({ type = "invalidated", reason = reason, epoch = self.epoch })
    self:pump()
end

-- Persistence ----------------------------------------------------------------

--- Non-secret snapshot for onSave: pending and human-awaiting decisions
-- (an in-flight one is saved as pending), counters and recent idempotency
-- keys. No providers, prompts, observations or feedback.
function Queue:serialize()
    local list = {}
    for _, id in ipairs(ids_where(self, function() return true end)) do
        local d = self.decisions[id]
        list[#list + 1] = {
            id = d.id, seat = d.seat, kind = d.kind, instruction = d.instruction,
            timeout_s = d.timeout_s, priority = d.priority,
            state = d.state == "awaiting_human" and "awaiting_human" or "pending",
        }
    end
    -- Keep lane order for pending decisions.
    local order = {}
    for _, lane in ipairs({ self.lanes.priority, self.lanes.normal }) do
        for _, d in ipairs(lane) do order[#order + 1] = d.id end
    end
    if self.current then table.insert(order, 1, self.current.id) end
    local keys = {}
    for i = math.max(1, #self.applied_order - 99), #self.applied_order do keys[#keys + 1] = self.applied_order[i] end
    return { version = 1, next_decision = self.next_decision, decisions = list, order = order, applied = keys }
end

--- Replace the queue contents from serialize() output, then invalidate
-- (D15) and PAUSE: providers and keys are memory-only, so the host resumes
-- once seats are configured again. Returns true or (false, reason).
function Queue:restore(data)
    if type(data) ~= "table" or data.version ~= 1 or type(data.decisions) ~= "table" then
        return false, "invalid queue data"
    end
    local by_id = {}
    for _, item in ipairs(data.decisions) do
        if type(item) ~= "table" or type(item.id) ~= "string" or not string.find(item.id, "^d%d+$")
            or not self.sessions[item.seat] then
            return false, "invalid or unknown decision"
        end
        by_id[item.id] = item
    end
    self.paused = true
    if self.current then self:detach(self.current) end
    self.lanes = { priority = {}, normal = {} }
    self.decisions, self.awaiting = {}, {}
    self.next_decision = math.max(self.next_decision, tonumber(data.next_decision) or 0)
    local placed = {}
    local function place(item)
        if placed[item.id] then return end
        placed[item.id] = true
        local d = {
            id = item.id, seat = item.seat, kind = item.kind or "decision", instruction = item.instruction,
            timeout_s = item.timeout_s, priority = item.priority == true, state = "pending",
            invalid = 0, failures = 0, feedback = {},
        }
        self.decisions[d.id] = d
        if item.state == "awaiting_human" then
            d.state = "awaiting_human"
            self.awaiting[#self.awaiting + 1] = d.id
        else
            local lane = d.priority and self.lanes.priority or self.lanes.normal
            lane[#lane + 1] = d
        end
    end
    for _, id in ipairs(type(data.order) == "table" and data.order or {}) do
        if by_id[id] then place(by_id[id]) end
    end
    for _, item in ipairs(data.decisions) do place(item) end
    self.applied, self.applied_order = {}, {}
    for _, key in ipairs(type(data.applied) == "table" and data.applied or {}) do
        if type(key) == "string" then self:remember_applied(key) end
    end
    self:invalidate("restore")
    return true
end

-- Status ---------------------------------------------------------------------

--- Copy of the live request tag, or nil.
function Queue:in_flight()
    local d = self.current
    if not d or not d.request then return nil end
    local out = {}
    for k, v in pairs(d.request) do out[k] = v end
    if type(d.started_at) == "number" then
        local ok, now = pcall(self.clock)
        if ok and type(now) == "number" then out.waited_s = math.max(0, now - d.started_at) end
    end
    return out
end

--- "unconfigured" | "paused" | "awaiting_human" | "thinking" | "idle"
function Queue:seat_status(seat)
    local s = self.sessions[seat]
    if not s then return nil end
    if s.paused then return s.pause_reason == "awaiting_human" and "awaiting_human" or "paused" end
    if self.current and self.current.seat == seat then return "thinking" end
    if not s.provider then return "unconfigured" end
    return "idle"
end

--- The oldest decision waiting for the host as { id, seat, reason } (reason
-- nil after a restore), or nil.
function Queue:first_awaiting()
    local d = self.decisions[self.awaiting[1] or ""]
    if not d then return nil end
    return { id = d.id, seat = d.seat, reason = d.reason }
end

--- Summary: { paused, epoch, current = tag|nil, pending = n, awaiting = {ids}, seats = { seat = status } }.
function Queue:status()
    local seats = {}
    for seat in pairs(self.sessions) do seats[seat] = self:seat_status(seat) end
    local awaiting = {}
    for i, id in ipairs(self.awaiting) do awaiting[i] = id end
    return {
        paused = self.paused,
        epoch = self.epoch,
        current = self:in_flight(),
        pending = #self.lanes.priority + #self.lanes.normal,
        awaiting = awaiting,
        seats = seats,
    }
end

--- Decision state by id: "pending" | "in_flight" | "awaiting_human" | nil (finished or unknown).
function Queue:decision_state(decision_id)
    local d = self.decisions[decision_id]
    return d and d.state or nil
end

return M
