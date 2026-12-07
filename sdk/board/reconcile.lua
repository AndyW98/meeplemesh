-- sdk/board/reconcile.lua: turn human object events into proposals (issue #7).
--
--   local reconcile_mod = require("sdk.board.reconcile")
--   local rc = assert(reconcile_mod.new({
--       registry = reg,         -- sdk/board/registry: GUID <-> entity mapping
--       guard = guard,          -- sdk/board/suppress: our own moves, ignored
--       state = state_mod,      -- sdk/state/state: the one authoritative state
--       adapter = game_adapter, -- OPTIONAL interpret / validate / apply (game rules)
--       on_revert = function(guid, entity, reason) ... move the object back ... end,
--       adjudicator = adjudicate_queue, -- OPTIONAL sdk/board/adjudicate queue
--   }))
--   local outcome, reason = rc:handle(event)
--   local counts = rc:stats()
--
--   event = { kind = <string>, guid = <string>, player = <colour or nil>,
--             data = <table or nil> }
--
-- Human moves on the TTS board are proposals, never truths (ARCHITECTURE:
-- "Human physical edits are proposals; reject/reconcile or explicitly
-- adjudicate. Only one authoritative mutation at a time."). Every event is
-- checked (scripted move? mapped object? which player?), interpreted by the
-- game adapter, validated against the current revision, and either committed
-- through ONE sdk/state transaction or reverted through on_revert. Pure: no
-- TTS calls - the TTS glue (a later step) feeds events in and moves objects
-- back in on_revert. When an OPTIONAL adjudicator (a sdk/board/adjudicate
-- queue, issue #9) is wired in, a move that validate() refuses is queued for
-- the host to adjudicate instead of being reverted automatically.
--
-- Generic mode (issue #64: rules engines are optional): the adapter, and
-- each of its three functions, is OPTIONAL. Without interpret, the action is
-- { type = event.kind, entity, guid, data }. Without validate, the move is an
-- accepted fact: no revert, no adjudication (humans dispute moves at the
-- table). Without apply, nothing changes in the canonical state, but the move
-- still goes through ONE state transaction (expected revision, idempotency
-- key, revision bump, one "human_move" event carrying only the action type,
-- actor and entity id - never event data). A full adapter behaves exactly as
-- before.
--
-- Adapter contract (the adapter owns the interpret/validate/apply rules,
-- this module owns the order of checks and the plumbing):
--   adapter.interpret(proposal) -> action table, or (nil, reason).
--     proposal = { seat, entity, guid, kind, data }; data is a bounded plain
--     copy of the event data ({} when the event carried none), so no live
--     event table escapes to the adapter. action.type must be a string
--     matching "^[%w_%-%.]+$", 1..32 chars.
--   adapter.validate(seat, action, revision) -> true, or (nil/false, reason).
--   adapter.apply(tx, action): mutates through the transaction tx
--     (sdk/state); raising an error aborts and rolls the transaction back.
--
-- handle() outcomes: "accepted" (committed), "rejected" + reason (the
-- transaction refused it or interpret/validate/apply failed; on_revert ran),
-- "adjudicate" + id (an adjudicator is set and validate() refused the move:
-- the item is queued for the host instead of being reverted; issue #9),
-- "scripted" / "unmapped" / "no_player" / "invalid" (ignored, no revert).
-- "no_player" covers audit EVT-16: scripted/playerless events have no
-- documented colour. rc:stats() returns NEW tables with the outcome counts;
-- mutating a returned table never changes the counters.
--
-- Privacy: event data may hold private game information and never reaches a
-- reason string: reported reasons are fixed constants, adapter/state strings
-- or tostring() of the transaction's reason - event data is never built into
-- a reason.
--
-- Pure Lua 5.2 / MoonSharp safe: no library beyond string/type.

local observation = require("sdk.security.observation")

local M = {}

-- The state identifier rule (sdk/state: action types are short identifiers).
local function valid_action_type(s)
    return type(s) == "string" and #s >= 1 and #s <= 32
        and string.find(s, "^[%w_%-%.]+$") ~= nil
end

-- Event kinds are words (letters, digits, underscores); TTS names them like
-- onObjectDrop / onObjectEnterZone, so no dashes or dots here.
local function valid_event_kind(s)
    return type(s) == "string" and #s >= 1 and #s <= 32
        and string.find(s, "^[%w_]+$") ~= nil
end

--- A reason to report: the given one when it is a non-empty string, else the
-- fixed default. tostring() of a table is just its address, so no event data
-- can ride along inside a reason.
local function as_reason(reason, default)
    if reason == nil then return default end
    local s = tostring(reason)
    if s == "" then return default end
    return s
end

local Reconciler = {}
Reconciler.__index = Reconciler

--- New reconciler. options (required): registry (a sdk/board/registry
-- with entity_for), guard (a sdk/board/suppress with is_suppressed), state
-- (a sdk/state/state with transact and revision), and on_revert, a
-- function called as on_revert(guid, entity, reason) when a move is undone.
-- adapter is OPTIONAL (nil or a table whose interpret, validate and apply are
-- each a function or absent - see generic mode in the header).
-- Optional: adjudicator, a sdk/board/adjudicate queue (anything with a
-- submit function) that receives validation-rejected moves for the host to
-- adjudicate instead of an automatic revert (issue #9).
-- Returns (reconciler) or (nil, reason).
function M.new(options)
    options = options or {}
    local registry = options.registry
    if type(registry) ~= "table" or type(registry.entity_for) ~= "function" then
        return nil, "registry required"
    end
    if type(options.guard) ~= "table" or type(options.guard.is_suppressed) ~= "function" then
        return nil, "guard required"
    end
    if type(options.state) ~= "table" or type(options.state.transact) ~= "function"
        or type(options.state.revision) ~= "function" then
        return nil, "state required"
    end
    local adapter = options.adapter
    if adapter == nil then adapter = {} end
    if type(adapter) ~= "table" then
        return nil, "adapter must be a table or nil"
    end
    for _, f in ipairs({ "interpret", "validate", "apply" }) do
        if adapter[f] ~= nil and type(adapter[f]) ~= "function" then
            return nil, "adapter " .. f .. " must be a function or absent"
        end
    end
    if type(options.on_revert) ~= "function" then
        return nil, "on_revert must be a function"
    end
    if options.adjudicator ~= nil then
        if type(options.adjudicator) ~= "table"
            or type(options.adjudicator.submit) ~= "function" then
            return nil, "adjudicator must have submit"
        end
    end
    return setmetatable({
        registry = registry,
        guard = options.guard,
        state = options.state,
        adapter = adapter,
        on_revert = options.on_revert,
        adjudicator = options.adjudicator,
        counts = { accepted = 0, rejected = 0, adjudicate = 0, scripted = 0, unmapped = 0,
            no_player = 0, invalid = 0 },
        reverted = 0, -- how often on_revert was asked to run (a failing callback still counts)
        seq = 0,      -- bumped on every commit attempt: idempotency keys never repeat
    }, Reconciler)
end

-- Ask the host to move the object back. A failing on_revert must not break
-- handle(): its error is ignored (pcall) and the revert is still counted.
function Reconciler:revert(guid, entity, reason)
    self.reverted = self.reverted + 1
    pcall(self.on_revert, guid, entity, reason)
end

-- Count one rejection and report it: every "rejected" outcome leaves the
-- module through here (revert first, then count, then report).
function Reconciler:reject(guid, entity, reason)
    self:revert(guid, entity, reason)
    self.counts.rejected = self.counts.rejected + 1
    return "rejected", reason
end

--- NEW table { accepted, rejected, adjudicate, scripted, unmapped, no_player,
-- invalid }: the outcome counts so far. Mutating the result never changes
-- the counters.
function Reconciler:stats()
    local c = self.counts
    return {
        accepted = c.accepted,
        rejected = c.rejected,
        adjudicate = c.adjudicate,
        scripted = c.scripted,
        unmapped = c.unmapped,
        no_player = c.no_player,
        invalid = c.invalid,
    }
end

--- Handle ONE object event, in this order:
---   1. shape: a table, kind "^[%w_]+$" (1..32 chars), guid a string,
---      else "invalid".
---   2. guard:is_suppressed(guid) -> "scripted" (our own move, no revert).
---   3. registry:entity_for(guid): "unmapped" when the guid maps to no
---      entity (not a game object; no revert).
---   4. a usable player colour (non-empty string, <= 32 chars), else
---      "no_player" (audit EVT-16; no revert).
---   5. plain-copy event.data ({} when nil): "rejected", "bad data" when the
---      copy fails.
---   6. adapter.interpret(proposal): "adapter error" when it raises, else
---      the returned reason or "uninterpretable".
---   7. adapter.validate(seat, action, revision): "adapter error" when it
---      raises, else its reason or "invalid action". When an adjudicator is
---      set, a refused action is queued there (submit failing or raising
---      falls back to the normal rejection) and the outcome is "adjudicate"
---      + the queue's id instead of a revert.
---   8. ONE state transaction (expected_revision, unique idempotency key
---      player:guid:n with a per-reconciler counter n): "accepted", or
---      "rejected" + the transaction's reason (tostring()ed).
--
-- Returns an outcome string plus a reason string for "rejected" outcomes.
-- event = { kind, guid, player, data }.
function Reconciler:handle(event)
    if type(event) ~= "table" or not valid_event_kind(event.kind) or type(event.guid) ~= "string" then
        self.counts.invalid = self.counts.invalid + 1
        return "invalid"
    end

    if self.guard:is_suppressed(event.guid) then
        self.counts.scripted = self.counts.scripted + 1
        return "scripted"
    end

    local entity = self.registry:entity_for(event.guid)
    if not entity then
        self.counts.unmapped = self.counts.unmapped + 1
        return "unmapped"
    end

    if type(event.player) ~= "string" or event.player == "" or #event.player > 32 then
        self.counts.no_player = self.counts.no_player + 1
        return "no_player"
    end

    local source = event.data
    if source == nil then source = {} end
    local data = observation.plain_copy(source)
    if data == nil then
        return self:reject(event.guid, entity, "bad data")
    end

    local proposal = {
        seat = event.player,
        entity = entity,
        guid = event.guid,
        kind = event.kind,
        data = data,
    }

    local action
    if self.adapter.interpret then
        local ok1, interpreted, why = pcall(self.adapter.interpret, proposal)
        if not ok1 then
            return self:reject(event.guid, entity, "adapter error")
        end
        if interpreted == nil or type(interpreted) ~= "table" or not valid_action_type(interpreted.type) then
            return self:reject(event.guid, entity, as_reason(why, "uninterpretable"))
        end
        action = interpreted
    else
        -- Generic mode: the event kind is the action ("^[%w_]+$", 1..32
        -- chars, so it is already a valid action type).
        action = { type = event.kind, entity = entity, guid = event.guid, data = data }
    end

    local rev = self.state:revision()
    local ok2, passed, why2 = true, true, nil
    if self.adapter.validate then
        ok2, passed, why2 = pcall(self.adapter.validate, event.player, action, rev)
    end
    if not ok2 then
        return self:reject(event.guid, entity, "adapter error")
    end
    if passed ~= true then
        local reason = as_reason(why2, "invalid action")
        local adjudicator = self.adjudicator
        if adjudicator then
            -- Issue #9: offer the move to the host instead of reverting it.
            -- A submit that fails or raises (queue full, bad item) falls
            -- back to the normal rejection below.
            local ok4, id = pcall(adjudicator.submit, adjudicator, {
                guid = event.guid,
                entity = entity,
                seat = event.player,
                kind = event.kind,
                reason = reason,
                action = action,
            })
            if ok4 and id ~= nil then
                self.counts.adjudicate = self.counts.adjudicate + 1
                return "adjudicate", id
            end
        end
        return self:reject(event.guid, entity, reason)
    end

    self.seq = self.seq + 1
    local apply = self.adapter.apply
    local opts = {
        actor = event.player,
        action = action.type,
        expected_revision = rev,
        idempotency_key = event.player .. ":" .. event.guid .. ":" .. self.seq,
    }
    if not apply then
        -- Generic mode: record the move as a fact. Only the entity id goes
        -- into the event (registry ids are not private); data never does.
        opts.event_type = "human_move"
        opts.event_fields = { entity = entity }
    end
    local ok3, why3 = self.state:transact(function(tx)
        if apply then return apply(tx, action) end
    end, opts)
    if ok3 then
        self.counts.accepted = self.counts.accepted + 1
        return "accepted"
    end
    -- The transaction's reason may be a non-string raised value; report it
    -- tostring()ed. It never contains event data (the state names paths and
    -- types, and the adapter raises its own errors).
    return self:reject(event.guid, entity, tostring(why3))
end

return M