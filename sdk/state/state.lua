-- sdk/state/state.lua: the canonical game state (issue #6).
--
--   local state_mod = require("sdk.state.state")
--   local st = assert(state_mod.new({ seed = 20261206 }))
--
--   -- ONE authoritative mutation at a time, all-or-nothing:
--   local ok, err = st:transact(function(tx)
--       tx:create("p1", "piece", { hp = 3 })
--       tx:update("p1", { hp = 2 })
--   end, { actor = "Red", action = "attack", expected_revision = 0,
--        idempotency_key = "Red:d1:r0" })
--   -- ok=true  -> committed: revision bumped once, one event logged
--   -- ok=false -> "stale" | "duplicate" | the raised error; NOTHING changed
--
--   st:get("p1")        -- deep copy of the entity fields, or nil
--   st:revision()       -- current revision number
--   st:rng()            -- the seeded deterministic generator (sdk/state/rng.lua)
--   st:log()            -- the bounded, redacted event log (sdk/state/eventlog.lua)
--   st:serialize()      -- snapshot primitive for onSave; M.restore(data, options) rebuilds
--
-- Design (docs/ARCHITECTURE.md, docs/ROADMAP.md iteration 2):
--   * Entities are { id -> { kind, fields } } with stable string ids; the
--     adapter owns the game meaning, this module owns storage, ordering and
--     atomicity. Field data must be plain JSON-like data (no functions,
--     userdata or cycles; depth and size bounded) so it survives a snapshot.
--   * Every mutation happens inside transact(): operations are journalled
--     and rolled back completely when the body raises, so state is never
--     half-updated. A committed transaction bumps the revision exactly once
--     and appends exactly one metadata event.
--   * expected_revision rejects stale work WITHOUT mutation; idempotency_key
--     rejects replays of an applied action WITHOUT mutation (bounded ring of
--     recent keys, same device as the agent queue).
--   * The RNG seed and its exact position are part of the snapshot, so a
--     recorded seed reproduces the same chance draws after a restore.
--   * RNG draws are NOT journalled: a rolled-back transaction cannot undo
--     them. Draw only on paths you intend to keep (or accept the gap).
--
-- Privacy (docs/ARCHITECTURE.md "Security and limits"): entities may hold
-- private game data (the adapter decides what is secret), but nothing here
-- feeds agents directly - observations are built by sdk/security/observation
-- from adapter.observe(seat). The event log stores scalars only and
-- redacts them; serialize() output is for onSave (the host), never for a
-- prompt. Secrets (API keys and the like) belong in neither entities nor
-- events: they live in sdk/providers closures and the Connector.
--
-- Pure Lua 5.2 / MoonSharp safe (no library beyond the modules above).

local revision_mod = require("sdk.state.revision")
local rng_mod = require("sdk.state.rng")
local eventlog_mod = require("sdk.state.eventlog")
local observation = require("sdk.security.observation")

local M = {}

M.DEFAULT_MAX_ENTITIES = 10000
M.MAX_ENTITIES_CAP = 100000
M.LIMITS = {
    max_id = 64,
    max_kind = 32,
    max_actor = 32,
    max_key = 128,
    max_applied_keys = 500, -- recent idempotency keys kept in memory
    max_saved_keys = 100,   -- recent keys written into a snapshot
}

local function valid_id(s)
    return type(s) == "string" and #s >= 1 and #s <= M.LIMITS.max_id
        and string.find(s, "^[%w_%-%.]+$") ~= nil
end

local function valid_kind(s)
    return type(s) == "string" and #s >= 1 and #s <= M.LIMITS.max_kind
        and string.find(s, "^[%w_%-%.]+$") ~= nil
end

local function valid_text(s, max_len)
    return type(s) == "string" and #s >= 1 and #s <= max_len
end

local function is_count(n)
    return type(n) == "number" and n == math.floor(n) and n >= 0
end

--- Deep-copy validated plain field data. Returns (copy) or (nil, reason);
-- the reason names a path and a type, never a value.
local function plain_fields(value, what)
    local out, err = observation.plain_copy(value)
    if not out then return nil, what .. " " .. tostring(err) end
    return out
end

local State = {}
State.__index = State

--- New canonical state. options: seed (RNG seed, default 0), revision
-- (starting revision, default 0), event_log (a pre-built eventlog to share),
-- max_entries / secrets / clock (event log config when built here),
-- max_entities (default 10000, cap 100000). Returns (state) or (nil, reason).
function M.new(options)
    options = options or {}
    local rng, err = rng_mod.new(options.seed)
    if not rng then return nil, err end
    local max_entities = options.max_entities or M.DEFAULT_MAX_ENTITIES
    if not is_count(max_entities) or max_entities < 1 or max_entities > M.MAX_ENTITIES_CAP then
        return nil, "max_entities must be an integer 1.." .. M.MAX_ENTITIES_CAP
    end
    local log = options.event_log
    if log ~= nil then
        if type(log) ~= "table" or type(log.append) ~= "function" or type(log.serialize) ~= "function" then
            return nil, "event_log must be an event log with append() and serialize()"
        end
    else
        log = eventlog_mod.new({
            max_entries = options.max_entries,
            secrets = options.secrets,
            clock = options.clock,
        })
    end
    return setmetatable({
        rev = revision_mod.new(options.revision or 0),
        random = rng,
        event_log = log,
        entities = {},
        n_entities = 0,
        max_entities = max_entities,
        applied = {},
        applied_order = {},
        in_tx = false,
    }, State)
end

-- Reads (always copies: internal tables never escape) -----------------------

function State:has(id)
    return self.entities[id] ~= nil
end

--- { kind = ..., fields = <deep copy> } or nil. Never the internal table.
function State:entity(id)
    local e = self.entities[id]
    if not e then return nil end
    local fields, err = plain_fields(e.fields, "entity " .. id)
    if not fields then error("corrupt entity " .. id .. ": " .. tostring(err), 0) end
    return { kind = e.kind, fields = fields }
end

--- Deep copy of an entity's fields, or nil.
function State:get(id)
    local e = self:entity(id)
    return e and e.fields or nil
end

function State:kind(id)
    local e = self.entities[id]
    return e and e.kind or nil
end

--- Sorted list of every entity id.
function State:ids()
    local ids = {}
    for id in pairs(self.entities) do ids[#ids + 1] = id end
    table.sort(ids)
    return ids
end

function State:count()
    return self.n_entities
end

function State:revision()
    return self.rev:get()
end

--- The revision counter object (get/bump/set). The agent queue takes this
-- for request tagging; see sdk/state/README.md for the integration note.
function State:counter()
    return self.rev
end

function State:rng()
    return self.random
end

function State:log()
    return self.event_log
end

-- Transactions ----------------------------------------------------------------

local function check_options(opts)
    opts = opts or {}
    local allowed = { actor = true, action = true, event_type = true, event_fields = true,
        expected_revision = true, idempotency_key = true }
    for k in pairs(opts) do
        if not allowed[k] then error("transact: unsupported option " .. tostring(k), 3) end
    end
    if opts.actor ~= nil and not valid_text(opts.actor, M.LIMITS.max_actor) then
        error("transact: actor must be a short string", 3)
    end
    if opts.action ~= nil and not valid_kind(opts.action) then
        error("transact: action must be a short identifier", 3)
    end
    if opts.event_type ~= nil and not valid_text(opts.event_type, 64) then
        error("transact: event_type must be a short string", 3)
    end
    if opts.event_fields ~= nil and type(opts.event_fields) ~= "table" then
        error("transact: event_fields must be a table", 3)
    end
    if opts.expected_revision ~= nil and not is_count(opts.expected_revision) then
        error("transact: expected_revision must be a non-negative integer", 3)
    end
    if opts.idempotency_key ~= nil and not valid_text(opts.idempotency_key, M.LIMITS.max_key) then
        error("transact: idempotency_key must be a short string", 3)
    end
    return opts
end

local function new_tx(state)
    local journal = {}
    local tx = {}
    -- tx methods close over `state`; they are stored as plain functions and
    -- callers use `tx:method(...)`, which passes the receiver into `_`.
    tx.create = function(_, id, kind, fields)
        if not valid_id(id) then error("create: bad entity id", 2) end
        if not valid_kind(kind) then error("create: bad kind for " .. id, 2) end
        if state.entities[id] then error("create: entity " .. id .. " already exists", 2) end
        if state.n_entities >= state.max_entities then error("create: entity limit reached", 2) end
        fields = fields or {}
        local copy, err = plain_fields(fields, "create " .. id)
        if not copy then error(err, 2) end
        journal[#journal + 1] = { op = "create", id = id }
        state.entities[id] = { kind = kind, fields = copy }
        state.n_entities = state.n_entities + 1
        return id
    end

    tx.update = function(_, id, patch)
        local e = state.entities[id]
        if not e then error("update: unknown entity " .. tostring(id), 2) end
        if type(patch) ~= "table" then error("update: patch must be a table", 2) end
        local copy, err = plain_fields(patch, "update " .. id)
        if not copy then error(err, 2) end
        -- The old table is never mutated in place, so the journal may keep
        -- the reference; the new merged table is a fresh copy.
        journal[#journal + 1] = { op = "update", id = id, old = { kind = e.kind, fields = e.fields } }
        local merged = {}
        for k, v in pairs(e.fields) do merged[k] = v end
        for k, v in pairs(copy) do merged[k] = v end
        e.fields = merged
        return id
    end

    tx.delete = function(_, id)
        local e = state.entities[id]
        if not e then error("delete: unknown entity " .. tostring(id), 2) end
        journal[#journal + 1] = { op = "delete", id = id, old = { kind = e.kind, fields = e.fields } }
        state.entities[id] = nil
        state.n_entities = state.n_entities - 1
        return id
    end

    return tx, journal
end

local function rollback(state, journal)
    for i = #journal, 1, -1 do
        local j = journal[i]
        if j.op == "create" then
            state.entities[j.id] = nil
            state.n_entities = state.n_entities - 1
        else
            state.entities[j.id] = j.old
            if j.op == "delete" then state.n_entities = state.n_entities + 1 end
        end
    end
end

function State:remember_key(key)
    self.applied[key] = true
    self.applied_order[#self.applied_order + 1] = key
    while #self.applied_order > M.LIMITS.max_applied_keys do
        self.applied[table.remove(self.applied_order, 1)] = nil
    end
end

--- Run `fn(tx)` as ONE authoritative mutation (all-or-nothing).
-- opts (all optional): actor, action, event_type (default "transaction"),
-- event_fields (scalar metadata for the event), expected_revision (reject
-- when stale), idempotency_key (reject replays).
-- Returns (true, fn's first result) on commit; (false, reason) on rejection
-- ("stale", "duplicate") or on an error inside fn (after a full rollback;
-- reason is the raised value). Never mutates on a rejection.
function State:transact(fn, opts)
    if type(fn) ~= "function" then return false, "transact needs a function" end
    if self.in_tx then return false, "nested transaction" end
    opts = check_options(opts)
    if opts.idempotency_key and self.applied[opts.idempotency_key] then
        return false, "duplicate"
    end
    if opts.expected_revision ~= nil and opts.expected_revision ~= self.rev:get() then
        return false, "stale"
    end

    local tx, journal = new_tx(self)
    self.in_tx = true
    local results = { pcall(fn, tx) }
    self.in_tx = false

    if not results[1] then
        rollback(self, journal)
        return false, results[2]
    end

    local new_revision = self.rev:bump()
    if opts.idempotency_key then self:remember_key(opts.idempotency_key) end
    local event = { revision = new_revision, changes = #journal }
    if opts.actor then event.actor = opts.actor end
    if opts.action then event.action = opts.action end
    if opts.event_fields then
        -- Scalars only, and the log's own rules (redaction, truncation,
        -- bounds) apply to them; reserved keys keep the transaction facts.
        local reserved = { revision = true, changes = true, seq = true, type = true, t = true,
            actor = true, action = true }
        for k, v in pairs(opts.event_fields) do
            local t = type(v)
            if not reserved[k] and (t == "string" or t == "number" or t == "boolean") then
                event[k] = v
            end
        end
    end
    self.event_log:append(opts.event_type or "transaction", event)
    return true, results[2]
end

-- Snapshots --------------------------------------------------------------------

--- Snapshot primitive for onSave: revision, RNG position, every entity
-- (sorted by id), the bounded event-log tail and recent idempotency keys.
-- Plain data only. This is host data: it must never reach an agent prompt
-- (observations go through sdk/security/observation).
function State:serialize()
    local entities = {}
    for _, id in ipairs(self:ids()) do
        local e = self.entities[id]
        local fields = assert(plain_fields(e.fields, "serialize " .. id))
        entities[#entities + 1] = { id = id, kind = e.kind, fields = fields }
    end
    local keys = {}
    local first = math.max(1, #self.applied_order - M.LIMITS.max_saved_keys + 1)
    for i = first, #self.applied_order do keys[#keys + 1] = self.applied_order[i] end
    return {
        version = 1,
        revision = self.rev:get(),
        rng = self.random:serialize(),
        entities = entities,
        log = self.event_log:serialize(),
        applied = keys,
    }
end

--- Rebuild a state from serialize() output. Returns (state) or (nil, reason).
-- options is optional (max_entities, max_entries, secrets, clock): runtime
-- settings that are never stored in the snapshot, so callers must pass them
-- again to re-apply them to the state and its event log.
-- Strict: any malformed part rejects the whole snapshot (the host decides
-- what to do with a corrupt save; nothing is applied half-way).
function M.restore(data, options)
    if type(data) ~= "table" or data.version ~= 1 then return nil, "invalid state data" end
    if not is_count(data.revision) then return nil, "invalid state data" end

    local rng = rng_mod.restore(data.rng)
    if not rng then return nil, "invalid rng data" end

    options = options or {}
    local log, log_err
    if data.log ~= nil then
        log, log_err = eventlog_mod.restore(data.log, {
            max_entries = options.max_entries,
            secrets = options.secrets,
            clock = options.clock,
        })
        if not log then return nil, log_err end
    end

    local new_opts = {
        seed = 0,
        revision = data.revision,
        max_entities = options.max_entities,
        max_entries = options.max_entries,
        secrets = options.secrets,
        clock = options.clock,
    }
    if log ~= nil then new_opts.event_log = log end
    local state, err = M.new(new_opts)
    if not state then return nil, err end
    state.random = rng -- continue the recorded sequence, not a fresh seed-0 stream

    local seen = {}
    for _, item in ipairs(type(data.entities) == "table" and data.entities or {}) do
        if type(item) ~= "table" or not valid_id(item.id) or not valid_kind(item.kind) then
            return nil, "invalid entity in state data"
        end
        if seen[item.id] then return nil, "duplicate entity " .. item.id end
        seen[item.id] = true
        if state.n_entities >= state.max_entities then return nil, "entity limit reached" end
        local fields, field_err = plain_fields(type(item.fields) == "table" and item.fields or {},
            "restore " .. item.id)
        if not fields then return nil, field_err end
        state.entities[item.id] = { kind = item.kind, fields = fields }
        state.n_entities = state.n_entities + 1
    end

    for _, key in ipairs(type(data.applied) == "table" and data.applied or {}) do
        if valid_text(key, M.LIMITS.max_key) then state:remember_key(key) end
    end
    return state
end

return M
