-- sdk/sandbox/actions.lua: the generic action set and its structural checks
-- (issue #16). Data only: model output is a decoded JSON table checked
-- against SCHEMA (sdk/providers/schema) and then against the live table.
-- Nothing in it is ever executed as code.
--
--   local actions = require("sdk.sandbox.actions")
--   queue:add_seat("Red", { provider = p, schema = actions.SCHEMA,
--       system_prompt = actions.system_prompt() })
--   local plan, why = actions.check(seat, params, ctx)   -- see check()
--
-- The action set (verbs, all by handle as shown in the observation):
--   move     objects -> target (an area name, or an object handle; placement "on" | "near")
--   flip     objects
--   rotate   objects, degrees (-360..360, about the vertical axis)
--   draw     source (a deck) -> the seat's own hand, count (1..10)
--   play     objects (cards in the seat's own hand) -> target, face_down (optional)
--   take     source (a container), count, target (optional; default: own hand)
--   put      objects -> target (a container)
--   press    target (an object), button (its #index, label, tooltip or
--            click-function name); only buttons the host has allowed. Unless
--            the host marked the button "direct", a person is asked to press
--            it (#89): the adapter hands the press off instead of executing it
--   pass / end_turn
--   ask      question (to "host" by default, or "players")
--   say      message (to "all" by default, or one seat colour: a private
--            message only that seat sees, #93/#18). Not a move.
--   note     note (a short note for the seat's own memory, #19), keep (pin
--            it, e.g. a commitment). Not a move; nobody else sees it.
--
-- Off the seat's turn (a "reply" decision after someone spoke to it, #19),
-- only say, note and pass are accepted (ctx.reaction): structural, not a rule.
--
-- Structural checks only (no game rules, issue #64): handles resolve to an
-- object the seat can see, nothing is in another seat's hand or held by
-- another player, the target exists, counts are sane, a button is allowed.
-- A handle the seat cannot see and a handle that does not exist get the SAME
-- answer ("unknown handle"), so a check never confirms a hidden object.

local schema_mod = require("sdk.providers.schema")
local observe = require("sdk.sandbox.observe")
local security = require("sdk.security.observation")

local M = {}

M.VERBS = { "move", "flip", "rotate", "draw", "play", "take", "put", "press", "pass", "end_turn", "ask", "say",
    "note" }
M.REACTION_VERBS = { say = true, note = true, pass = true }
M.MAX_MESSAGE = 240
M.MAX_NOTE = 200
M.MAX_OBJECTS = 10
M.MAX_COUNT = 10
M.MAX_QUESTION = 300

local CONTAINERS = { Deck = true, Bag = true, Infinite = true }
M.CONTAINERS = CONTAINERS

-- JSON Schema subset of sdk/providers/schema.lua: flat, so every provider's
-- tool format accepts it. Per-verb requirements are checked in check().
M.SCHEMA = {
    type = "object",
    properties = {
        verb = { type = "string", enum = M.VERBS,
            description = "What to do: move, flip, rotate, draw, play, take, put, press, pass, end_turn, ask, "
                .. "say (talk at the table) or note (remember something for yourself)." },
        objects = { type = "array", minItems = 1, maxItems = M.MAX_OBJECTS,
            items = { type = "string", minLength = 1, maxLength = 64 },
            description = "Handles of the objects to act on (move, flip, rotate, play, put)." },
        target = { type = "string", minLength = 1, maxLength = 100,
            description = "Where to: an area name or an object handle exactly as in the observation "
                .. "(move, play, take, put), or the object whose button to press (press)." },
        placement = { type = "string", enum = { "on", "near" },
            description = "With an object target: on top of it (default) or next to it." },
        source = { type = "string", minLength = 1, maxLength = 64,
            description = "Handle of the deck or container to draw or take from (draw, take)." },
        count = { type = "integer", minimum = 1, maximum = M.MAX_COUNT,
            description = "How many to draw or take (default 1)." },
        degrees = { type = "integer", minimum = -360, maximum = 360,
            description = "Rotation in degrees, clockwise seen from above (rotate)." },
        face_down = { type = "boolean", description = "Play the card face down (play)." },
        button = { type = { "string", "integer" },
            description = "The button's #number as listed (e.g. 2 or \"#2\"), or its label, tooltip or "
                .. "function name as listed (press)." },
        question = { type = "string", minLength = 1, maxLength = M.MAX_QUESTION,
            description = "A short question when the table or the rules are unclear (ask)." },
        to = { type = "string", minLength = 1, maxLength = 32,
            description = "ask: \"host\" (default) or \"players\". say: \"all\" (default) or one seat "
                .. "colour for a private message only that seat sees." },
        message = { type = "string", minLength = 1, maxLength = M.MAX_MESSAGE,
            description = "What to say at the table (say). Never mention hidden information." },
        note = { type = "string", minLength = 1, maxLength = M.MAX_NOTE,
            description = "A short note for your own memory: plans, deals, what you learned (note)." },
        keep = { type = "boolean",
            description = "Keep this note above the others, e.g. a promise you made (note)." },
    },
    required = { "verb" },
    additionalProperties = false,
}

-- How presses work (#89): MeepleMesh cannot press a button as a player
-- colour, so most presses are handed to a person.
M.PRESS_HELP = "Buttons are listed with a #number; name a button by that number (buttons without a "
    .. "label too). Usually a person at the table presses the button for you, because a button may "
    .. "check who pressed it: your turn then waits, and your notes say whether the press happened."

--- The generic action help for the seat's system prompt: the open system
-- prompt (sdk/security/observation) plus the action set in generic words.
function M.system_prompt()
    return security.DEFAULT_SYSTEM_PROMPT_OPEN .. " " .. security.GENERIC_ACTIONS_HELP .. " " .. M.PRESS_HELP
end

-- Context ------------------------------------------------------------------

--- Build the lookup context for check(). opts: records (sdk/sandbox/reader),
-- handles (sdk/sandbox/handles), zones (list of { name, hidden, position }),
-- private_areas (optional), button_allowed (function(info) -> boolean).
function M.context(opts)
    local by_guid = {}
    for _, r in ipairs(opts.records or {}) do
        if type(r) == "table" and r.guid then by_guid[r.guid] = r end
    end
    local zones = {}
    for _, z in ipairs(opts.zones or {}) do
        if type(z) == "table" and type(z.name) == "string" then zones[z.name] = z end
    end
    return {
        records = opts.records or {},
        by_guid = by_guid,
        handles = opts.handles,
        zones = zones,
        private_areas = opts.private_areas,
        button_allowed = opts.button_allowed,
        seats = opts.seats,
        reaction = opts.reaction == true,
    }
end

-- The record a handle names, if `seat` can see it; else nil.
-- vis: "full" or "opaque" (observe.visibility) on success.
local function visible(ctx, seat, handle)
    if type(handle) ~= "string" or not ctx.handles then return nil end
    local guid = ctx.handles:resolve(handle)
    local r = guid and ctx.by_guid[guid]
    if not r then return nil end
    local vis = observe.visibility(r, seat, ctx.private_areas)
    if vis ~= "full" and vis ~= "opaque" then return nil end
    return r, vis
end

local function unknown(handle)
    local h = tostring(handle)
    if #h > 64 then h = string.sub(h, 1, 64) end
    return "unknown handle " .. h .. ": use a handle exactly as listed in your observation"
end

-- Held by another player (in their hand cursor): physically unavailable.
local function held_by_other(r, seat)
    return type(r.held_by_color) == "string" and r.held_by_color ~= seat
end

local function objects_of(ctx, seat, params, opts)
    local list = params.objects
    if type(list) ~= "table" or #list == 0 then return nil, "objects: required for " .. params.verb end
    if #list > M.MAX_OBJECTS then return nil, "objects: at most " .. M.MAX_OBJECTS end
    local out, seen = {}, {}
    for _, h in ipairs(list) do
        local r = visible(ctx, seat, h)
        if not r then return nil, unknown(h) end
        if seen[r.guid] then return nil, "objects: " .. tostring(h) .. " is listed twice" end
        seen[r.guid] = true
        if held_by_other(r, seat) then return nil, tostring(h) .. " is being held by another player" end
        if opts and opts.own_hand and r.hand_owner ~= seat then
            return nil, tostring(h) .. " is not in your hand"
        end
        if opts and opts.not_in_hand and r.hand_owner ~= nil then
            return nil, tostring(h) .. " is in your hand; play or move it first"
        end
        out[#out + 1] = r
    end
    return out
end

-- An area the seat may target: a known zone that is not hidden, or a
-- hidden zone the caller's private areas give to this seat.
local function area_of(ctx, seat, name)
    local z = ctx.zones[name]
    if not z or type(z.position) ~= "table" then return nil end
    if z.hidden then
        for _, a in ipairs(ctx.private_areas or {}) do
            if a.zone == name and a.owner == seat then return z end
        end
        return nil
    end
    return z
end

-- target: an object handle (visible), else an area name. own: objects being
-- moved (a target may not be one of them).
local function target_of(ctx, seat, name, moving)
    if type(name) ~= "string" then return nil, "target: required" end
    local r = visible(ctx, seat, name)
    if r then
        for _, m in ipairs(moving or {}) do
            if m.guid == r.guid then return nil, "target: an object cannot be its own target" end
        end
        if r.hand_owner ~= nil then
            return nil, "target: " .. name .. " is in a hand; use an area or a table object"
        end
        return { kind = "object", guid = r.guid, record = r, position = r.position, name = name }
    end
    local z = area_of(ctx, seat, name)
    if z then return { kind = "area", name = z.name, position = z.position } end
    local n = name
    if #n > 64 then n = string.sub(n, 1, 64) end
    return nil, "unknown target " .. n .. ": use an area name or a handle exactly as in your observation"
end

local function container_of(ctx, seat, handle, what)
    local r, vis = visible(ctx, seat, handle)
    if not r then return nil, unknown(handle) end
    if not CONTAINERS[r.type or ""] then
        return nil, what .. ": " .. tostring(handle) .. " is not a deck or container"
    end
    if r.hand_owner ~= nil then return nil, what .. ": " .. tostring(handle) .. " is in a hand" end
    if held_by_other(r, seat) then return nil, tostring(handle) .. " is being held by another player" end
    return r, vis
end

local function count_of(params, container)
    local n = params.count
    if n == nil then n = 1 end
    if type(n) ~= "number" or n % 1 ~= 0 or n < 1 or n > M.MAX_COUNT then
        return nil, "count: a whole number from 1 to " .. M.MAX_COUNT
    end
    local have = container.contents and container.contents.count or container.quantity
    if type(have) == "number" and n > have then
        return nil, "count: the container holds only " .. have
    end
    return n
end

-- The object's buttons as records (a plain label string, from older
-- callers, counts as { label } at its position).
local function buttons_list(r)
    local out = {}
    for i, b in ipairs(type(r.buttons) == "table" and r.buttons or {}) do
        if type(b) == "string" then b = { label = b } end
        if type(b) == "table" then
            out[#out + 1] = { index = type(b.index) == "number" and b.index or (i - 1), label = b.label,
                tooltip = b.tooltip, click_function = b.click_function }
        end
    end
    return out
end

-- The one button whose `field` equals `value`; (nil, "ambiguous") if several.
local function match_button(list, field, value)
    local found
    for _, b in ipairs(list) do
        if b[field] ~= nil and b[field] == value then
            if found then return nil, "ambiguous" end
            found = b
        end
    end
    return found
end

-- button: a 0-based index (number, or "#n"), else a label, a tooltip or a
-- click-function name exactly as listed (#90). ctx.button_allowed(info)
-- returns true (allowed; a person presses it, #89), "direct" (the AI may
-- press it itself) or false.
local function button_of(ctx, seat, r, handle, button)
    local list = buttons_list(r)
    local b
    if type(button) == "string" then
        local n = string.match(button, "^#(%d+)$")
        if n then button = tonumber(n) end
    end
    if type(button) == "number" then
        if button % 1 == 0 then
            for _, x in ipairs(list) do
                if x.index == button then b = x end
            end
        end
        if not b then return nil, "button: no button " .. tostring(button) .. " on " .. handle end
    elseif type(button) == "string" then
        for _, field in ipairs({ "label", "tooltip", "click_function" }) do
            local found, why = match_button(list, field, button)
            if why then return nil, "button: several buttons match that name on " .. handle .. "; use its #number" end
            if found then
                b = found
                break
            end
        end
        if not b then return nil, "button: no button with that label on " .. handle end
    else
        return nil, "button: required for press (its #number or label)"
    end
    local mode = false
    if type(ctx.button_allowed) == "function" then
        local ok, v = pcall(ctx.button_allowed, { seat = seat, guid = r.guid, handle = handle,
            index = b.index, label = b.label, tooltip = b.tooltip, click_function = b.click_function })
        mode = ok and (v == true or v == "direct" or v == "handoff") and v or false
    end
    if not mode then return nil, "button: the host has not allowed that button" end
    return { index = b.index, label = b.label, tooltip = b.tooltip, click_function = b.click_function,
        direct = mode == "direct" }
end

--- Structural check of one action for `seat`. params: the decoded action
-- (already schema-valid or not: the schema is checked here too). ctx: from
-- context(). Returns (plan) or (nil, reason). The reason is feedback for
-- this seat's own prompt; it never names a hidden object.
-- plan = { verb, seat, objects = {records}, target = { kind = "object"|"area"|"hand", guid?,
--   record?, name?, position? }, placement, source = record, count, degrees,
--   face_down, button = { index, label }, question, to }
function M.check(seat, params, ctx)
    if type(seat) ~= "string" or seat == "" then return nil, "unknown seat" end
    local ok, valid, problems = pcall(schema_mod.validate, M.SCHEMA, params)
    if not ok then return nil, "the action could not be checked" end
    if not valid then
        return nil, "the action does not match the action schema: "
            .. tostring(type(problems) == "table" and problems[1] or "invalid")
    end
    local verb = params.verb
    if ctx and ctx.reaction and not M.REACTION_VERBS[verb] then
        return nil, "it is not your turn: you may only say, note or pass now"
    end
    local plan = { verb = verb, seat = seat, placement = params.placement or "on" }
    local err
    if verb == "move" then
        plan.objects, err = objects_of(ctx, seat, params)
        if not plan.objects then return nil, err end
        plan.target, err = target_of(ctx, seat, params.target, plan.objects)
        if not plan.target then return nil, err end
    elseif verb == "flip" then
        plan.objects, err = objects_of(ctx, seat, params, { not_in_hand = true })
        if not plan.objects then return nil, err end
    elseif verb == "rotate" then
        plan.objects, err = objects_of(ctx, seat, params, { not_in_hand = true })
        if not plan.objects then return nil, err end
        if type(params.degrees) ~= "number" or params.degrees == 0 then
            return nil, "degrees: required for rotate (a non-zero whole number from -360 to 360)"
        end
        plan.degrees = params.degrees
    elseif verb == "draw" then
        if params.source == nil then return nil, "source: required for draw (a deck handle)" end
        plan.source, err = container_of(ctx, seat, params.source, "source")
        if not plan.source then return nil, err end
        plan.count, err = count_of(params, plan.source)
        if not plan.count then return nil, err end
        plan.target = { kind = "hand" }
    elseif verb == "play" then
        plan.objects, err = objects_of(ctx, seat, params, { own_hand = true })
        if not plan.objects then return nil, err end
        plan.target, err = target_of(ctx, seat, params.target, plan.objects)
        if not plan.target then return nil, err end
        plan.face_down = params.face_down == true
    elseif verb == "take" then
        if params.source == nil then return nil, "source: required for take (a container handle)" end
        plan.source, err = container_of(ctx, seat, params.source, "source")
        if not plan.source then return nil, err end
        plan.count, err = count_of(params, plan.source)
        if not plan.count then return nil, err end
        if params.target ~= nil then
            plan.target, err = target_of(ctx, seat, params.target, { plan.source })
            if not plan.target then return nil, err end
        else
            plan.target = { kind = "hand" }
        end
    elseif verb == "put" then
        plan.objects, err = objects_of(ctx, seat, params)
        if not plan.objects then return nil, err end
        if params.target == nil then return nil, "target: required for put (a container handle)" end
        local c
        c, err = container_of(ctx, seat, params.target, "target")
        if not c then return nil, err end
        for _, o in ipairs(plan.objects) do
            if o.guid == c.guid then return nil, "target: a container cannot go into itself" end
        end
        plan.target = { kind = "object", guid = c.guid, record = c, position = c.position, name = params.target }
    elseif verb == "press" then
        if params.target == nil then return nil, "target: required for press (the object with the button)" end
        local r, vis = visible(ctx, seat, params.target)
        -- Buttons are listed only on objects the seat sees in full.
        if not r or vis ~= "full" or r.hand_owner ~= nil then return nil, unknown(params.target) end
        local b
        b, err = button_of(ctx, seat, r, params.target, params.button)
        if not b then return nil, err end
        plan.target = { kind = "object", guid = r.guid, record = r, position = r.position, name = params.target }
        plan.button = b
    elseif verb == "ask" then
        local q = params.question
        if type(q) ~= "string" or not string.find(q, "%S") then
            return nil, "question: required for ask"
        end
        plan.question = q
        plan.to = params.to or "host"
        if plan.to ~= "host" and plan.to ~= "players" then
            return nil, "to: for ask, \"host\" or \"players\""
        end
    elseif verb == "say" then
        local m = params.message
        if type(m) ~= "string" or not string.find(m, "%S") then return nil, "message: required for say" end
        plan.message = m
        local to = params.to or "all"
        if to ~= "all" then
            local known = false
            for _, s in ipairs(ctx and ctx.seats or {}) do
                if string.lower(s) == string.lower(to) then
                    known, to = true, s
                end
            end
            if not known then return nil, "to: for say, \"all\" or a seat colour at this table" end
            if to == seat then return nil, "to: you cannot send a message to yourself" end
        end
        plan.to = to
    elseif verb == "note" then
        local n = params.note
        if type(n) ~= "string" or not string.find(n, "%S") then return nil, "note: required for note" end
        plan.note = n
        plan.keep = params.keep == true
    end
    -- pass / end_turn need nothing else.
    return plan
end

return M
